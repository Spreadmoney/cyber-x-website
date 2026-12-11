-- M3 part 5: Tier 2 (IDN 2.01–2.07).
--
-- A Tier 1 account adds its BVN, which only the partner bank can check
-- (simulated for now, decided 17 Nov): the bank sends a code to the phone
-- linked to the BVN, and the name on the BVN must match the name from NIMC
-- (a missing middle name is fine; the server decides). Then three questions
-- the law asks: how the account will be used, work and money, public office.
-- "No" to public office: Tier 2 at once. "Yes": the team checks first
-- (enhanced checks), then lets the account on to Tier 2, or keeps it on Tier 1.
--
-- As for the NIN, the BVN itself is never stored: its SHA-256 hash (one BVN,
-- one account) and its last four digits. A keyed hash replaces it with the
-- real provider.

create table public.tier2_checks (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  step text not null default 'bvn'
    check (step in ('bvn', 'approve', 'mismatch', 'use', 'work', 'office', 'review', 'done', 'refused')),
  bvn_hash bytea check (bvn_hash is null or octet_length(bvn_hash) = 32),
  bvn_last4 text check (bvn_last4 is null or bvn_last4 ~ '^[0-9]{4}$'),
  -- The bank's record: the name on the BVN, and whether it matches NIMC's.
  bvn_name text check (bvn_name is null or char_length(btrim(bvn_name)) between 1 and 200),
  names_match boolean,
  code_hash bytea check (code_hash is null or octet_length(code_hash) = 32),
  code_sent_at timestamptz,
  code_expires_at timestamptz,
  code_attempts integer not null default 0 check (code_attempts >= 0),
  -- The answers (IDN 2.04–2.06).
  account_use text check (account_use in ('everyday', 'online_trade', 'small_business', 'family', 'other')),
  occupation text check (occupation is null or char_length(btrim(occupation)) between 2 and 80),
  funds_source text check (funds_source in ('salary', 'business', 'family', 'pension', 'other')),
  income_band smallint check (income_band between 1 and 4),
  public_office text check (public_office in ('no', 'self', 'associate')),
  review_requested_at timestamptz,
  review_decided_at timestamptz,
  review_by uuid references public.profiles (id) on delete set null,
  review_note text check (review_note is null or char_length(btrim(review_note)) between 10 and 500),
  updated_at timestamptz not null default now()
);

