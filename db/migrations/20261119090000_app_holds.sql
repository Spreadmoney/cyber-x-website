-- ===========================================================================
-- M17 App-wide states, part 1: holds (APP 2.02b, 2.03–2.07)
--
-- A hold is something Cyber X (or a court) puts on an account, with a
-- reason and a record of who did it:
--
--   locked           2.02b  activity that didn't look like the owner
--   restricted       2.04   something is needed first (a selfie, an ID)
--   frozen_by_order  2.05   a court order; the court and its reference
--   dormant          2.07   12 months with no payment the owner made
--   payments_paused  2.06   a payment didn't look like the owner; checked
--                           within 24 hours (the account stays usable)
--
-- The first four set the account's status, so nobody can sign in and
-- nothing can leave. Money can still arrive (money_may_move 'in'); only a
-- closed account can't receive. Freezing by the owner (ACC 10) stays in
-- account_freezes. When holds overlap, the status shows the strongest:
-- court order, then locked, then frozen by the owner, then restricted,
-- then dormant.
--
-- Only the team sets or lifts a hold, with a note, except:
--   * a dormant account, or one restricted until a new selfie, is woken on
--     its own phone with a code and a selfie matched to the NIN photo
--     (recovery kind 'wake');
--   * the automatic dormancy check and the fraud check that pauses
--     payments arrive with payments (M4).
--
-- The essentials allowance (2.06b, Ayora 17 Nov): while payments out are
-- paused, up to a daily amount (country rules) can go to bills, airtime and
-- people paid before, after a selfie that day. M4 spends it through
-- essentials_may_spend.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- Rules, per country (rule 7)
-- ---------------------------------------------------------------------------

create table public.app_state_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- The essentials allowance a day, in minor units (kobo).
  essentials_daily bigint not null check (essentials_daily > 0),
  -- Dormant after this long with no payment the owner made.
  dormant_after interval not null,
  -- The owner is told this long before.
  dormancy_notice interval not null,
  -- "We'll finish checking by": this long after payments out are paused.
  pause_check interval not null,
  -- Where "today" and "midnight" are.
  time_zone text not null
);
alter table public.app_state_rules enable row level security;
revoke all on public.app_state_rules from public, anon, authenticated;

-- Nigeria. The dormancy period follows the CBN's Guidelines on Dormant
-- Accounts (2024): about a year with no customer-initiated transaction.
-- The partner bank confirms it.
insert into public.app_state_rules
  (country_code, essentials_daily, dormant_after, dormancy_notice, pause_check, time_zone)
values ('NG', 2000000, interval '12 months', interval '30 days', interval '24 hours', 'Africa/Lagos');

create function public.app_state_rules_for(owner uuid)
returns public.app_state_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.app_state_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = owner
$$;

-- ---------------------------------------------------------------------------
-- Holds
-- ---------------------------------------------------------------------------

create table public.account_holds (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  kind text not null
    check (kind in ('locked', 'restricted', 'frozen_by_order', 'dormant', 'payments_paused')),
  -- A court order (2.05): the court and the order's reference, as written on it.
  court text check (court is null or char_length(btrim(court)) between 3 and 120),
  reference text check (reference is null or reference ~ '^[A-Za-z0-9][A-Za-z0-9/._ -]{2,59}$'),
  -- Restricted (2.04): what's needed.
  need text check (need is null or need in ('selfie', 'id_document')),
  -- Payments out paused (2.06): when the check will be finished by.
  check_by timestamptz,
  note text not null check (char_length(btrim(note)) between 10 and 500),
  -- The staff member; null when Cyber X set it itself (the dormancy check).
  set_by uuid references public.profiles (id) on delete set null,
  set_at timestamptz not null default now(),
  lifted_at timestamptz,
  lifted_by uuid references public.profiles (id) on delete set null,
  lifted_how text check (lifted_how in ('team', 'selfie')),
  lift_note text check (lift_note is null or char_length(btrim(lift_note)) between 10 and 500),
  check ((kind = 'frozen_by_order') = (court is not null and reference is not null)),
  check ((kind = 'restricted') = (need is not null)),
  check ((kind = 'payments_paused') = (check_by is not null)),
  check ((lifted_at is null) = (lifted_how is null)),
  check (lifted_how is distinct from 'team' or lift_note is not null)
);
-- One open hold of each kind per account.
create unique index account_holds_open on public.account_holds (user_id, kind) where lifted_at is null;
create index account_holds_user on public.account_holds (user_id, set_at desc);
alter table public.account_holds enable row level security;
revoke all on public.account_holds from public, anon, authenticated;

