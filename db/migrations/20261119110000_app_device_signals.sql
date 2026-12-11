-- ===========================================================================
-- M17 App-wide states, part 6: app check (APP 1.01) and screen sharing (3.01)
--
-- A native app can tell when its own copy has been changed or the phone
-- modified (1.01), and when the screen is being shared or recorded (3.01).
-- A browser can't. Until there is a native app (Ayora, 17 Nov), the team
-- switches either one on for an account's phone, and the screens and rules
-- work exactly as they will then:
--
--   app_check       Cyber X won't open on that phone at all.
--   screen_sharing  nothing can be done, and no money can leave, until the
--                   person says they've stopped ("I've stopped sharing"
--                   stands for the native app's own check).
--
-- Each signal belongs to one phone. Switching it on or off is recorded.
-- ===========================================================================

create table public.device_signals (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.devices (id) on delete cascade,
  kind text not null check (kind in ('app_check', 'screen_sharing')),
  set_by uuid references public.profiles (id) on delete set null,
  set_at timestamptz not null default now(),
  cleared_at timestamptz,
  -- 'team', or 'owner' ("I've stopped sharing").
  cleared_by text check (cleared_by in ('team', 'owner')),
  check ((cleared_at is null) = (cleared_by is null))
);
create unique index device_signals_open on public.device_signals (device_id, kind) where cleared_at is null;
alter table public.device_signals enable row level security;
revoke all on public.device_signals from public, anon, authenticated;

comment on table public.device_signals is
  'App check and screen sharing on a phone (APP 1.01, 3.01), switched on by the team until a native app detects them. Server only.';

-- The signals on the phone holding this device secret (sign-in, every page).
create function public.device_signals_for_phone(device_token_hash bytea)
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select g.kind from public.device_signals g
    join public.device_keys dk on dk.device_id = g.device_id
   where dk.token_hash = device_token_hash and g.cleared_at is null
   order by g.kind
$$;

-- The team: on or off for an account's active phone. Returns the change:
-- on | off | unchanged | no_phone
create function public.staff_device_signal(session_token_hash bytea, target uuid, signal text, turn_on boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  phone uuid;
  open_one uuid;
begin
  if signal is null or signal not in ('app_check', 'screen_sharing') then
    raise exception 'Choose app check or screen sharing.' using errcode = '22023';
  end if;
  if target = staff then
    raise exception 'Nobody can change this on their own phone.' using errcode = '42501';
  end if;
  select d.id into phone from public.devices d where d.user_id = target and d.is_active;
  if phone is null then
    return 'no_phone';
  end if;
  select g.id into open_one from public.device_signals g
   where g.device_id = phone and g.kind = signal and g.cleared_at is null;
  if turn_on and open_one is null then
    insert into public.device_signals (device_id, kind, set_by) values (phone, signal, staff);
  elsif not turn_on and open_one is not null then
    update public.device_signals set cleared_at = now(), cleared_by = 'team' where id = open_one;
  else
    return 'unchanged';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (staff, target, case when turn_on then 'device.signal_on' else 'device.signal_off' end,
          jsonb_build_object('signal', signal, 'simulated', true), phone);
  return case when turn_on then 'on' else 'off' end;
end;
$$;

-- What the team page shows for an account's active phone.
create function public.staff_device_signals(session_token_hash bytea, target uuid)
returns setof text
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select g.kind from public.device_signals g
      join public.devices d on d.id = g.device_id and d.is_active
     where d.user_id = target and g.cleared_at is null
     order by g.kind;
end;
$$;

-- APP 3.01 "I've stopped sharing", on the phone itself.
create function public.screen_sharing_stopped(device_token_hash bytea)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  open_one public.device_signals%rowtype;
  owner uuid;
begin
  select g.* into open_one from public.device_signals g
    join public.device_keys dk on dk.device_id = g.device_id
   where dk.token_hash = device_token_hash and g.kind = 'screen_sharing' and g.cleared_at is null;
  if open_one.id is null then
    return false;
  end if;
  update public.device_signals set cleared_at = now(), cleared_by = 'owner' where id = open_one.id;
  select d.user_id into owner from public.devices d where d.id = open_one.device_id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (owner, owner, 'device.signal_off', jsonb_build_object('signal', 'screen_sharing', 'by', 'owner'),
          open_one.device_id);
  return true;
end;
$$;

-- No money leaves while the account's phone is sharing its screen.
create function public.screen_shared(owner uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.device_signals g
      join public.devices d on d.id = g.device_id and d.is_active
     where d.user_id = owner and g.kind = 'screen_sharing' and g.cleared_at is null
  )
$$;

-- money_may_move learns 'screen_shared'.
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
  -- The screen is being shared (APP 3.01): nothing leaves until it stops.
  if direction = 'out' and public.screen_shared(owner) then
    return query select false, 'screen_shared'::text;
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

revoke all on function
  public.device_signals_for_phone(bytea),
  public.staff_device_signal(bytea, uuid, text, boolean),
  public.staff_device_signals(bytea, uuid),
  public.screen_sharing_stopped(bytea),
  public.screen_shared(uuid)
  from public, anon, authenticated;

grant execute on function
  public.device_signals_for_phone(bytea),
  public.staff_device_signal(bytea, uuid, text, boolean),
  public.staff_device_signals(bytea, uuid),
  public.screen_sharing_stopped(bytea)
  to service_role;
