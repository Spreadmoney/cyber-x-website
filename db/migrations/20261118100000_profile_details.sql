-- M15 part 2: Confirm it's you, and your personal details (PRF 2.02,
-- 1.04–1.06b).
--
-- Rules:
-- - "Confirm it's you" (2.02, 3.04) is M2's approval step with one more way
--   in: the password instead of Face ID. 5 wrong passwords end the request.
-- - Personal details show what verification found, masked by the screen.
-- - A new phone number needs a used "phone_change" approval for that very
--   number (Face ID or the password, in the last 10 minutes), then a code
--   sent to it: 60 seconds, a new one after 30, at most 5 in 12 hours, 5
--   wrong tries burn it. A number with an account is refused only once the
--   right code is typed (as at sign-up: no "taken" for a guess). The first
--   24 hours after the change are capped, as for a new phone.
-- - A new email gets a link that works once, on this phone's session, for
--   24 hours; the old address keeps working until then. 5 links a day.
-- - Every change is in the audit log, with phone numbers masked.

-- ---------------------------------------------------------------------------
-- Confirm it's you: the password instead of Face ID
-- ---------------------------------------------------------------------------

alter table public.approvals drop constraint approvals_method_check;
alter table public.approvals
  add constraint approvals_method_check check (method in ('passkey', 'code', 'password'));

