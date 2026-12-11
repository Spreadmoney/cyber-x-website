-- M15 part 3: Security (PRF 2.01–2.04).
--
-- Rules:
-- - Changing the password or the Payment PIN, and removing a passkey, need
--   a "security" approval (Face ID or the password, PRF 2.02) for that very
--   change, used in the last 10 minutes on this session.
-- - Turning on Face ID (2.01b) is confirmed with the Payment PIN: wrong PINs
--   count with every other wrong PIN, and the last one locks the PIN and
--   ends the session, as unlocking does (ACC 4.05).
-- - A new password ends every other session (M2's rule); so does a new PIN.
-- - "This phone and sign-ins" (2.04): the active phone and the last 10
--   sign-ins, from the audit log.

alter table public.sessions drop constraint sessions_ended_reason_check;
alter table public.sessions add constraint sessions_ended_reason_check check (ended_reason in (
  'signed_out', 'expired', 'idle', 'password_changed', 'account_unavailable', 'phone_replaced',
  'locked', 'signed_in_again', 'pin_locked', 'frozen',
  'pin_reset', 'pin_changed'
));

-- ---------------------------------------------------------------------------
-- Confirm with the Payment PIN (2.01b)
-- ---------------------------------------------------------------------------

alter table public.approvals drop constraint approvals_method_check;
alter table public.approvals
  add constraint approvals_method_check check (method in ('passkey', 'code', 'password', 'pin'));

create function public.approval_pin_begin(session_token_hash bytea, request uuid)
returns table (pin_hash text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
begin
  return query
    select p.pin_hash, (select pin_tries from public.unlock_rules()) - p.failures
      from public.payment_pins p
     where p.user_id = a.user_id and p.locked_at is null;
end;
$$;

-- approved | wrong | pin_locked
create function public.approval_pin_result(session_token_hash bytea, request uuid, correct boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
  s record;
  pin public.payment_pins%rowtype;
  tries integer := (select pin_tries from public.unlock_rules());
begin
  select * into s from public.approval_session(session_token_hash);
  select * into pin from public.payment_pins p
   where p.user_id = a.user_id and p.locked_at is null for update;
  if pin.user_id is null then
    raise exception 'There is no Payment PIN to confirm with.' using errcode = '42501';
  end if;
  if coalesce(correct, false) then
    update public.payment_pins set failures = 0 where user_id = a.user_id;
    update public.approvals set status = 'approved', method = 'pin', decided_at = now() where id = a.id;
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (a.user_id, a.user_id, 'approval.approved',
            jsonb_build_object('approval', a.id, 'kind', a.kind, 'method', 'pin'), s.device_id);
    return query select 'approved'::text, tries;
    return;
  end if;
  if pin.failures + 1 < tries then
    update public.payment_pins set failures = failures + 1 where user_id = a.user_id;
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (null, a.user_id, 'approval.pin_wrong',
            jsonb_build_object('approval', a.id, 'tries_left', tries - pin.failures - 1), s.device_id);
    return query select 'wrong'::text, tries - pin.failures - 1;
    return;
  end if;
  update public.payment_pins set failures = 0, locked_at = now() where user_id = a.user_id;
  update public.approvals set status = 'failed', decided_at = now() where id = a.id;
  update public.sessions set ended_at = now(), ended_reason = 'pin_locked'
   where token_hash = session_token_hash;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (null, a.user_id, 'pin.locked', '{}'::jsonb, s.device_id);
  return query select 'pin_locked'::text, 0;
end;
$$;

-- ---------------------------------------------------------------------------
-- Was this change confirmed? (used approval, this session, this change)
-- ---------------------------------------------------------------------------

create function public.security_confirmed(session_token_hash bytea, change text)
returns record
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.approval_session(session_token_hash);
  if s.session_id is null then
    raise exception 'There is no unlocked session here.' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.approvals a
     where a.session_id = s.session_id and a.kind = 'security' and a.status = 'used'
       and a.details ->> 'change' = change
       and a.used_at > now() - interval '10 minutes'
  ) then
    raise exception 'Confirm it''s you first.' using errcode = '42501';
  end if;
  return s;
end;
$$;

-- ---------------------------------------------------------------------------
-- PRF 2.01 · Security
-- ---------------------------------------------------------------------------

create function public.security_overview(session_token_hash bytea)
returns table (has_pin boolean, pin_locked boolean, has_passkey boolean, passkeys integer)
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
           (select count(*)::int from public.passkeys k where k.user_id = s.user_id);
end;
$$;

-- A new password (after "Confirm it's you"). Ends every other session.
create function public.security_change_password(session_token_hash bytea, new_password_hash text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.security_confirmed(session_token_hash, 'password')
    as x(session_id uuid, user_id uuid, device_id uuid);
  -- Logs "password.changed" and ends every other session.
  perform public.session_change_password(session_token_hash, new_password_hash);
end;
$$;

-- A new Payment PIN (after "Confirm it's you"). Ends every other session.
create function public.security_change_pin(session_token_hash bytea, new_pin_hash text)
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
  select * into s from public.security_confirmed(session_token_hash, 'pin')
    as x(session_id uuid, user_id uuid, device_id uuid);
  if not exists (select 1 from public.payment_pins p where p.user_id = s.user_id and p.locked_at is null) then
    raise exception 'There is no Payment PIN to change.' using errcode = '42501';
  end if;
  update public.payment_pins set pin_hash = new_pin_hash, set_at = now(), failures = 0
   where user_id = s.user_id;
  update public.sessions set ended_at = now(), ended_reason = 'pin_changed'
   where user_id = s.user_id and ended_at is null and token_hash <> session_token_hash;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'pin.changed', '{}'::jsonb, s.device_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- PRF 2.03 · Passkeys
-- ---------------------------------------------------------------------------

create function public.security_passkeys(session_token_hash bytea)
returns table (id uuid, device_label text, this_phone boolean, backed_up boolean,
               transports text[], created_at timestamptz, last_used_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select k.id, d.label, k.device_id = s.device_id, k.backed_up, k.transports, k.created_at, k.last_used_at
      from public.passkeys k left join public.devices d on d.id = k.device_id
     where k.user_id = s.user_id
     order by k.created_at desc;
end;
$$;

create function public.security_remove_passkey(session_token_hash bytea, passkey uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.security_confirmed(session_token_hash, 'remove_passkey')
    as x(session_id uuid, user_id uuid, device_id uuid);
  delete from public.passkeys k where k.id = passkey and k.user_id = s.user_id;
  if not found then
    raise exception 'That passkey isn''t yours.' using errcode = '42501';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'passkey.removed', jsonb_build_object('passkey', passkey), s.device_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- PRF 2.04 · This phone and sign-ins
-- ---------------------------------------------------------------------------

create function public.security_phone(session_token_hash bytea)
returns table (label text, platform text, active_since timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select d.label, d.platform, d.activated_at from public.devices d where d.id = s.device_id;
end;
$$;

create function public.security_signins(session_token_hash bytea)
returns table (occurred_at timestamptz, device_label text, this_phone boolean, method text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select a.occurred_at, d.label, a.device_id = s.device_id, a.details ->> 'method'
      from public.audit_log a left join public.devices d on d.id = a.device_id
     where a.subject_id = s.user_id and a.action = 'signin.succeeded'
     order by a.occurred_at desc, a.id desc
     limit 10;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.approval_pin_begin(bytea, uuid),
  public.approval_pin_result(bytea, uuid, boolean),
  public.security_confirmed(bytea, text),
  public.security_overview(bytea),
  public.security_change_password(bytea, text),
  public.security_change_pin(bytea, text),
  public.security_passkeys(bytea),
  public.security_remove_passkey(bytea, uuid),
  public.security_phone(bytea),
  public.security_signins(bytea)
  from public, anon, authenticated;

grant execute on function
  public.approval_pin_begin(bytea, uuid),
  public.approval_pin_result(bytea, uuid, boolean),
  public.security_overview(bytea),
  public.security_change_password(bytea, text),
  public.security_change_pin(bytea, text),
  public.security_passkeys(bytea),
  public.security_remove_passkey(bytea, uuid),
  public.security_phone(bytea),
  public.security_signins(bytea)
  to service_role;
