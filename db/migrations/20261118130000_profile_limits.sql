-- M15 part 5: Limits (PRF 3.01–3.05).
--
-- Rules:
-- - A person can set their own daily limit, up to their tier's. It never
--   goes above the tier's, whatever was set before.
-- - Lowering works at once, with no check: it only makes the account safer.
-- - Raising takes 2 hours, and needs two checks first: Face ID or the
--   password (3.04), and a code to the account's number (3.05). It can be
--   cancelled while it waits; then the lower limit stays.
-- - Instant payments can be turned off: then nothing can leave the wallet
--   instantly. Money can still arrive.
-- - money_may_move (M4) sees both: the own limit through limits_for, and
--   instant payments switched off as 'instant_off'.

create table public.own_limits (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  daily_limit bigint check (daily_limit is null or daily_limit > 0),
  pending_limit bigint check (pending_limit is null or pending_limit > 0),
  pending_from timestamptz,
  instant_off boolean not null default false,
  updated_at timestamptz not null default now(),
  check ((pending_limit is null) = (pending_from is null))
);

comment on table public.own_limits is
  'Each person''s own daily limit (under their tier''s), a raise waiting 2 hours, and instant payments off (PRF 3). Server only.';
alter table public.own_limits enable row level security;
revoke all on public.own_limits from public, anon, authenticated;

