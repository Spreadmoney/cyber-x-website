-- M15 part 4: Advanced Security (PRF 2.06–2.08b, 9.01–9.03).
--
-- Rules:
-- - Trusted countries (2.06): the home country is always there. Adding one
--   needs "Confirm it's you", takes 24 hours to take effect, and can be
--   cancelled in that time. Removing one works at once. At most 10.
-- - Duress PIN (2.08): 4 digits, never the Payment PIN, kept only as a slow
--   hash. Setting or removing it needs "Confirm it's you". Unlocking with it
--   (ACC 4.04) opens Cyber X as the Payment PIN does, and quietly puts an
--   alert on the team page. Nothing the person sees says it was used.
-- - Advanced Security (9.01–9.03) is on once this phone has a passkey and a
--   duress PIN is set; trusted countries start with the home country.
--   Recovery contacts join the list with mutuals (M8).

-- ---------------------------------------------------------------------------
-- Trusted countries
-- ---------------------------------------------------------------------------

create table public.trusted_countries (
  user_id uuid not null references public.profiles (id) on delete cascade,
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  added_at timestamptz not null default now(),
  active_from timestamptz not null,
  primary key (user_id, country_code)
);

comment on table public.trusted_countries is
  'Countries where sign-in skips the extra checks (PRF 2.06). The home country is implied. Server only.';
alter table public.trusted_countries enable row level security;
revoke all on public.trusted_countries from public, anon, authenticated;