create table public.bvn_owners (
  bvn_hash bytea primary key check (octet_length(bvn_hash) = 32),
  user_id uuid not null unique references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.bvn_lookups (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  found boolean not null,
  at timestamptz not null default now()
);
create index bvn_lookups_user_at on public.bvn_lookups (user_id, at desc);

alter table public.tier2_checks enable row level security;
alter table public.bvn_owners enable row level security;
alter table public.bvn_lookups enable row level security;
revoke all on public.tier2_checks, public.bvn_owners, public.bvn_lookups from public, anon, authenticated;

comment on table public.tier2_checks is 'Each account''s Tier 2: the BVN check and the answers the law asks for. Server only.';

-- The session's account, if it is on Tier 1.
create function public.tier2_owner(session_token_hash bytea)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  level smallint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select p.tier into level from public.profiles p where p.id = s.user_id;
  if level is distinct from 1 then
    raise exception 'Tier 2 follows Tier 1.' using errcode = '42501';
  end if;
  insert into public.tier2_checks (user_id) values (s.user_id) on conflict (user_id) do nothing;
  return s.user_id;
end;
$$;

-- What the screens show.
create function public.tier2_state(session_token_hash bytea)
returns table (
  step text, bvn_last4 text, code_expires_at timestamptz, code_resend_at timestamptz,
  code_tries_left integer, bvn_name text, nin_name text, bvn_phone text,
  account_use text, occupation text, funds_source text, income_band smallint, public_office text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
  rules record;
begin
  select * into rules from public.identity_rules();
  return query
    select t.step, t.bvn_last4, t.code_expires_at, t.code_sent_at + rules.resend_after,
           greatest(rules.code_tries - t.code_attempts, 0),
           case when t.step = 'mismatch' then t.bvn_name end,
           i.legal_name, '+' || u.phone,
           t.account_use, t.occupation, t.funds_source, t.income_band, t.public_office
      from public.tier2_checks t
      join auth.users u on u.id = t.user_id
      left join public.identity_checks i on i.user_id = t.user_id
     where t.user_id = owner;
end;
$$;

-- IDN 2.02 Continue. The server asked the partner bank: found or not, the
-- name on the BVN, and whether it matches NIMC's.
--   sent | not_found | limit (5 lookups a day)
create function public.tier2_bvn_begin(
  session_token_hash bytea, new_bvn_hash bytea, new_last4 text,
  found_name text, found_names_match boolean, new_code_hash bytea
)
returns table (status text, expires_at timestamptz, resend_at timestamptz, retry_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
  t public.tier2_checks%rowtype;
  rules record;
  recent integer;
  oldest timestamptz;
  found boolean := found_name is not null;
begin
  select * into rules from public.identity_rules();
  select * into t from public.tier2_checks x where x.user_id = owner for update;
  if t.step not in ('bvn', 'approve', 'mismatch') then
    raise exception 'The BVN is already checked.' using errcode = '42501';
  end if;
  if new_bvn_hash is null or octet_length(new_bvn_hash) <> 32 or new_last4 !~ '^[0-9]{4}$' then
    raise exception 'A BVN must arrive as a 32-byte hash and its last four digits.' using errcode = '22023';
  end if;
  if found and (new_code_hash is null or octet_length(new_code_hash) <> 32 or found_names_match is null) then
    raise exception 'A found BVN needs its code and whether the names match.' using errcode = '22023';
  end if;
  select count(*), min(l.at) into recent, oldest from public.bvn_lookups l
   where l.user_id = owner and l.at > now() - interval '24 hours';
  if recent >= rules.lookups_per_day then
    return query select 'limit'::text, null::timestamptz, null::timestamptz, oldest + interval '24 hours';
    return;
  end if;
  insert into public.bvn_lookups (user_id, found) values (owner, found);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'tier_two.bvn_lookup', jsonb_build_object('found', found, 'last4', new_last4));
  if not found then
    return query select 'not_found'::text, null::timestamptz, null::timestamptz, null::timestamptz;
    return;
  end if;
  update public.tier2_checks
     set step = 'approve', bvn_hash = new_bvn_hash, bvn_last4 = new_last4, bvn_name = found_name,
         names_match = found_names_match, code_hash = new_code_hash, code_sent_at = now(),
         code_expires_at = now() + rules.code_life, code_attempts = 0, updated_at = now()
   where user_id = owner;
  return query select 'sent'::text, now() + rules.code_life, now() + rules.resend_after, null::timestamptz;
end;
$$;

create function public.tier2_bvn_resend(session_token_hash bytea, new_code_hash bytea)
returns table (status text, expires_at timestamptz, resend_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
  t public.tier2_checks%rowtype;
  rules record;
begin
  select * into rules from public.identity_rules();
  select * into t from public.tier2_checks x where x.user_id = owner for update;
  if t.step <> 'approve' then
    raise exception 'There is no bank request waiting.' using errcode = '42501';
  end if;
  if new_code_hash is null or octet_length(new_code_hash) <> 32 then
    raise exception 'A code must arrive as a 32-byte hash.' using errcode = '22023';
  end if;
  if t.code_sent_at > now() - rules.resend_after then
    return query select 'too_soon'::text, t.code_expires_at, t.code_sent_at + rules.resend_after;
    return;
  end if;
  update public.tier2_checks
     set code_hash = new_code_hash, code_sent_at = now(), code_expires_at = now() + rules.code_life,
         updated_at = now()
   where user_id = owner;
  return query select 'sent'::text, now() + rules.code_life, now() + rules.resend_after;
end;
$$;

-- IDN 2.03 the bank's code.
--   ok        on to the questions
--   mismatch  the names don't match (2.03b)
--   taken     the BVN belongs to another account
--   wrong | burned | expired
create function public.tier2_bvn_verify(session_token_hash bytea, try_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
  t public.tier2_checks%rowtype;
  tries integer := (select r.code_tries from public.identity_rules() r);
begin
  select * into t from public.tier2_checks x where x.user_id = owner for update;
  if t.step <> 'approve' then
    raise exception 'There is no bank request waiting.' using errcode = '42501';
  end if;
  if t.code_attempts >= tries then
    return 'burned';
  end if;
  if t.code_hash is null or t.code_expires_at <= now() then
    return 'expired';
  end if;
  if try_hash is distinct from t.code_hash then
    update public.tier2_checks set code_attempts = code_attempts + 1, updated_at = now() where user_id = owner;
    if t.code_attempts + 1 >= tries then
      update public.tier2_checks set step = 'bvn', code_hash = null, bvn_name = null where user_id = owner;
      return 'burned';
    end if;
    return 'wrong';
  end if;
  if exists (select 1 from public.bvn_owners o where o.bvn_hash = t.bvn_hash and o.user_id <> owner) then
    update public.tier2_checks
       set step = 'bvn', code_hash = null, bvn_hash = null, bvn_last4 = null, bvn_name = null, updated_at = now()
     where user_id = owner;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (owner, owner, 'tier_two.bvn_taken', jsonb_build_object('last4', t.bvn_last4));
    return 'taken';
  end if;
  if t.names_match is not true then
    update public.tier2_checks set step = 'mismatch', code_hash = null, updated_at = now() where user_id = owner;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (owner, owner, 'tier_two.names_differ', jsonb_build_object('last4', t.bvn_last4));
    return 'mismatch';
  end if;
  insert into public.bvn_owners (bvn_hash, user_id) values (t.bvn_hash, owner)
  on conflict (user_id) do update set bvn_hash = excluded.bvn_hash, created_at = now();
  update public.tier2_checks set step = 'use', code_hash = null, updated_at = now() where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'tier_two.bvn_confirmed', jsonb_build_object('last4', t.bvn_last4));
  return 'ok';
end;
$$;

-- 2.03b "Try a different BVN".
create function public.tier2_restart(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
begin
  update public.tier2_checks
     set step = 'bvn', bvn_hash = null, bvn_last4 = null, bvn_name = null, names_match = null,
         code_hash = null, updated_at = now()
   where user_id = owner and step in ('bvn', 'approve', 'mismatch');
end;
$$;

-- IDN 2.04–2.05: the answers, each moving the account on one step. Earlier
-- answers can be changed by coming back.
create function public.tier2_answer_use(session_token_hash bytea, answer text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
begin
  update public.tier2_checks
     set account_use = answer, step = case when step = 'use' then 'work' else step end, updated_at = now()
   where user_id = owner and step in ('use', 'work', 'office');
  if not found then
    raise exception 'The questions come after the BVN.' using errcode = '42501';
  end if;
end;
$$;

create function public.tier2_answer_work(session_token_hash bytea, job text, source text, band smallint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
begin
  update public.tier2_checks
     set occupation = btrim(job), funds_source = source, income_band = band,
         step = case when step = 'work' then 'office' else step end, updated_at = now()
   where user_id = owner and step in ('work', 'office');
  if not found then
    raise exception 'Answer how you''ll use Cyber X first.' using errcode = '42501';
  end if;
end;
$$;

-- IDN 2.06. "No": Tier 2 at once ('done'). "Yes": the team checks first ('review').
create function public.tier2_answer_office(session_token_hash bytea, answer text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier2_owner(session_token_hash);
  t public.tier2_checks%rowtype;
begin
  select * into t from public.tier2_checks x where x.user_id = owner for update;
  if t.step <> 'office' then
    raise exception 'Answer the questions before this one.' using errcode = '42501';
  end if;
  if answer = 'no' then
    update public.tier2_checks set public_office = answer, step = 'done', updated_at = now() where user_id = owner;
    perform public.profile_raise_tier(owner, 2::smallint);
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (owner, owner, 'tier_two.reached', jsonb_build_object('public_office', answer));
    return 'done';
  end if;
  update public.tier2_checks
     set public_office = answer, step = 'review', review_requested_at = now(), updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'tier_two.review_requested', jsonb_build_object('public_office', answer));
  return 'review';
end;
$$;

-- ---------------------------------------------------------------------------
-- The team: enhanced checks for public office
-- ---------------------------------------------------------------------------

create function public.staff_tier2_waiting(session_token_hash bytea, owner uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return (select t.public_office from public.tier2_checks t
           where t.user_id = owner and t.step = 'review');
end;
$$;

create function public.staff_decide_tier2(session_token_hash bytea, owner uuid, approve boolean, note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  t public.tier2_checks%rowtype;
begin
  if note is null or char_length(btrim(note)) not between 10 and 500 then
    raise exception 'Say what you checked, in 10 to 500 characters.' using errcode = '22023';
  end if;
  if owner = staff then
    raise exception 'Nobody can decide their own checks.' using errcode = '42501';
  end if;
  select * into t from public.tier2_checks x where x.user_id = owner for update;
  if t.step is distinct from 'review' then
    raise exception 'There is nothing waiting for the team.' using errcode = '22023';
  end if;
  update public.tier2_checks
     set step = case when approve then 'done' else 'refused' end,
         review_decided_at = now(), review_by = staff, review_note = btrim(note), updated_at = now()
   where user_id = owner;
  if approve then
    perform public.profile_raise_tier(owner, 2::smallint);
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, owner, case when approve then 'tier_two.review_approved' else 'tier_two.review_refused' end,
          jsonb_build_object('note', btrim(note)));
end;
$$;

revoke all on function
  public.tier2_owner(bytea),
  public.tier2_state(bytea),
  public.tier2_bvn_begin(bytea, bytea, text, text, boolean, bytea),
  public.tier2_bvn_resend(bytea, bytea),
  public.tier2_bvn_verify(bytea, bytea),
  public.tier2_restart(bytea),
  public.tier2_answer_use(bytea, text),
  public.tier2_answer_work(bytea, text, text, smallint),
  public.tier2_answer_office(bytea, text),
  public.staff_tier2_waiting(bytea, uuid),
  public.staff_decide_tier2(bytea, uuid, boolean, text)
  from public, anon, authenticated;

grant execute on function
  public.tier2_state(bytea),
  public.tier2_bvn_begin(bytea, bytea, text, text, boolean, bytea),
  public.tier2_bvn_resend(bytea, bytea),
  public.tier2_bvn_verify(bytea, bytea),
  public.tier2_restart(bytea),
  public.tier2_answer_use(bytea, text),
  public.tier2_answer_work(bytea, text, text, smallint),
  public.tier2_answer_office(bytea, text),
  public.staff_tier2_waiting(bytea, uuid),
  public.staff_decide_tier2(bytea, uuid, boolean, text)
  to service_role;
