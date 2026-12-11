-- ===========================================================================
-- M19 · CYBER X Admin (the control room).
--
--   Its own web app at its own address, with its own accounts: an email, a
--   password and an authenticator-app code. No Cyber X account is ever an
--   admin (Ayora, 24 Nov 2026), so:
--
--   admin_accounts   who may use CYBER X Admin: role 'admin' (may fund, hold
--                    and reset) or 'viewer' (may look and answer)
--   admin_sessions   their sessions: 30 minutes unused, 8 hours in all
--   staff_session    now reads an admin session, so every team function
--                    built since M2 (unfreeze, ID reviews, disputes, the
--                    simulators…) answers only to CYBER X Admin
--   staff_members    gone: the mark on customer accounts
--   profiles.is_test every account is a test account until launch; funding
--                    and reset refuse any that isn't
--
--   Done when (build plan): Ayora can fund, hold and reset any test user in
--   under a minute.
-- ===========================================================================

create table public.admin_accounts (
  id uuid primary key default gen_random_uuid(),
  email text not null unique check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  name text not null check (char_length(btrim(name)) between 2 and 60),
  role text not null check (role in ('admin', 'viewer')),
  password_hash text not null check (password_hash ~ '^\$argon2id\$'),
  -- A temporary password (an invite) must be changed at the first sign-in.
  must_change_password boolean not null default false,
  -- The authenticator's secret, encrypted by the app with ADMIN_KEY.
  totp_secret text,
  totp_confirmed_at timestamptz,
  -- The last 30-second step a code was accepted for: a code works once.
  totp_last_step bigint not null default 0,
  failures integer not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  created_by uuid references public.admin_accounts (id) on delete set null,
  disabled_at timestamptz
);
alter table public.admin_accounts enable row level security;
revoke all on public.admin_accounts from public, anon, authenticated, service_role;

create table public.admin_sessions (
  token_hash bytea primary key check (octet_length(token_hash) = 32),
  admin_id uuid not null references public.admin_accounts (id) on delete cascade,
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  expires_at timestamptz not null,
  ended_at timestamptz
);
create index admin_sessions_admin on public.admin_sessions (admin_id) where ended_at is null;
alter table public.admin_sessions enable row level security;
revoke all on public.admin_sessions from public, anon, authenticated, service_role;

comment on table public.admin_accounts is 'CYBER X Admin''s own accounts. Never a Cyber X customer account. Server only.';
comment on table public.admin_sessions is 'CYBER X Admin sessions. Server only.';

-- The team's columns pointed at customer accounts; they now hold admin ids.
alter table public.account_freezes drop constraint account_freezes_unfrozen_by_fkey;
alter table public.account_holds drop constraint account_holds_lifted_by_fkey;
alter table public.account_holds drop constraint account_holds_set_by_fkey;
alter table public.device_signals drop constraint device_signals_set_by_fkey;
alter table public.dispute_events drop constraint dispute_events_staff_fkey;
alter table public.disputes drop constraint disputes_closed_by_fkey;
alter table public.disputes drop constraint disputes_picked_by_fkey;
alter table public.disputes drop constraint disputes_second_by_fkey;
alter table public.identity_checks drop constraint identity_checks_review_by_fkey;
alter table public.identity_rechecks drop constraint identity_rechecks_requested_by_fkey;
alter table public.phone_moves drop constraint phone_moves_approver_fkey;
alter table public.safe_sales drop constraint safe_sales_settled_by_fkey;
alter table public.tier2_checks drop constraint tier2_checks_review_by_fkey;
alter table public.tier3_checks drop constraint tier3_checks_decided_by_fkey;

drop table public.staff_members;

-- ---------------------------------------------------------------------------
-- Sessions
-- ---------------------------------------------------------------------------

-- The admin behind a live session (and it counts as used), or nothing.
create function public.admin_session(session_token_hash bytea)
returns table (id uuid, email text, name text, role text, must_change_password boolean)
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.admin_sessions s set last_seen_at = now()
   where s.token_hash = session_token_hash and s.ended_at is null
     and s.expires_at > now() and s.last_seen_at > now() - interval '30 minutes';
  if not found then
    return;
  end if;
  return query
    select a.id, a.email, a.name, a.role, a.must_change_password
      from public.admin_sessions s join public.admin_accounts a on a.id = s.admin_id
     where s.token_hash = session_token_hash and a.disabled_at is null and a.totp_confirmed_at is not null;
