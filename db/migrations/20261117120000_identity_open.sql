-- M3 part 4: the Payment PIN, and the account opens (IDN 1.06–1.07).
--
-- Once the selfie matches (or the team lets the person on), they choose their
-- Payment PIN. Saving it opens the account: Tier 1, and the first-day cap
-- begins (limits_for).

create function public.identity_open(session_token_hash bytea, new_pin_hash text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  c public.identity_checks%rowtype;
begin
  if new_pin_hash is null or new_pin_hash !~ '^\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+$' then
    raise exception 'The PIN must arrive as an Argon2id hash.' using errcode = '22023';
  end if;
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step <> 'pin' then
    raise exception 'The PIN comes after the selfie.' using errcode = '42501';
  end if;
  -- A PIN can only be there already if it was set some other way; the new one
  -- replaces it, unlocked.
  insert into public.payment_pins (user_id, pin_hash) values (owner, new_pin_hash)
  on conflict (user_id) do update
    set pin_hash = excluded.pin_hash, failures = 0, locked_at = null;
  update public.identity_checks set step = 'done', updated_at = now() where user_id = owner;
  perform public.profile_raise_tier(owner, 1::smallint);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'pin.set', '{}'::jsonb),
         (owner, owner, 'identity.opened', jsonb_build_object('tier', 1));
end;
$$;

revoke all on function public.identity_open(bytea, text) from public, anon, authenticated;
grant execute on function public.identity_open(bytea, text) to service_role;