-- The own limit in force now: a raise counts once its 2 hours have passed.
create function public.own_limit_now(owner uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select case when o.pending_from is not null and o.pending_from <= now() then o.pending_limit
              else o.daily_limit end
    from public.own_limits o where o.user_id = owner
$$;

-- The tier's limit, lowered by the person's own.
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
  own bigint := public.own_limit_now(owner);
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
    select p.tier, p.status,
           case when l.daily_limit is null then null else least(l.daily_limit, coalesce(own, l.daily_limit)) end,
           l.max_balance,
           case when started is null then null else cap.amount end,
           case when started is null then null else started + make_interval(hours => cap.hours) end
      from (select 1) one
      left join public.tier_limits l on l.country_code = p.country_code and l.tier = p.tier;
end;
$$;

-- money_may_move learns 'instant_off'.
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
  -- Frozen, held or locked accounts can't send, but can still receive.
  -- A closed account does neither.
  if l.status = 'closed' or (direction = 'out' and l.status <> 'active') then
    return query select false, 'unavailable'::text;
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
-- The Limits screens
-- ---------------------------------------------------------------------------

-- PRF 3.01: everything the screen shows.
create function public.profile_limits(session_token_hash bytea)
returns table (
  tier smallint, tier_limit bigint, daily_limit bigint, pending_limit bigint, pending_from timestamptz,
  instant_off boolean, cap_amount bigint, cap_until timestamptz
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
    select l.tier, t.daily_limit, l.daily_limit,
           case when o.pending_from > now() then o.pending_limit end,
           case when o.pending_from > now() then o.pending_from end,
           coalesce(o.instant_off, false), l.cap_amount, l.cap_until
      from public.limits_for(s.user_id) l
      join public.profiles p on p.id = s.user_id
      left join public.tier_limits t on t.country_code = p.country_code and t.tier = l.tier
      left join public.own_limits o on o.user_id = s.user_id;
end;
$$;

-- A raise whose 2 hours have passed becomes the limit; nothing is lost.
create function public.own_limit_settle(owner uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.own_limits
     set daily_limit = pending_limit, pending_limit = null, pending_from = null, updated_at = now()
   where user_id = owner and pending_from is not null and pending_from <= now()
$$;

-- 3.02 · Lower now: 'lowered' | 'not_lower' | 'not_verified'
create function public.limit_lower(session_token_hash bytea, amount bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  l record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  perform public.own_limit_settle(s.user_id);
  select * into l from public.limits_for(s.user_id);
  if l.daily_limit is null then
    return 'not_verified';
  end if;
  if amount is null or amount <= 0 or amount >= l.daily_limit then
    return 'not_lower';
  end if;
  insert into public.own_limits (user_id, daily_limit) values (s.user_id, amount)
  on conflict (user_id) do update
    set daily_limit = excluded.daily_limit, pending_limit = null, pending_from = null, updated_at = now();
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'limit.lowered', jsonb_build_object('to', amount), s.device_id);
  return 'lowered';
end;
$$;

-- 3.03–3.05 · Raise in 2 hours, after Face ID or the password and a code,
-- both for this amount, on this session, in the last 10 minutes.
-- 'raising' | 'not_higher' | 'over_tier' | 'not_confirmed'
create function public.limit_raise(session_token_hash bytea, amount bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  l record;
  tier_limit bigint;
begin
  select * into s from public.approval_session(session_token_hash);
  if s.session_id is null then
    raise exception 'There is no unlocked session here.' using errcode = '42501';
  end if;
  perform public.own_limit_settle(s.user_id);
  select * into l from public.limits_for(s.user_id);
  select t.daily_limit into tier_limit
    from public.profiles p join public.tier_limits t on t.country_code = p.country_code and t.tier = p.tier
   where p.id = s.user_id;
  if amount is null or l.daily_limit is null or amount <= l.daily_limit then
    return 'not_higher';
  end if;
  if amount > tier_limit then
    return 'over_tier';
  end if;
  if not exists (
       select 1 from public.approvals a
        where a.session_id = s.session_id and a.kind = 'limit_raise' and a.status = 'used'
          and a.method in ('passkey', 'password') and (a.details ->> 'amount')::bigint = amount
          and a.used_at > now() - interval '10 minutes')
     or not exists (
       select 1 from public.approvals a
        where a.session_id = s.session_id and a.kind = 'limit_raise' and a.status = 'used'
          and a.method = 'code' and (a.details ->> 'amount')::bigint = amount
          and a.used_at > now() - interval '10 minutes') then
    return 'not_confirmed';
  end if;
  insert into public.own_limits (user_id, daily_limit, pending_limit, pending_from)
  values (s.user_id, l.daily_limit, amount, now() + interval '2 hours')
  on conflict (user_id) do update
    set daily_limit = coalesce(public.own_limits.daily_limit, l.daily_limit),
        pending_limit = excluded.pending_limit, pending_from = excluded.pending_from, updated_at = now();
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'limit.raise_started',
          jsonb_build_object('to', amount, 'from_time', now() + interval '2 hours'), s.device_id);
  return 'raising';
end;
$$;

-- 3.01b "tap to cancel".
create function public.limit_cancel_raise(session_token_hash bytea)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  update public.own_limits set pending_limit = null, pending_from = null, updated_at = now()
   where user_id = s.user_id and pending_from > now();
  if not found then
    return false;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'limit.raise_cancelled', '{}'::jsonb, s.device_id);
  return true;
end;
$$;

-- 3.01 Instant payments on or off.
create function public.limit_set_instant(session_token_hash bytea, turned_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  insert into public.own_limits (user_id, instant_off) values (s.user_id, not turned_on)
  on conflict (user_id) do update set instant_off = excluded.instant_off, updated_at = now();
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, case when turned_on then 'instant.on' else 'instant.off' end,
          '{}'::jsonb, s.device_id);
end;
$$;

revoke all on function
  public.own_limit_now(uuid),
  public.own_limit_settle(uuid),
  public.profile_limits(bytea),
  public.limit_lower(bytea, bigint),
  public.limit_raise(bytea, bigint),
  public.limit_cancel_raise(bytea),
  public.limit_set_instant(bytea, boolean)
  from public, anon, authenticated;

grant execute on function
  public.profile_limits(bytea),
  public.limit_lower(bytea, bigint),
  public.limit_raise(bytea, bigint),
  public.limit_cancel_raise(bytea),
  public.limit_set_instant(bytea, boolean)
  to service_role;