comment on table public.account_holds is
  'Holds on an account (APP 2): who set and lifted them, and why. Server only.';

-- The status an account should have now, from its holds and freezes.
create function public.account_status_now(owner uuid)
returns public.account_status
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p.status = 'closed' then 'closed'::public.account_status
    when exists (select 1 from public.account_holds h
                  where h.user_id = owner and h.lifted_at is null and h.kind = 'frozen_by_order')
      then 'frozen_by_order'
    when exists (select 1 from public.account_holds h
                  where h.user_id = owner and h.lifted_at is null and h.kind = 'locked')
      then 'locked'
    when exists (select 1 from public.account_freezes f where f.user_id = owner and f.unfrozen_at is null)
      then 'frozen_by_user'
    when exists (select 1 from public.account_holds h
                  where h.user_id = owner and h.lifted_at is null and h.kind = 'restricted')
      then 'restricted'
    when exists (select 1 from public.account_holds h
                  where h.user_id = owner and h.lifted_at is null and h.kind = 'dormant')
      then 'dormant'
    else 'active'
  end
  from public.profiles p where p.id = owner
$$;

-- Brings the status up to date. An account that stops being active has
-- every session ended, the website's too.
create function public.account_status_refresh(owner uuid)
returns public.account_status
language plpgsql
security definer
set search_path = ''
as $$
declare
  was public.account_status;
  now_is public.account_status := public.account_status_now(owner);
begin
  select p.status into was from public.profiles p where p.id = owner for update;
  if was is null or was = 'closed' or was = now_is then
    return was;
  end if;
  update public.profiles set status = now_is where id = owner;
  if now_is <> 'active' then
    update public.sessions set ended_at = now(), ended_reason = 'account_unavailable'
     where user_id = owner and ended_at is null;
    update web.sessions set ended_at = now(), ended_reason = 'account_unavailable'
     where user_id = owner and ended_at is null;
  end if;
  return now_is;
end;
$$;

-- ---------------------------------------------------------------------------
-- The team: set, lift and list
-- ---------------------------------------------------------------------------

