-- M3: the selfie steps of M2's flows (forgot password, forgot PIN, new phone,
-- lost phone) use the same check as Tier 1: the camera's photo, matched by
-- the identity provider (simulated) to the NIN's photo, 3 tries in 24 hours
-- (counted with Tier 1's). An account that hasn't verified has no NIN photo
-- to match: its selfie is recorded as "unverified".

alter table public.recoveries drop constraint recoveries_selfie_check;
alter table public.recoveries add constraint recoveries_selfie_check
  check (selfie in ('simulated', 'matched', 'unverified'));
alter table public.phone_moves drop constraint phone_moves_selfie_check;
alter table public.phone_moves add constraint phone_moves_selfie_check
  check (selfie in ('simulated', 'matched', 'unverified'));

-- The NIN's last four digits for an account, once its NIN was confirmed
-- (for the provider to find the photo); null when it never verified.
create function public.verified_nin_last4(owner uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select c.nin_last4 from public.identity_checks c
   where c.user_id = owner and c.confirmed_at is not null
$$;

create function public.recover_nin_last4(token bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.recoveries%rowtype := public.recover_request(token);
begin
  return public.verified_nin_last4(r.user_id);
end;
$$;

create function public.move_nin_last4(token bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.phone_moves%rowtype := public.move_request(token);
begin
  return public.verified_nin_last4(m.user_id);
end;
$$;

-- One selfie for a recovery.
--   matched | no_match (tries_left) | no_tries
create function public.recover_selfie_result(token bytea, matched boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.recoveries%rowtype := public.recover_request(token);
  left_before integer;
  checked boolean;
begin
  if r.step <> 'selfie' then
    raise exception 'Not at the selfie step.' using errcode = '42501';
  end if;
  checked := public.verified_nin_last4(r.user_id) is not null;
  select t.tries_left into left_before from public.selfie_tries(r.user_id) t;
  if left_before = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  insert into public.selfie_attempts (user_id, matched) values (r.user_id, matched is true);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (r.user_id, r.user_id, 'recovery.selfie',
          jsonb_build_object('match', case when not checked then 'unverified' when matched then 'matched' else 'no_match' end),
          r.device_id);
  if matched is true then
    update public.recoveries
       set step = 'new', selfie = case when checked then 'matched' else 'unverified' end
     where id = r.id;
    return query select 'matched'::text, left_before;
    return;
  end if;
  if left_before - 1 = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  return query select 'no_match'::text, left_before - 1;
end;
$$;

-- One selfie for a phone move. A match goes on as the simulated step did.
create function public.move_selfie_result(token bytea, matched boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.phone_moves%rowtype := public.move_request(token);
  left_before integer;
  checked boolean;
  next_step text;
begin
  if m.step <> 'selfie' then
    raise exception 'Not at the selfie step.' using errcode = '42501';
  end if;
  checked := public.verified_nin_last4(m.user_id) is not null;
  select t.tries_left into left_before from public.selfie_tries(m.user_id) t;
  if left_before = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  insert into public.selfie_attempts (user_id, matched) values (m.user_id, matched is true);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (m.user_id, m.user_id, 'move.selfie',
          jsonb_build_object('match', case when not checked then 'unverified' when matched then 'matched' else 'no_match' end));
  if matched is true then
    next_step := case when m.kind = 'new_phone' and public.pin_usable(m.user_id) then 'pin' else 'approve' end;
    update public.phone_moves
       set step = next_step, selfie = case when checked then 'matched' else 'unverified' end,
           approve_expires_at = case when next_step = 'approve'
                                     then now() + (select approve_window from public.move_rules()) end
     where id = m.id;
    return query select 'matched'::text, left_before;
    return;
  end if;
  if left_before - 1 = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  return query select 'no_match'::text, left_before - 1;
end;
$$;

revoke all on function
  public.verified_nin_last4(uuid),
  public.recover_nin_last4(bytea),
  public.move_nin_last4(bytea),
  public.recover_selfie_result(bytea, boolean),
  public.move_selfie_result(bytea, boolean)
  from public, anon, authenticated;

grant execute on function
  public.recover_nin_last4(bytea),
  public.move_nin_last4(bytea),
  public.recover_selfie_result(bytea, boolean),
  public.move_selfie_result(bytea, boolean)
  to service_role;