end;
$$;

-- Every team function's gate: a CYBER X Admin session, never a customer's.
create or replace function public.staff_session(session_token_hash bytea)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  who uuid := (select a.id from public.admin_session(session_token_hash) a where not a.must_change_password);
begin
  if who is null then
    raise exception 'This is for CYBER X Admin.' using errcode = '42501';
  end if;
  return who;
end;
$$;

-- Fund, hold and reset: the admin role only.
create function public.admin_role_session(session_token_hash bytea)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  who uuid := (select a.id from public.admin_session(session_token_hash) a
                where a.role = 'admin' and not a.must_change_password);
begin
  if who is null then
    raise exception 'Only an admin can do this.' using errcode = '42501';
  end if;
  return who;
end;
$$;

create function public.admin_sign_out(session_token_hash bytea)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.admin_sessions set ended_at = now() where token_hash = session_token_hash and ended_at is null
$$;

-- ---------------------------------------------------------------------------
-- Sign-in: email and password, then the authenticator's code
-- ---------------------------------------------------------------------------

-- What the app needs to check a sign-in. An email with no account returns
-- nothing; the app compares against a decoy so it takes as long.
create function public.admin_signin_get(who text)
returns table (id uuid, password_hash text, totp_secret text, totp_confirmed boolean, locked_until timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select a.id, a.password_hash, a.totp_secret, a.totp_confirmed_at is not null,
         case when a.locked_until > now() then a.locked_until end
    from public.admin_accounts a
   where a.email = lower(btrim(who)) and a.disabled_at is null
$$;

-- A wrong password or code: five in a row lock it for 15 minutes. Returns
-- when it's locked until, if it is.
create function public.admin_signin_failed(who uuid)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  until timestamptz;
begin
  update public.admin_accounts a
     set failures = case when a.failures + 1 >= 5 then 0 else a.failures + 1 end,
         locked_until = case when a.failures + 1 >= 5 then now() + interval '15 minutes' else a.locked_until end
   where a.id = who
  returning case when a.locked_until > now() then a.locked_until end into until;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (who, null, 'admin.signin_failed', jsonb_build_object('locked', until is not null));
  return until;
end;
$$;

-- First sign-in: the authenticator's secret (encrypted), until it's confirmed.
create function public.admin_totp_set(who uuid, secret text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.admin_accounts a set totp_secret = secret
   where a.id = who and a.totp_confirmed_at is null and char_length(secret) between 20 and 400;
  return found;
end;
$$;

-- The password and the code were both right: a session. `step` is the code's
-- 30-second step, so a code can't be used twice. ok | replayed | locked.
create function public.admin_signin_ok(who uuid, session_token_hash bytea, step bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.admin_accounts%rowtype;
begin
  if session_token_hash is null or octet_length(session_token_hash) <> 32 then
    raise exception 'A session''s hash is 32 bytes.' using errcode = '22023';
  end if;
  select * into a from public.admin_accounts x where x.id = who and x.disabled_at is null for update;
  if a.id is null or a.totp_secret is null then
    return 'locked';
  end if;
  if a.locked_until > now() then
    return 'locked';
  end if;
  if step <= a.totp_last_step then
    return 'replayed';
  end if;
  update public.admin_accounts x
     set totp_last_step = step, totp_confirmed_at = coalesce(x.totp_confirmed_at, now()), failures = 0, locked_until = null
   where x.id = who;
  insert into public.admin_sessions (token_hash, admin_id, expires_at)
  values (session_token_hash, who, now() + interval '8 hours');
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (who, null, 'admin.signed_in', '{}'::jsonb);
  return 'ok';
end;
$$;

-- A new password (the first sign-in after an invite, or any time).
create function public.admin_password_set(session_token_hash bytea, new_hash text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  who uuid := (select a.id from public.admin_session(session_token_hash) a);
begin
  if who is null or new_hash is null or new_hash !~ '^\$argon2id\$' then
    return false;
  end if;
  update public.admin_accounts a set password_hash = new_hash, must_change_password = false where a.id = who;
  update public.admin_sessions s set ended_at = now()
   where s.admin_id = who and s.ended_at is null and s.token_hash <> session_token_hash;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (who, null, 'admin.password_changed', '{}'::jsonb);
  return true;
end;
$$;

-- The first admin, from the command line (scripts/admin-create.mjs runs it
-- as the database's owner; the app can't call it). Run again for an email
-- that already has an account, it's the way back in after a lost phone or
-- password: the new password, the authenticator set up again, signed out
-- everywhere, switched back on. The role stays as it was.
create function public.admin_bootstrap(who text, called text, new_hash text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  made uuid;
begin
  select a.id into made from public.admin_accounts a where a.email = lower(btrim(who));
  if made is not null then
    update public.admin_accounts a
       set password_hash = new_hash, must_change_password = false, totp_secret = null,
           totp_confirmed_at = null, totp_last_step = 0, failures = 0, locked_until = null,
           disabled_at = null
     where a.id = made;
    update public.admin_sessions s set ended_at = now() where s.admin_id = made and s.ended_at is null;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (made, null, 'admin.recovered', jsonb_build_object('how', 'command line'));
    return made;
  end if;
  insert into public.admin_accounts (email, name, role, password_hash, must_change_password)
  values (lower(btrim(who)), btrim(called), 'admin', new_hash, false)
  returning id into made;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (made, null, 'admin.created', jsonb_build_object('role', 'admin', 'how', 'command line'));
  return made;
end;
$$;

-- An invite, by an admin: the account with a temporary password. invited |
-- taken | invalid.
create function public.admin_invite(session_token_hash bytea, who text, called text, as_role text, temp_hash text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  by_whom uuid := public.admin_role_session(session_token_hash);
  made uuid;
begin
  if as_role not in ('admin', 'viewer') or temp_hash !~ '^\$argon2id\$'
     or lower(btrim(who)) !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(btrim(coalesce(called, ''))) not between 2 and 60 then
    return 'invalid';
  end if;
  if exists (select 1 from public.admin_accounts a where a.email = lower(btrim(who))) then
    return 'taken';
  end if;
  insert into public.admin_accounts (email, name, role, password_hash, must_change_password, created_by)
  values (lower(btrim(who)), btrim(called), as_role, temp_hash, true, by_whom)
  returning id into made;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (by_whom, null, 'admin.created', jsonb_build_object('role', as_role, 'account', made));
  return 'invited';
end;
$$;

-- Everyone with an account, for the Admins page.
create function public.admin_list(session_token_hash bytea)
returns table (id uuid, email text, name text, role text, ready boolean, disabled boolean, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select a.id, a.email, a.name, a.role, a.totp_confirmed_at is not null, a.disabled_at is not null, a.created_at
      from public.admin_accounts a order by a.created_at;
end;
$$;

-- Switch an account off (or back on). Never your own. done | not_found.
create function public.admin_disable(session_token_hash bytea, target uuid, off boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  by_whom uuid := public.admin_role_session(session_token_hash);
begin
  if target = by_whom then
    return 'not_found';
  end if;
  update public.admin_accounts a set disabled_at = case when off then now() end where a.id = target;
  if not found then
    return 'not_found';
  end if;
  if off then
    update public.admin_sessions s set ended_at = now() where s.admin_id = target and s.ended_at is null;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (by_whom, null, 'admin.disabled', jsonb_build_object('account', target, 'off', off));
  return 'done';
end;
$$;

-- A new sign-in for someone else, by an admin (a lost phone or password): a
-- temporary password, and the authenticator set up again at the next
-- sign-in. Signed out everywhere. done | invalid | not_found.
create function public.admin_signin_reset(session_token_hash bytea, target uuid, temp_hash text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  by_whom uuid := public.admin_role_session(session_token_hash);
begin
  if temp_hash !~ '^\$argon2id\$' then
    return 'invalid';
  end if;
  -- Your own password is changed on its own page; your own authenticator,
  -- from the command line.
  if target = by_whom then
    return 'not_found';
  end if;
  update public.admin_accounts a
     set password_hash = temp_hash, must_change_password = true, totp_secret = null,
         totp_confirmed_at = null, totp_last_step = 0, failures = 0, locked_until = null
   where a.id = target;
  if not found then
    return 'not_found';
  end if;
  update public.admin_sessions s set ended_at = now() where s.admin_id = target and s.ended_at is null;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (by_whom, null, 'admin.signin_reset', jsonb_build_object('account', target));
  return 'done';
end;
$$;

-- ---------------------------------------------------------------------------
-- Test accounts: every account until launch
-- ---------------------------------------------------------------------------

create table public.launch_state (
  only_row boolean primary key default true check (only_row),
  launched_at timestamptz
);
alter table public.launch_state enable row level security;
revoke all on public.launch_state from public, anon, authenticated;
insert into public.launch_state default values;

alter table public.profiles add column is_test boolean not null default true;

create function public.profiles_mark_test()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.is_test := (select l.launched_at is null from public.launch_state l);
  return new;
end;
$$;
create trigger profiles_mark_test before insert on public.profiles
  for each row execute function public.profiles_mark_test();

-- ---------------------------------------------------------------------------
-- The control room: find, fund, hold, reset
-- ---------------------------------------------------------------------------

-- People by phone (+234… or 080…), Cyber X ID, alias or name.
create function public.admin_people(session_token_hash bytea, q text)
returns table (
  id uuid, cyberx_id text, display_name text, alias text, phone text, tier smallint, status text,
  is_test boolean, balance bigint
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  wanted text := lower(btrim(coalesce(q, '')));
  digits text := regexp_replace(wanted, '[^0-9]', '', 'g');
begin
  if char_length(wanted) < 2 then
    return;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, null, 'admin.people_searched', jsonb_build_object('q', left(wanted, 40)));
  return query
    select p.id, p.cyberx_id, p.display_name, p.alias, '+' || u.phone, p.tier, p.status::text, p.is_test,
           (select a.balance from public.ledger_accounts a where a.owner = p.id and a.kind = 'wallet')
      from public.profiles p join auth.users u on u.id = p.id
     where p.purged_at is null
       and (lower(p.cyberx_id) = wanted
            or p.alias = ltrim(wanted, '@')
            or position(wanted in lower(coalesce(p.display_name, ''))) > 0
            or (char_length(digits) >= 7 and u.phone like '%' || ltrim(digits, '0')))
     order by p.created_at desc
     limit 20;
end;
$$;

-- Fund a test account (M4's test money), by an admin.
create function public.admin_fund(session_token_hash bytea, target uuid, how_much bigint, note text, key text)
returns table (outcome text, entry bigint, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.admin_role_session(session_token_hash);
  if not coalesce((select p.is_test from public.profiles p where p.id = target), false) then
    return query select 'not_test'::text, null::bigint, null::bigint;
    return;
  end if;
  return query select * from public.staff_add_test_money(session_token_hash, target, how_much, note, key);
end;
$$;

-- Hold or lift (M17's holds), by an admin.
create function public.admin_hold_set(
  session_token_hash bytea, target uuid, hold_kind text, hold_court text, hold_reference text, hold_need text,
  hold_note text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.admin_role_session(session_token_hash);
  return public.staff_hold_set(session_token_hash, target, hold_kind, hold_court, hold_reference, hold_need, hold_note);
end;
$$;

create function public.admin_hold_lift(session_token_hash bytea, target uuid, hold_kind text, lift text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.admin_role_session(session_token_hash);
  return public.staff_hold_lift(session_token_hash, target, hold_kind, lift);
end;
$$;

-- Reset a test account: a fresh start on the same account. The balance back
-- to zero through the ledger; holds and a freeze lifted; PIN and sign-in
-- tries cleared; every phone signed out; open disputes withdrawn; goals,
-- reminders and the Ask X chat gone. The account, its ID checks and its
-- tier stay. reset | not_test | not_found, with what was taken back.
create function public.admin_reset(session_token_hash bytea, target uuid, reason text)
returns table (outcome text, taken bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  by_whom uuid := public.admin_role_session(session_token_hash);
  p public.profiles%rowtype;
  wallet uuid;
  source uuid := (select a.id from public.ledger_accounts a where a.code = 'test_money');
  have bigint;
  d record;
begin
  if reason is null or char_length(btrim(reason)) not between 10 and 200 then
    raise exception 'Say why, in 10 to 200 characters.' using errcode = '22023';
  end if;
  select * into p from public.profiles x where x.id = target and x.purged_at is null for update;
  if p.id is null then
    return query select 'not_found'::text, null::bigint;
    return;
  end if;
  if not p.is_test then
    return query select 'not_test'::text, null::bigint;
    return;
  end if;
  -- Open disputes end first, so anything held for them goes back.
  for d in select x.id from public.disputes x
            where (x.owner = target or x.receiver = target) and x.status in ('open', 'in_review', 'second_look')
  loop
    perform public.dispute_release_hold(d.id, by_whom);
    update public.disputes x set status = 'withdrawn', closed_at = now() where x.id = d.id;
    insert into public.dispute_events (dispute, who, what, body, staff)
    values (d.id, 'team', 'closed', 'Closed: the test account was reset.', by_whom);
  end loop;
  -- The balance, back to the test-money account it came from.
  wallet := public.wallet_of(target);
  perform 1 from public.ledger_accounts a where a.id in (source, wallet) order by a.id for update;
  select a.balance into have from public.ledger_accounts a where a.id = wallet;
  if have > 0 then
    perform public.ledger_post_lines('test_money', 'reset-' || gen_random_uuid(), 'Test account reset', by_whom,
                                     array[wallet, source], array[-have, have]);
  end if;
  -- Holds and a freeze.
  update public.account_holds h
     set lifted_at = now(), lifted_by = by_whom, lifted_how = 'team', lift_note = 'Test account reset'
   where h.user_id = target and h.lifted_at is null;
  update public.account_freezes f
     set unfrozen_at = now(), unfrozen_by = by_whom, unfreeze_note = 'Test account reset'
   where f.user_id = target and f.unfrozen_at is null;
  if p.status = 'frozen_by_user' then
    update public.profiles x set status = 'active' where x.id = target;
  end if;
  perform public.account_status_refresh(target);
  -- Tries, sessions, and what M13 and M16 keep.
  update public.payment_pins x set failures = 0, locked_at = null where x.user_id = target;
  delete from public.signin_guards g where g.user_id = target;
  delete from public.ussd_pin_pauses z where z.user_id = target;
  delete from public.account_secures z where z.user_id = target;
  update public.sessions s set ended_at = now(), ended_reason = 'signed_out'
   where s.user_id = target and s.ended_at is null;
  delete from public.goals g where g.owner = target;
  delete from public.reminders r where r.owner = target;
  delete from public.askx_messages m where m.owner = target;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (by_whom, target, 'admin.reset', jsonb_build_object('reason', btrim(reason), 'taken', greatest(have, 0)));
  return query select 'reset'::text, greatest(have, 0);
end;
$$;

-- The billers and networks, for the simulators' panels.
create function public.staff_providers(session_token_hash bytea)
returns table (code text, name text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select b.code, b.name from public.billers b
    union all
    select n.code, n.name from public.networks n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.admin_session(bytea),
  public.admin_role_session(bytea),
  public.admin_sign_out(bytea),
  public.admin_signin_get(text),
  public.admin_signin_failed(uuid),
  public.admin_totp_set(uuid, text),
  public.admin_signin_ok(uuid, bytea, bigint),
  public.admin_password_set(bytea, text),
  public.admin_bootstrap(text, text, text),
  public.admin_invite(bytea, text, text, text, text),
  public.admin_list(bytea),
  public.admin_disable(bytea, uuid, boolean),
  public.admin_signin_reset(bytea, uuid, text),
  public.profiles_mark_test(),
  public.admin_people(bytea, text),
  public.admin_fund(bytea, uuid, bigint, text, text),
  public.admin_hold_set(bytea, uuid, text, text, text, text, text),
  public.admin_hold_lift(bytea, uuid, text, text),
  public.admin_reset(bytea, uuid, text),
  public.staff_providers(bytea)
  from public, anon, authenticated, service_role;

-- The app reaches funding and holds only through the admin-role doors.
revoke execute on function
  public.staff_add_test_money(bytea, uuid, bigint, text, text),
  public.staff_hold_set(bytea, uuid, text, text, text, text, text),
  public.staff_hold_lift(bytea, uuid, text, text)
  from service_role;

grant execute on function
  public.admin_session(bytea),
  public.admin_sign_out(bytea),
  public.admin_signin_get(text),
  public.admin_signin_failed(uuid),
  public.admin_totp_set(uuid, text),
  public.admin_signin_ok(uuid, bytea, bigint),
  public.admin_password_set(bytea, text),
  public.admin_invite(bytea, text, text, text, text),
  public.admin_list(bytea),
  public.admin_disable(bytea, uuid, boolean),
  public.admin_signin_reset(bytea, uuid, text),
  public.admin_people(bytea, text),
  public.admin_fund(bytea, uuid, bigint, text, text),
  public.admin_hold_set(bytea, uuid, text, text, text, text, text),
  public.admin_hold_lift(bytea, uuid, text, text),
  public.admin_reset(bytea, uuid, text),
  public.staff_providers(bytea)
  to service_role;