create function public.trusted_country_list(session_token_hash bytea)
returns table (country_code text, home boolean, active_from timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select p.country_code, true, p.created_at from public.profiles p where p.id = s.user_id
    union all
    select t.country_code, false, t.active_from from public.trusted_countries t
     where t.user_id = s.user_id
       and t.country_code <> (select p.country_code from public.profiles p where p.id = s.user_id)
    order by 2 desc, 3;
end;
$$;

-- 'added' | 'home' | 'already' | 'too_many' (after "Confirm it's you").
create function public.trusted_country_add(session_token_hash bytea, code text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  clean text := upper(btrim(code));
begin
  if clean is null or clean !~ '^[A-Z]{2}$' then
    raise exception 'A two-letter country code is needed.' using errcode = '22023';
  end if;
  select * into s from public.security_confirmed(session_token_hash, 'trusted_country')
    as x(session_id uuid, user_id uuid, device_id uuid);
  if exists (select 1 from public.profiles p where p.id = s.user_id and p.country_code = clean) then
    return 'home';
  end if;
  if exists (select 1 from public.trusted_countries t where t.user_id = s.user_id and t.country_code = clean) then
    return 'already';
  end if;
  if (select count(*) from public.trusted_countries t where t.user_id = s.user_id) >= 10 then
    return 'too_many';
  end if;
  insert into public.trusted_countries (user_id, country_code, active_from)
  values (s.user_id, clean, now() + interval '24 hours');
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'trusted_country.added',
          jsonb_build_object('country', clean, 'active_from', now() + interval '24 hours'), s.device_id);
  return 'added';
end;
$$;

-- Cancelling a waiting one, or removing an active one: at once, no check
-- needed (it makes the account safer).
create function public.trusted_country_remove(session_token_hash bytea, code text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  delete from public.trusted_countries t where t.user_id = s.user_id and t.country_code = upper(btrim(code));
  if not found then
    return false;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'trusted_country.removed', jsonb_build_object('country', upper(btrim(code))), s.device_id);
  return true;
end;
$$;

-- ---------------------------------------------------------------------------
-- Duress PIN
-- ---------------------------------------------------------------------------

create table public.duress_pins (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  pin_hash text not null
    check (pin_hash ~ '^\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+$'),
  set_at timestamptz not null default now()
);

create table public.duress_alerts (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  device_id uuid,
  occurred_at timestamptz not null default now(),
  seen_at timestamptz,
  seen_by uuid
);
create index duress_alerts_waiting on public.duress_alerts (occurred_at desc) where seen_at is null;

comment on table public.duress_pins is 'Each person''s duress PIN (PRF 2.08), as an Argon2id hash. Server only.';
comment on table public.duress_alerts is 'Unlocks with a duress PIN, for the team. Never shown to the person. Server only.';
alter table public.duress_pins enable row level security;
alter table public.duress_alerts enable row level security;
revoke all on public.duress_pins, public.duress_alerts from public, anon, authenticated;

-- The Payment PIN's hash, so the server can make sure the duress PIN differs.
create function public.duress_payment_pin(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select p.pin_hash from public.payment_pins p where p.user_id = s.user_id);
end;
$$;

create function public.duress_set(session_token_hash bytea, new_pin_hash text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  if new_pin_hash is null or new_pin_hash !~ '^\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+$' then
    raise exception 'The PIN must arrive as an Argon2id hash.' using errcode = '22023';
  end if;
  select * into s from public.security_confirmed(session_token_hash, 'duress')
    as x(session_id uuid, user_id uuid, device_id uuid);
  if not exists (select 1 from public.payment_pins p where p.user_id = s.user_id and p.locked_at is null) then
    raise exception 'Set a Payment PIN first.' using errcode = '42501';
  end if;
  insert into public.duress_pins (user_id, pin_hash) values (s.user_id, new_pin_hash)
  on conflict (user_id) do update set pin_hash = excluded.pin_hash, set_at = now();
  -- Logged without saying what: someone reading the person's own history
  -- over their shoulder learns nothing.
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'security.updated', '{}'::jsonb, s.device_id);
end;
$$;

create function public.duress_remove(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.security_confirmed(session_token_hash, 'duress_off')
    as x(session_id uuid, user_id uuid, device_id uuid);
  delete from public.duress_pins where user_id = s.user_id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'security.updated', '{}'::jsonb, s.device_id);
end;
$$;

-- For the Payment PIN screens: the duress PIN's hash, so a new Payment PIN
-- can't be the same.
create function public.duress_hash(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select d.pin_hash from public.duress_pins d where d.user_id = s.user_id);
end;
$$;

-- Unlocking (ACC 4.04): the duress PIN's hash for a locked session.
create function public.unlock_duress_begin(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_get(session_token_hash);
  if s.user_id is null or not s.locked then
    raise exception 'There is nothing to unlock here.' using errcode = '42501';
  end if;
  return (select d.pin_hash from public.duress_pins d where d.user_id = s.user_id);
end;
$$;

-- The duress PIN was typed: unlock exactly as the Payment PIN does, and
-- alert the team.
create function public.unlock_duress(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_get(session_token_hash);
  if s.user_id is null or not s.locked
     or not exists (select 1 from public.duress_pins d where d.user_id = s.user_id) then
    raise exception 'There is nothing to unlock here.' using errcode = '42501';
  end if;
  update public.payment_pins set failures = 0 where user_id = s.user_id;
  update public.sessions set last_seen_at = now() where token_hash = session_token_hash;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'unlock.succeeded', jsonb_build_object('method', 'pin'), s.device_id);
  insert into public.duress_alerts (user_id, device_id) values (s.user_id, s.device_id);
end;
$$;

-- The team page: alerts not yet seen, newest first.
create function public.staff_duress_alerts(session_token_hash bytea)
returns table (id bigint, cyberx_id text, alias text, display_name text, occurred_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select a.id, p.cyberx_id, p.alias, p.display_name, a.occurred_at
      from public.duress_alerts a join public.profiles p on p.id = a.user_id
     where a.seen_at is null
     order by a.occurred_at desc
     limit 50;
end;
$$;

create function public.staff_duress_seen(session_token_hash bytea, alert bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  target uuid;
begin
  update public.duress_alerts set seen_at = now(), seen_by = staff
   where id = alert and seen_at is null
  returning user_id into target;
  if target is not null then
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (staff, target, 'staff.duress_seen', jsonb_build_object('alert', alert));
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Advanced Security (9.01–9.03)
-- ---------------------------------------------------------------------------

alter table public.profiles add column advanced_security_at timestamptz;

-- Where each part stands, and whether it's on.
create function public.advanced_state(session_token_hash bytea)
returns table (has_passkey boolean, has_pin boolean, duress_on boolean, countries integer, is_on boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select exists (select 1 from public.passkeys k where k.device_id = s.device_id),
           exists (select 1 from public.payment_pins p where p.user_id = s.user_id and p.locked_at is null),
           exists (select 1 from public.duress_pins d where d.user_id = s.user_id),
           1 + (select count(*)::int from public.trusted_countries t where t.user_id = s.user_id),
           (select p.advanced_security_at is not null from public.profiles p where p.id = s.user_id);
end;
$$;

-- 'on' | 'needs_passkey' | 'needs_duress'
create function public.advanced_turn_on(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  st record;
  s record;
begin
  select * into st from public.advanced_state(session_token_hash);
  select * into s from public.session_unlocked(session_token_hash);
  if not st.has_passkey then
    return 'needs_passkey';
  end if;
  if not st.duress_on then
    return 'needs_duress';
  end if;
  update public.profiles set advanced_security_at = coalesce(advanced_security_at, now())
   where id = s.user_id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'advanced_security.on', '{}'::jsonb, s.device_id);
  return 'on';
end;
$$;

-- Removing the passkey or the duress PIN turns Advanced Security off.
create function public.advanced_keep_true()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.profiles set advanced_security_at = null
   where id = old.user_id and advanced_security_at is not null;
  return old;
end;
$$;

create trigger passkeys_advanced_off after delete on public.passkeys
  for each row execute function public.advanced_keep_true();
create trigger duress_advanced_off after delete on public.duress_pins
  for each row execute function public.advanced_keep_true();

-- ---------------------------------------------------------------------------
-- Security (2.01) learns the duress PIN and Advanced Security
-- ---------------------------------------------------------------------------

drop function public.security_overview(bytea);
create function public.security_overview(session_token_hash bytea)
returns table (has_pin boolean, pin_locked boolean, has_passkey boolean, passkeys integer,
               duress_on boolean, advanced_on boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select exists (select 1 from public.payment_pins p where p.user_id = s.user_id),
           exists (select 1 from public.payment_pins p where p.user_id = s.user_id and p.locked_at is not null),
           exists (select 1 from public.passkeys k where k.device_id = s.device_id),
           (select count(*)::int from public.passkeys k where k.user_id = s.user_id),
           exists (select 1 from public.duress_pins d where d.user_id = s.user_id),
           (select p.advanced_security_at is not null from public.profiles p where p.id = s.user_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.trusted_country_list(bytea),
  public.trusted_country_add(bytea, text),
  public.trusted_country_remove(bytea, text),
  public.duress_payment_pin(bytea),
  public.duress_set(bytea, text),
  public.duress_remove(bytea),
  public.duress_hash(bytea),
  public.unlock_duress_begin(bytea),
  public.unlock_duress(bytea),
  public.staff_duress_alerts(bytea),
  public.staff_duress_seen(bytea, bigint),
  public.advanced_state(bytea),
  public.advanced_turn_on(bytea),
  public.advanced_keep_true(),
  public.security_overview(bytea)
  from public, anon, authenticated;

grant execute on function
  public.trusted_country_list(bytea),
  public.trusted_country_add(bytea, text),
  public.trusted_country_remove(bytea, text),
  public.duress_payment_pin(bytea),
  public.duress_set(bytea, text),
  public.duress_remove(bytea),
  public.duress_hash(bytea),
  public.unlock_duress_begin(bytea),
  public.unlock_duress(bytea),
  public.staff_duress_alerts(bytea),
  public.staff_duress_seen(bytea, bigint),
  public.advanced_state(bytea),
  public.advanced_turn_on(bytea),
  public.security_overview(bytea)
  to service_role;
