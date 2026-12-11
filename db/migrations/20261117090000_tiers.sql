-- M3 part 1: tiers and limits.
--
-- Each account has a tier (0 = signed up, not verified; 1–3 = the CBN
-- wallet tiers). This adds the limits for each tier, the first-day cap, and
-- one function that answers "may this amount move?". No money moves until
-- M4; M4 calls money_may_move on every payment, with the day's totals from
-- the ledger.
--
-- The numbers are the Nigeria country pack's (src/config/countries/ng.ts),
-- in kobo. A test on each side checks they agree.

-- ---------------------------------------------------------------------------
-- The limits
-- ---------------------------------------------------------------------------

create table public.tier_limits (
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  tier smallint not null check (tier between 1 and 3),
  -- The most that can leave the wallet in one day, in minor units.
  daily_limit bigint not null check (daily_limit > 0),
  -- The most the wallet can hold, or null for no limit.
  max_balance bigint check (max_balance is null or max_balance > 0),
  primary key (country_code, tier)
);

-- The CBN instant-payment rule: for the first hours after an account opens or
-- moves to a new phone, only this much can move, in or out.
create table public.first_day_caps (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  amount bigint not null check (amount > 0),
  hours integer not null check (hours between 1 and 168)
);

insert into public.tier_limits (country_code, tier, daily_limit, max_balance) values
  ('NG', 1, 5000000, 30000000),
  ('NG', 2, 20000000, 50000000),
  ('NG', 3, 500000000, null);
insert into public.first_day_caps (country_code, amount, hours) values ('NG', 2000000, 24);

alter table public.tier_limits enable row level security;
alter table public.first_day_caps enable row level security;
revoke all on public.tier_limits, public.first_day_caps from public, anon, authenticated;

comment on table public.tier_limits is 'Each tier''s limits per country, in minor units. Server only.';
comment on table public.first_day_caps is 'The cap on money moving just after an account opens or changes phone. Server only.';

-- When the account opened (reached Tier 1): the first-day cap starts here.
alter table public.profiles add column opened_at timestamptz;

-- ---------------------------------------------------------------------------
-- Raising a tier (used by the verification steps in parts 2–6)
-- ---------------------------------------------------------------------------

create function public.profile_raise_tier(owner uuid, new_tier smallint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  current smallint;
begin
  if new_tier is null or new_tier not between 1 and 3 then
    raise exception 'A tier is 1, 2 or 3.' using errcode = '22023';
  end if;
  select p.tier into current from public.profiles p where p.id = owner for update;
  if current is null then
    raise exception 'There is no such account.' using errcode = '42501';
  end if;
  -- One step at a time, and never down here (a re-check that fails is the
  -- team's decision, made elsewhere).
  if new_tier <> current + 1 then
    raise exception 'Tier % follows tier %, not %.', current + 1, current, new_tier using errcode = '22023';
  end if;
  update public.profiles
     set tier = new_tier, opened_at = coalesce(opened_at, now())
   where id = owner;
end;
$$;

-- ---------------------------------------------------------------------------
-- What an account may do
-- ---------------------------------------------------------------------------

-- The account's tier, its limits, and the first-day cap if it is running.
create function public.limits_for(owner uuid)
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
  -- The cap runs from the later of: the account opening, and this phone
  -- becoming the account's phone (a move to a new phone starts it again).
  select greatest(p.opened_at, d.activated_at) into started
    from public.devices d where d.user_id = owner and d.is_active;
  started := coalesce(started, p.opened_at);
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

-- May this amount move? The caller (M4's ledger) gives the totals it knows:
--   direction           'out' (leaving the wallet) or 'in' (arriving)
--   sent_today          what has already left today, in minor units
--   balance             the wallet's balance now
--   moved_in_cap        what has moved in or out since the first-day cap began
-- Returns whether it may, and if not, why:
--   not_verified, unavailable (frozen, held or closed), daily_limit,
--   balance_limit, first_day_cap, invalid
create function public.money_may_move(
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

-- What a signed-in screen shows: this session's account tier and limits.
create function public.session_limits(session_token_hash bytea)
returns table (
  tier smallint, daily_limit bigint, max_balance bigint, cap_amount bigint, cap_until timestamptz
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
    select l.tier, l.daily_limit, l.max_balance, l.cap_amount, l.cap_until
      from public.limits_for(s.user_id) l;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.profile_raise_tier(uuid, smallint),
  public.limits_for(uuid),
  public.money_may_move(uuid, text, bigint, bigint, bigint, bigint),
  public.session_limits(bytea)
  from public, anon, authenticated;

grant execute on function
  public.limits_for(uuid),
  public.money_may_move(uuid, text, bigint, bigint, bigint, bigint),
  public.session_limits(bytea)
  to service_role;