-- The password's hash, to check what was typed. Only for a request waiting
-- on this session.
create function public.approval_password_begin(session_token_hash bytea, request uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
begin
  return (select u.encrypted_password from auth.users u where u.id = a.user_id);
end;
$$;

-- approved | wrong | failed, with the tries left.
create function public.approval_password_result(session_token_hash bytea, request uuid, correct boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
  s record;
  tries integer := (select r.tries from public.approval_rules() r);
begin
  select * into s from public.approval_session(session_token_hash);
  if not coalesce(correct, false) then
    if a.attempts + 1 >= tries then
      update public.approvals
         set attempts = attempts + 1, status = 'failed', decided_at = now(), code_hash = null
       where id = a.id;
      insert into public.audit_log (actor_id, subject_id, action, details, device_id)
      values (a.user_id, a.user_id, 'approval.failed',
              jsonb_build_object('approval', a.id, 'kind', a.kind, 'method', 'password'), s.device_id);
      return query select 'failed'::text, 0;
      return;
    end if;
    update public.approvals set attempts = attempts + 1 where id = a.id;
    return query select 'wrong'::text, tries - a.attempts - 1;
    return;
  end if;
  update public.approvals
     set status = 'approved', method = 'password', decided_at = now(), code_hash = null
   where id = a.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (a.user_id, a.user_id, 'approval.approved',
          jsonb_build_object('approval', a.id, 'kind', a.kind, 'method', 'password'), s.device_id);
  return query select 'approved'::text, tries - a.attempts;
end;
$$;

-- ---------------------------------------------------------------------------
-- PRF 1.04 · Personal details
-- ---------------------------------------------------------------------------

create function public.profile_details(session_token_hash bytea)
returns table (
  legal_name text, phone text, email text, birth_date date, nin_last4 text, bvn_last4 text,
  street text, city text, region text, email_pending text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.legal_name, '+' || u.phone, u.email::text, c.birth_date, c.nin_last4,
           (select t.bvn_last4 from public.tier2_checks t where t.user_id = u.id and t.step = 'done'),
           t3.street, t3.city, t3.region,
           (select e.new_email from public.email_changes e
             where e.user_id = u.id and e.confirmed_at is null and e.cancelled_at is null
               and e.expires_at > now()
             order by e.sent_at desc limit 1)
      from auth.users u
      left join public.identity_checks c on c.user_id = u.id and c.step = 'done'
      left join public.tier3_checks t3 on t3.user_id = u.id
     where u.id = s.user_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- PRF 1.05 · Update your phone
-- ---------------------------------------------------------------------------

alter table public.profiles add column phone_changed_at timestamptz;

create function public.phone_change_rules()
returns table (code_life interval, resend_after interval, codes_per_window integer,
               code_window interval, tries integer, approval_within interval)
language sql
immutable
set search_path = ''
as $$
  select interval '60 seconds', interval '30 seconds', 5, interval '12 hours', 5, interval '10 minutes'
$$;

create table public.phone_changes (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  session_id uuid not null references public.sessions (id) on delete cascade,
  new_phone text not null check (new_phone ~ '^\+[1-9][0-9]{7,14}$'),
  code_hash bytea not null check (octet_length(code_hash) = 32),
  sent_at timestamptz not null default now(),
  expires_at timestamptz not null,
  wrong_tries integer not null default 0 check (wrong_tries between 0 and 5),
  outcome text check (outcome in ('verified', 'burned', 'taken', 'replaced')),
  closed_at timestamptz,
  check ((outcome is null) = (closed_at is null))
);
create index phone_changes_user_sent on public.phone_changes (user_id, sent_at desc);

comment on table public.phone_changes is
  'Codes sent to a new phone number from Profile (PRF 1.05). Server only.';
alter table public.phone_changes enable row level security;
revoke all on public.phone_changes from public, anon, authenticated;

-- 'sent' | 'same' | 'not_confirmed' | 'wait' | 'too_many'
create function public.phone_change_send(session_token_hash bytea, new_number text, new_code_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  rules record;
  last public.phone_changes%rowtype;
  current_phone text;
begin
  select * into s from public.approval_session(session_token_hash);
  select * into rules from public.phone_change_rules();
  if new_number is null or new_number !~ '^\+[1-9][0-9]{7,14}$'
     or new_code_hash is null or octet_length(new_code_hash) <> 32 then
    raise exception 'A number and a hashed code are needed.' using errcode = '22023';
  end if;
  select '+' || u.phone into current_phone from auth.users u where u.id = s.user_id;
  if current_phone = new_number then
    return 'same';
  end if;
  -- Face ID or the password, for this very number, a moment ago.
  if not exists (
    select 1 from public.approvals a
     where a.session_id = s.session_id and a.kind = 'phone_change' and a.status = 'used'
       and a.details ->> 'phone' = new_number
       and a.used_at > now() - rules.approval_within
  ) then
    return 'not_confirmed';
  end if;
  select * into last from public.phone_changes c
   where c.user_id = s.user_id order by c.sent_at desc, c.id desc limit 1 for update;
  if last.id is not null and last.outcome is null and last.new_phone = new_number
     and last.sent_at > now() - rules.resend_after then
    return 'wait';
  end if;
  if (select count(*) from public.phone_changes c
       where c.user_id = s.user_id and c.sent_at > now() - rules.code_window) >= rules.codes_per_window then
    return 'too_many';
  end if;
  update public.phone_changes set outcome = 'replaced', closed_at = now()
   where user_id = s.user_id and outcome is null;
  insert into public.phone_changes (user_id, session_id, new_phone, code_hash, expires_at)
  values (s.user_id, s.session_id, new_number, new_code_hash, now() + rules.code_life);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'phone_change.code_sent',
          jsonb_build_object('to', '•••' || right(new_number, 3)), s.device_id);
  return 'sent';
end;
$$;

-- What the code screen needs. Never the code.
create function public.phone_change_state(session_token_hash bytea)
returns table (new_phone text, expires_at timestamptz, resend_at timestamptz, tries_left integer, open boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  rules record;
begin
  select * into s from public.approval_session(session_token_hash);
  select * into rules from public.phone_change_rules();
  return query
    select c.new_phone, c.expires_at, c.sent_at + rules.resend_after,
           rules.tries - c.wrong_tries, c.outcome is null and c.expires_at > now()
      from public.phone_changes c
     where c.session_id = s.session_id
     order by c.sent_at desc, c.id desc limit 1;
end;
$$;

-- 'changed' | 'wrong' | 'burned' | 'expired' | 'taken' | 'none'
create function public.phone_change_verify(session_token_hash bytea, try_code_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  c public.phone_changes%rowtype;
  old_phone text;
begin
  select * into s from public.approval_session(session_token_hash);
  select * into c from public.phone_changes x
   where x.session_id = s.session_id
   order by x.sent_at desc, x.id desc limit 1 for update;
  if c.id is null then
    return 'none';
  end if;
  if c.outcome = 'burned' then
    return 'burned';
  end if;
  if c.outcome is not null or c.expires_at <= now() then
    return 'expired';
  end if;
  if try_code_hash is distinct from c.code_hash then
    if c.wrong_tries + 1 >= (select tries from public.phone_change_rules()) then
      update public.phone_changes set wrong_tries = wrong_tries + 1, outcome = 'burned', closed_at = now()
       where id = c.id;
      return 'burned';
    end if;
    update public.phone_changes set wrong_tries = wrong_tries + 1 where id = c.id;
    return 'wrong';
  end if;
  if public.phone_has_account(c.new_phone) then
    update public.phone_changes set outcome = 'taken', closed_at = now() where id = c.id;
    return 'taken';
  end if;

  select u.phone into old_phone from auth.users u where u.id = s.user_id for update;
  update auth.users set phone = ltrim(c.new_phone, '+'), phone_confirmed_at = now() where id = s.user_id;
  -- Supabase Auth keeps the number in the phone identity too.
  update auth.identities
     set identity_data = jsonb_set(identity_data, '{phone}', to_jsonb(ltrim(c.new_phone, '+'))),
         updated_at = now()
   where user_id = s.user_id and provider = 'phone';
  update public.profiles set phone_changed_at = now() where id = s.user_id;
  update public.phone_changes set outcome = 'verified', closed_at = now() where id = c.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'phone.changed',
          jsonb_build_object('from', '•••' || right(old_phone, 3), 'to', '•••' || right(c.new_phone, 3)),
          s.device_id);
  return 'changed';
end;
$$;

-- The first-day cap also runs for 24 hours after a number change.
create or replace function public.limits_for(owner uuid)
returns table (
  tier smallint, status public.account_status, daily_limit bigint, max_balance bigint,
  cap_amount bigint, cap_until timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  p public.profiles%rowtype;
  cap public.first_day_caps%rowtype;
  started timestamptz;
begin
  select * into p from public.profiles x where x.id = owner;
  if p.id is null then
    return;
  end if;
  select * into cap from public.first_day_caps c where c.country_code = p.country_code;
  -- The cap runs from the latest of: the account opening, this phone
  -- becoming the account's phone, and the phone number changing.
  select greatest(p.opened_at, d.activated_at, p.phone_changed_at) into started
    from public.devices d where d.user_id = owner and d.is_active;
  started := coalesce(started, greatest(p.opened_at, p.phone_changed_at));
  if p.opened_at is null or started + make_interval(hours => cap.hours) <= now() then
    started := null;
  end if;
  return query
    select p.tier, p.status, l.daily_limit, l.max_balance,
           case when started is null then null else cap.amount end,
           case when started is null then null else started + make_interval(hours => cap.hours) end
      from (select 1) one
      left join public.tier_limits l on l.country_code = p.country_code and l.tier = p.tier;
end;
$$;

-- ---------------------------------------------------------------------------
-- PRF 1.06 · Update your email
-- ---------------------------------------------------------------------------

create table public.email_changes (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  session_id uuid not null references public.sessions (id) on delete cascade,
  new_email text not null
    check (char_length(new_email) <= 254 and new_email = lower(new_email)
           and new_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  token_hash bytea not null unique check (octet_length(token_hash) = 32),
  sent_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours',
  confirmed_at timestamptz,
  cancelled_at timestamptz
);
create index email_changes_user_sent on public.email_changes (user_id, sent_at desc);

comment on table public.email_changes is
  'Links sent to a new email address from Profile (PRF 1.06). Server only.';
alter table public.email_changes enable row level security;
revoke all on public.email_changes from public, anon, authenticated;

-- 'sent' | 'same' | 'wait' | 'too_many'
create function public.email_change_begin(session_token_hash bytea, new_address text, new_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  clean text := lower(btrim(new_address));
  last public.email_changes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if clean is null or char_length(clean) > 254 or clean !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
     or new_token_hash is null or octet_length(new_token_hash) <> 32 then
    raise exception 'An email address and a hashed link are needed.' using errcode = '22023';
  end if;
  if exists (select 1 from auth.users u where u.id = s.user_id and lower(u.email) = clean) then
    return 'same';
  end if;
  select * into last from public.email_changes e
   where e.user_id = s.user_id order by e.sent_at desc limit 1 for update;
  if last.id is not null and last.sent_at > now() - interval '60 seconds' then
    return 'wait';
  end if;
  if (select count(*) from public.email_changes e
       where e.user_id = s.user_id and e.sent_at > now() - interval '24 hours') >= 5 then
    return 'too_many';
  end if;
  update public.email_changes set cancelled_at = now()
   where user_id = s.user_id and confirmed_at is null and cancelled_at is null;
  insert into public.email_changes (user_id, session_id, new_email, token_hash)
  values (s.user_id, (select x.id from public.sessions x where x.token_hash = session_token_hash),
          clean, new_token_hash);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (s.user_id, s.user_id, 'email_change.link_sent', '{}'::jsonb);
  return 'sent';
end;
$$;

-- What 1.06b needs: the address waiting, and when it can be sent again.
create function public.email_change_pending(session_token_hash bytea)
returns table (new_email text, resend_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select e.new_email, e.sent_at + interval '60 seconds'
      from public.email_changes e
     where e.user_id = s.user_id and e.confirmed_at is null and e.cancelled_at is null
       and e.expires_at > now()
     order by e.sent_at desc limit 1;
end;
$$;

-- The link, opened on this phone: 'changed' | 'expired' | 'taken' | 'none'.
create function public.email_change_confirm(session_token_hash bytea, link_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  e public.email_changes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into e from public.email_changes x
   where x.token_hash = link_hash and x.user_id = s.user_id for update;
  if e.id is null then
    return 'none';
  end if;
  if e.confirmed_at is not null or e.cancelled_at is not null or e.expires_at <= now() then
    return 'expired';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = e.new_email and u.id <> s.user_id) then
    update public.email_changes set cancelled_at = now() where id = e.id;
    return 'taken';
  end if;
  update auth.users set email = e.new_email where id = s.user_id;
  update public.email_changes set confirmed_at = now() where id = e.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'email.changed', '{}'::jsonb, s.device_id);
  return 'changed';
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.approval_password_begin(bytea, uuid),
  public.approval_password_result(bytea, uuid, boolean),
  public.profile_details(bytea),
  public.phone_change_rules(),
  public.phone_change_send(bytea, text, bytea),
  public.phone_change_state(bytea),
  public.phone_change_verify(bytea, bytea),
  public.email_change_begin(bytea, text, bytea),
  public.email_change_pending(bytea),
  public.email_change_confirm(bytea, bytea)
  from public, anon, authenticated;

grant execute on function
  public.approval_password_begin(bytea, uuid),
  public.approval_password_result(bytea, uuid, boolean),
  public.profile_details(bytea),
  public.phone_change_rules(),
  public.phone_change_send(bytea, text, bytea),
  public.phone_change_state(bytea),
  public.phone_change_verify(bytea, bytea),
  public.email_change_begin(bytea, text, bytea),
  public.email_change_pending(bytea),
  public.email_change_confirm(bytea, bytea)
  to service_role;