-- set | already | closed
create function public.staff_hold_set(
  session_token_hash bytea,
  target uuid,
  hold_kind text,
  hold_court text,
  hold_reference text,
  hold_need text,
  hold_note text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  state public.account_status;
  rules public.app_state_rules;
begin
  if hold_kind is null or hold_kind not in ('locked', 'restricted', 'frozen_by_order', 'dormant', 'payments_paused') then
    raise exception 'Choose what kind of hold.' using errcode = '22023';
  end if;
  if hold_note is null or char_length(btrim(hold_note)) not between 10 and 500 then
    raise exception 'Say why, in 10 to 500 characters.' using errcode = '22023';
  end if;
  if hold_kind = 'frozen_by_order'
     and (hold_court is null or char_length(btrim(hold_court)) not between 3 and 120
          or hold_reference is null or btrim(hold_reference) !~ '^[A-Za-z0-9][A-Za-z0-9/._ -]{2,59}$') then
    raise exception 'Give the court and the order''s reference, as written on it.' using errcode = '22023';
  end if;
  if hold_kind = 'restricted' and (hold_need is null or hold_need not in ('selfie', 'id_document')) then
    raise exception 'Say what''s needed.' using errcode = '22023';
  end if;
  if target = staff then
    raise exception 'Nobody can put a hold on their own account.' using errcode = '42501';
  end if;
  select p.status into state from public.profiles p where p.id = target for update;
  if state is null then
    raise exception 'There is no such account.' using errcode = '22023';
  end if;
  if state = 'closed' then
    return 'closed';
  end if;
  if exists (select 1 from public.account_holds h
              where h.user_id = target and h.kind = hold_kind and h.lifted_at is null) then
    return 'already';
  end if;
  rules := public.app_state_rules_for(target);
  insert into public.account_holds (user_id, kind, court, reference, need, check_by, note, set_by)
  values (target, hold_kind,
          case when hold_kind = 'frozen_by_order' then btrim(hold_court) end,
          case when hold_kind = 'frozen_by_order' then btrim(hold_reference) end,
          case when hold_kind = 'restricted' then hold_need end,
          case when hold_kind = 'payments_paused' then now() + rules.pause_check end,
          btrim(hold_note), staff);
  perform public.account_status_refresh(target);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, target, 'account.hold_set',
          jsonb_strip_nulls(jsonb_build_object(
            'kind', hold_kind,
            'need', case when hold_kind = 'restricted' then hold_need end,
            'reference', case when hold_kind = 'frozen_by_order' then btrim(hold_reference) end,
            'note', btrim(hold_note),
            -- The owner is told by text (simulated), except for a court
            -- order, which says what it allows.
            'notice', case when hold_kind = 'frozen_by_order' then null else 'sms_simulated' end)));
  return 'set';
end;
$$;

-- lifted | none
create function public.staff_hold_lift(session_token_hash bytea, target uuid, hold_kind text, lift text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  hold public.account_holds%rowtype;
begin
  if lift is null or char_length(btrim(lift)) not between 10 and 500 then
    raise exception 'Say what you checked, in 10 to 500 characters.' using errcode = '22023';
  end if;
  if target = staff then
    raise exception 'Nobody can lift a hold on their own account.' using errcode = '42501';
  end if;
  perform 1 from public.profiles p where p.id = target for update;
  select * into hold from public.account_holds h
   where h.user_id = target and h.kind = hold_kind and h.lifted_at is null;
  if hold.id is null then
    return 'none';
  end if;
  update public.account_holds
     set lifted_at = now(), lifted_by = staff, lifted_how = 'team', lift_note = btrim(lift)
   where id = hold.id;
  perform public.account_status_refresh(target);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, target, 'account.hold_lifted',
          jsonb_build_object('kind', hold_kind, 'how', 'team', 'note', btrim(lift)));
  return 'lifted';
end;
$$;

-- The open holds on an account, for the team page.
create function public.staff_holds(session_token_hash bytea, target uuid)
returns table (kind text, court text, reference text, need text, check_by timestamptz, note text, set_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select h.kind, h.court, h.reference, h.need, h.check_by, h.note, h.set_at
      from public.account_holds h
     where h.user_id = target and h.lifted_at is null
     order by h.set_at;
end;
$$;

-- An account's status, for the team page after a change.
create function public.staff_account_status(session_token_hash bytea, target uuid)
returns public.account_status
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return (select p.status from public.profiles p where p.id = target);
end;
$$;

-- Unfreezing (ACC 10, M2) lifts the owner's freeze; any other hold stays.
create or replace function public.staff_unfreeze(
  session_token_hash bytea,
  target uuid,
  confirmed_on_video boolean,
  note text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  if confirmed_on_video is not true then
    raise exception 'Confirm it''s the owner on a video call first.' using errcode = '22023';
  end if;
  if note is null or char_length(btrim(note)) not between 10 and 500 then
    raise exception 'Say what you checked, in 10 to 500 characters.' using errcode = '22023';
  end if;
  if target = staff then
    raise exception 'Nobody can unfreeze their own account.' using errcode = '42501';
  end if;
  perform 1 from public.profiles p where p.id = target for update;
  if not exists (select 1 from public.account_freezes f where f.user_id = target and f.unfrozen_at is null) then
    raise exception 'This account isn''t frozen.' using errcode = '22023';
  end if;
  update public.account_freezes
     set unfrozen_at = now(), unfrozen_by = staff, unfreeze_note = btrim(note)
   where user_id = target and unfrozen_at is null;
  perform public.account_status_refresh(target);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, target, 'account.unfrozen',
          jsonb_build_object('confirmed_on_video', true, 'note', btrim(note)));
end;
$$;

-- ---------------------------------------------------------------------------
-- What the phone shows (sign-in, Home)
-- ---------------------------------------------------------------------------

-- The hold behind the account's status, for the screen at sign-in on the
-- account's own active phone. Nothing for an active or closed account.
create function public.hold_for_phone(device_token_hash bytea)
returns table (kind text, court text, reference text, need text, set_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  owner uuid;
  state public.account_status;
begin
  select d.user_id, p.status into owner, state
    from public.device_keys dk
    join public.devices d on d.id = dk.device_id and d.is_active
    join public.profiles p on p.id = d.user_id
   where dk.token_hash = device_token_hash;
  if owner is null or state not in ('locked', 'restricted', 'frozen_by_order', 'dormant') then
    return;
  end if;
  return query
    select h.kind, h.court, h.reference, h.need, h.set_at
      from public.account_holds h
     where h.user_id = owner and h.lifted_at is null and h.kind = state::text;
end;
$$;

-- Payments out paused (2.06): when the check finishes by, or nothing.
create function public.payments_paused_until(owner uuid)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select h.check_by from public.account_holds h
   where h.user_id = owner and h.kind = 'payments_paused' and h.lifted_at is null
$$;

-- ---------------------------------------------------------------------------
-- money_may_move learns 'paused'
-- ---------------------------------------------------------------------------

create or replace function public.money_may_move(
  owner uuid, direction text, amount bigint, sent_today bigint, balance bigint, moved_in_cap bigint
)
returns table (allowed boolean, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  l record;
begin
  if direction not in ('in', 'out') or amount is null or amount <= 0
     or coalesce(sent_today, 0) < 0 or coalesce(balance, 0) < 0 or coalesce(moved_in_cap, 0) < 0 then
    return query select false, 'invalid'::text;
    return;
  end if;
  select * into l from public.limits_for(owner);
  if l.tier is null then
    return query select false, 'invalid'::text;
    return;
  end if;
  if l.tier = 0 then
    return query select false, 'not_verified'::text;
    return;
  end if;
  -- Frozen, held, dormant or locked accounts can't send, but can still
  -- receive (APP 2). A closed account does neither.
  if l.status = 'closed' or (direction = 'out' and l.status <> 'active') then
    return query select false, 'unavailable'::text;
    return;
  end if;
  -- Payments out paused (APP 2.06): only the essentials allowance, which
  -- M4 checks with essentials_may_spend.
  if direction = 'out' and public.payments_paused_until(owner) is not null then
    return query select false, 'paused'::text;
    return;
  end if;
  if direction = 'out' and exists (select 1 from public.own_limits o where o.user_id = owner and o.instant_off) then
    return query select false, 'instant_off'::text;
    return;
  end if;
  if l.cap_amount is not null and coalesce(moved_in_cap, 0) + amount > l.cap_amount then
    return query select false, 'first_day_cap'::text;
    return;
  end if;
  if direction = 'out' and coalesce(sent_today, 0) + amount > l.daily_limit then
    return query select false, 'daily_limit'::text;
    return;
  end if;
  if direction = 'in' and l.max_balance is not null and coalesce(balance, 0) + amount > l.max_balance then
    return query select false, 'balance_limit'::text;
    return;
  end if;
  return query select true, null::text;
end;
$$;

-- ---------------------------------------------------------------------------
-- The essentials allowance (2.06b)
-- ---------------------------------------------------------------------------

-- A selfie that opens the allowance for the rest of the day.
create table public.essentials_selfies (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  at timestamptz not null default now()
);
create index essentials_selfies_user on public.essentials_selfies (user_id, at desc);
alter table public.essentials_selfies enable row level security;
revoke all on public.essentials_selfies from public, anon, authenticated;

-- The start of today and of tomorrow, where the account is.
create function public.essentials_day(owner uuid)
returns table (starts timestamptz, ends timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select (date_trunc('day', now() at time zone r.time_zone)) at time zone r.time_zone,
         (date_trunc('day', now() at time zone r.time_zone) + interval '1 day') at time zone r.time_zone
    from public.app_state_rules_for(owner) r
$$;

-- 2.06 and 2.06b: what the screens show. Nothing when payments aren't paused.
create function public.essentials_state(session_token_hash bytea)
returns table (check_by timestamptz, daily bigint, opened_today boolean, resets_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  until timestamptz;
  day record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  until := public.payments_paused_until(s.user_id);
  if until is null then
    return;
  end if;
  select * into day from public.essentials_day(s.user_id);
  return query
    select until, (public.app_state_rules_for(s.user_id)).essentials_daily,
           exists (select 1 from public.essentials_selfies e
                    where e.user_id = s.user_id and e.at >= day.starts),
           day.ends;
end;
$$;

-- The selfie for the allowance (3 tries a day, shared with every selfie).
-- matched | no_match | no_tries | not_paused
create function public.essentials_selfie_result(session_token_hash bytea, matched boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  left_before integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if public.payments_paused_until(s.user_id) is null then
    return query select 'not_paused'::text, 0;
    return;
  end if;
  select t.tries_left into left_before from public.selfie_tries(s.user_id) t;
  if left_before = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  insert into public.selfie_attempts (user_id, matched) values (s.user_id, matched is true);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'essentials.selfie',
          jsonb_build_object('match', case when matched then 'matched' else 'no_match' end), s.device_id);
  if matched is true then
    insert into public.essentials_selfies (user_id) values (s.user_id);
    return query select 'matched'::text, left_before;
    return;
  end if;
  return query select case when left_before - 1 = 0 then 'no_tries' else 'no_match' end, left_before - 1;
end;
$$;

-- For M4: may this payment be made from the allowance?
--   purpose: bill | airtime | person; a person must have been paid before.
-- (allowed, reason): not_paused | no_selfie | not_essential | over_allowance
create function public.essentials_may_spend(
  owner uuid, amount bigint, spent_today bigint, purpose text, paid_before boolean
)
returns table (allowed boolean, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  day record;
begin
  if amount is null or amount <= 0 or coalesce(spent_today, 0) < 0 then
    return query select false, 'invalid'::text;
    return;
  end if;
  if public.payments_paused_until(owner) is null then
    return query select false, 'not_paused'::text;
    return;
  end if;
  if purpose is null or purpose not in ('bill', 'airtime', 'person')
     or (purpose = 'person' and paid_before is not true) then
    return query select false, 'not_essential'::text;
    return;
  end if;
  select * into day from public.essentials_day(owner);
  if not exists (select 1 from public.essentials_selfies e where e.user_id = owner and e.at >= day.starts) then
    return query select false, 'no_selfie'::text;
    return;
  end if;
  if coalesce(spent_today, 0) + amount > (public.app_state_rules_for(owner)).essentials_daily then
    return query select false, 'over_allowance'::text;
    return;
  end if;
  return query select true, null::text;
end;
$$;

-- ---------------------------------------------------------------------------
-- Waking (2.07, and 2.04 when a selfie is all that's needed)
-- ---------------------------------------------------------------------------

-- The hold a selfie can lift, or nothing.
create function public.wakeable_hold(owner uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select h.kind from public.account_holds h
    join public.profiles p on p.id = h.user_id
   where h.user_id = owner and h.lifted_at is null and h.kind = p.status::text
     and (h.kind = 'dormant' or (h.kind = 'restricted' and h.need = 'selfie'))
$$;

-- Starts waking on the account's own active phone. Returns the number the
-- code goes to.
create function public.wake_begin(token bytea, device_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  phone uuid;
  owner uuid;
  number text;
begin
  if token is null or octet_length(token) <> 32 then
    raise exception 'A request''s secret must arrive as a 32-byte hash.' using errcode = '22023';
  end if;
  select d.id, d.user_id into phone, owner
    from public.device_keys dk
    join public.devices d on d.id = dk.device_id and d.is_active
   where dk.token_hash = device_token_hash;
  if owner is null or public.wakeable_hold(owner) is null then
    raise exception 'There is nothing to wake here.' using errcode = '42501';
  end if;
  insert into public.recoveries (token_hash, user_id, device_id, kind)
  values (token, owner, phone, 'wake')
  on conflict (token_hash) do update
    set user_id = excluded.user_id, device_id = excluded.device_id, kind = excluded.kind,
        step = 'code', code_hash = null, code_sent_at = null, code_expires_at = null,
        attempts = 0, selfie = null, created_at = now(),
        expires_at = now() + interval '30 minutes', done_at = null;
  select '+' || u.phone into number from auth.users u where u.id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (owner, owner, 'recovery.started', jsonb_build_object('kind', 'wake'), phone);
  return number;
end;
$$;

-- After the code and a matched selfie: the hold is lifted. Returns the kind
-- that was lifted (dormant or restricted).
create function public.wake_finish(token bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.recoveries%rowtype := public.recover_request(token);
  hold text;
begin
  if r.kind <> 'wake' or r.step <> 'new' then
    raise exception 'Not ready to wake.' using errcode = '42501';
  end if;
  perform 1 from public.profiles p where p.id = r.user_id for update;
  hold := public.wakeable_hold(r.user_id);
  if hold is null then
    raise exception 'There is nothing to wake here.' using errcode = '42501';
  end if;
  update public.account_holds
     set lifted_at = now(), lifted_how = 'selfie'
   where user_id = r.user_id and kind = hold and lifted_at is null;
  perform public.account_status_refresh(r.user_id);
  update public.recoveries set step = 'done', done_at = now() where id = r.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (r.user_id, r.user_id, 'account.hold_lifted',
          jsonb_build_object('kind', hold, 'how', 'selfie', 'selfie', r.selfie), r.device_id);
  return hold;
end;
$$;

-- A wake never sets a password or PIN.
create or replace function public.recover_finish(token bytea, new_hash text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.recoveries%rowtype := public.recover_request(token);
begin
  if r.kind not in ('password', 'pin') then
    raise exception 'This recovery doesn''t set a password or PIN.' using errcode = '42501';
  end if;
  if r.step <> 'new' then
    raise exception 'Not at the new-secret step.' using errcode = '42501';
  end if;
  if new_hash is null or new_hash !~ '^\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+$' then
    raise exception 'It must arrive as an Argon2id hash.' using errcode = '22023';
  end if;

  if r.kind = 'password' then
    update auth.users set encrypted_password = new_hash, updated_at = now() where id = r.user_id;
    update public.profiles set password_unchecked_since = null where id = r.user_id;
    -- A new password clears the sign-in lock.
    update public.signin_guards set failures = 0, locked_until = null where user_id = r.user_id;
    update public.sessions set ended_at = now(), ended_reason = 'password_changed'
     where user_id = r.user_id and ended_at is null;
  else
    update public.payment_pins
       set pin_hash = new_hash, set_at = now(), failures = 0, locked_at = null
     where user_id = r.user_id;
    update public.sessions set ended_at = now(), ended_reason = 'pin_reset'
     where user_id = r.user_id and ended_at is null;
  end if;

  update public.recoveries set step = 'done', done_at = now() where id = r.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (r.user_id, r.user_id,
          case r.kind when 'password' then 'password.reset' else 'pin.reset' end,
          jsonb_build_object('selfie', r.selfie, 'notice', 'sms_simulated'), r.device_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Delete my data (M15) learns the allowance's selfies. The holds are kept,
-- like the freezes: a record of what was done to the account, and why.
-- ---------------------------------------------------------------------------

create or replace function public.account_purge(owner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_phone text;
begin
  select '+' || u.phone into old_phone from auth.users u where u.id = owner;

  -- Sign-in and sign-up traces.
  delete from public.sessions where user_id = owner;
  delete from public.device_keys where device_id in (select d.id from public.devices d where d.user_id = owner);
  delete from public.passkeys where user_id = owner;
  delete from public.devices where user_id = owner;
  delete from public.signin_guards where user_id = owner;
  delete from public.signup_codes where signup_id in (select g.id from public.signups g where g.user_id = owner)
                                     or (old_phone is not null and signup_codes.phone = old_phone);
  delete from public.signups where user_id = owner;
  delete from public.notification_choices where user_id = owner;
  -- The website's sign-ins (W2): its sessions, codes and attempts.
  delete from web.sessions where user_id = owner;
  delete from web.codes_sent where user_id = owner;
  delete from web.signin_attempts where user_id = owner;

  -- Secrets and settings.
  delete from public.payment_pins where user_id = owner;
  delete from public.duress_pins where user_id = owner;
  delete from public.duress_alerts where user_id = owner;
  delete from public.trusted_countries where user_id = owner;
  delete from public.own_limits where user_id = owner;
  delete from public.alias_checks where user_id = owner;

  -- Requests and codes, which name numbers and addresses.
  delete from public.approval_codes where user_id = owner;
  delete from public.approvals where user_id = owner;
  delete from public.phone_changes where user_id = owner;
  delete from public.email_changes where user_id = owner;
  delete from public.data_exports where user_id = owner;
  delete from public.recovery_codes where user_id = owner;
  delete from public.recoveries where user_id = owner;
  delete from public.freeze_codes where old_phone is not null and freeze_codes.phone = old_phone;
  delete from public.freeze_requests where user_id = owner;
  delete from public.phone_moves where user_id = owner;

  -- Photos and the address (Tier 3), and selfie tries.
  delete from public.identity_documents where user_id = owner;
  delete from public.identity_rechecks where user_id = owner;
  delete from public.selfie_attempts where user_id = owner;
  delete from public.essentials_selfies where user_id = owner;
  update public.tier3_checks set street = null, city = null, region = null where user_id = owner;

  -- Kept: the ID checks (name, date of birth, hashes, last 4 digits), but
  -- not the phone number NIMC gave.
  update public.identity_checks set nin_phone = null where user_id = owner;

  -- The login: no number, no email, no password.
  update auth.users
     set phone = null, phone_confirmed_at = null, email = null, encrypted_password = null,
         raw_user_meta_data = '{}'::jsonb, updated_at = now()
   where id = owner;
  delete from auth.identities where user_id = owner;
  update public.profiles set display_name = null, purged_at = now() where id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (null, owner, 'account.purged', '{}'::jsonb);
end;
$$;


-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.app_state_rules_for(uuid),
  public.account_status_now(uuid),
  public.account_status_refresh(uuid),
  public.staff_hold_set(bytea, uuid, text, text, text, text, text),
  public.staff_hold_lift(bytea, uuid, text, text),
  public.staff_holds(bytea, uuid),
  public.staff_account_status(bytea, uuid),
  public.hold_for_phone(bytea),
  public.payments_paused_until(uuid),
  public.essentials_day(uuid),
  public.essentials_state(bytea),
  public.essentials_selfie_result(bytea, boolean),
  public.essentials_may_spend(uuid, bigint, bigint, text, boolean),
  public.wakeable_hold(uuid),
  public.wake_begin(bytea, bytea),
  public.wake_finish(bytea)
  from public, anon, authenticated;

grant execute on function
  public.staff_hold_set(bytea, uuid, text, text, text, text, text),
  public.staff_hold_lift(bytea, uuid, text, text),
  public.staff_holds(bytea, uuid),
  public.staff_account_status(bytea, uuid),
  public.hold_for_phone(bytea),
  public.essentials_state(bytea),
  public.essentials_selfie_result(bytea, boolean),
  public.essentials_may_spend(uuid, bigint, bigint, text, boolean),
  public.wake_begin(bytea, bytea),
  public.wake_finish(bytea)
  to service_role;
