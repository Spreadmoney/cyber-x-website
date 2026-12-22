-- Connect with Google at sign-up (ACC 2.05), 11 Dec 2026.
--
-- "Connect with Google" hands off to Google's own screen and comes back with
-- an address Google has verified. Cyber X keeps the address and nothing else
-- from Google: no name, no picture, no Google account number. The address is
-- a record outside the app (receipts, statements, copies of security alerts);
-- it is never used to sign in or to get back into an account.
--
-- The address waits on the sign-up until the account is made, like the
-- passkey does, and is cleared from the sign-up when it is.

alter table public.signups
  add column email text
    check (email is null
           or (char_length(email) <= 254 and email = lower(email)
               and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'));

comment on column public.signups.email is
  'The address Google verified at ACC 2.05, until the account is made. Lower case.';

-- ACC 2.05 after Google's screen. The server calls this only with an address
-- Google has just said is verified, for the sign-up that asked.
--   connected  kept; the sign-up moves on (or stays where it already was)
--   taken      another account has this address: nothing is kept
create function public.signup_set_email(hash bytea, address text)
returns table (outcome text, step public.signup_step)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s public.signups%rowtype := public.signup_ready(hash, 'email');
  clean text := lower(btrim(coalesce(address, '')));
begin
  if char_length(clean) > 254 or clean !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'An email address is needed.' using errcode = '22023';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = clean) then
    return query select 'taken'::text, s.step;
    return;
  end if;
  update public.signups
     set email = clean,
         step = case when signups.step = 'email' then 'passkey'::public.signup_step else signups.step end
   where id = s.id;
  return query select 'connected'::text, g.step from public.signups g where g.id = s.id;
end;
$$;

-- "Skip for now" after an address was connected (someone went back and
-- changed their mind) forgets the address.
create or replace function public.signup_skip_email(hash bytea)
returns public.signup_step
language plpgsql
security definer
set search_path = ''
as $$
declare
  s public.signups%rowtype := public.signup_ready(hash, 'email');
begin
  update public.signups
     set email = null,
         step = case when step = 'email' then 'passkey'::public.signup_step else step end
   where id = s.id;
  return (select step from public.signups where id = s.id);
end;
$$;

-- Create account (ACC 2.07), as before, and now with the connected address:
-- everything at once, or nothing. Returns the new Cyber X ID.
create or replace function public.signup_create_account(
  hash bytea,
  password_hash text,
  device_label text,
  device_platform text
)
returns table (user_id uuid, cyberx_id text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s public.signups%rowtype := public.signup_ready(hash, 'password');
  -- The account takes the sign-up's own id. The passkey made at ACC 2.06 was
  -- told that id as its owner, so the phone can name the account at sign-in.
  new_id uuid := s.id;
  new_device uuid;
  -- Supabase keeps phone numbers without the plus sign.
  plain_phone text := ltrim(s.phone, '+');
  -- The address connected at ACC 2.05, unless another account has taken it
  -- since. An email is optional: it never stops an account being made.
  new_email text := case
    when s.email is not null
         and not exists (select 1 from auth.users u where lower(u.email) = s.email)
    then s.email
  end;
begin
  -- Only an Argon2id hash: never a password, never a weaker hash.
  if password_hash is null or password_hash !~ '^\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+/]+\$[A-Za-z0-9+/]+$' then
    raise exception 'The password must arrive as an Argon2id hash.' using errcode = '22023';
  end if;
  if public.phone_has_account(s.phone) then
    raise exception 'That number already has an account.' using errcode = '23505';
  end if;

  -- The login. Written the way Supabase Auth writes its own rows, so its
  -- tools and its sign-in keep working with accounts made here.
  insert into auth.users (
    instance_id, id, aud, role, phone, phone_confirmed_at, email, encrypted_password,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change
  ) values (
    '00000000-0000-0000-0000-000000000000', new_id, 'authenticated', 'authenticated',
    plain_phone, s.phone_verified_at, new_email, password_hash,
    jsonb_build_object('provider', 'phone', 'providers', jsonb_build_array('phone')),
    '{}'::jsonb, now(), now(),
    '', '', '', ''
  );
  insert into auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
  values (
    new_id::text, new_id,
    jsonb_build_object('sub', new_id::text, 'phone', plain_phone, 'phone_verified', true),
    'phone', now(), now()
  );

  -- The profile and its Cyber X ID were made by the trigger on auth.users.
  update public.profiles set display_name = s.first_name where id = new_id;

  insert into public.consents (user_id, kind, version, given_at)
  select new_id, c.kind, s.consent_version, c.given_at
    from (values
      ('adult', s.adult_at), ('terms', s.terms_at),
      ('nin_check', s.nin_check_at), ('selfie', s.selfie_at),
      ('news', case when s.news_opt_in then s.terms_at end)
    ) as c (kind, given_at)
   where c.given_at is not null;

  insert into public.devices (user_id, label, platform)
  values (new_id, device_label, device_platform)
  returning id into new_device;

  if s.passkey_credential_id is not null then
    insert into public.passkeys (
      user_id, device_id, credential_id, public_key, sign_count, transports, backed_up
    ) values (
      new_id, new_device, s.passkey_credential_id, s.passkey_public_key,
      s.passkey_sign_count, s.passkey_transports, s.passkey_backed_up
    );
  end if;

  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (
    new_id, new_id, 'signup.completed',
    jsonb_build_object(
      'passkey', s.passkey_credential_id is not null,
      'sim_flagged', s.sim_flagged_at is not null,
      'email', new_email is not null,
      'consent_version', s.consent_version
    ),
    new_device
  );

  -- The sign-up is finished. It keeps nothing it no longer needs.
  update public.signups
     set step = 'done',
         user_id = new_id,
         passkey_credential_id = null,
         passkey_public_key = null,
         passkey_challenge = null,
         passkey_challenge_at = null,
         email = null
   where id = s.id;

  return query select new_id, p.cyberx_id from public.profiles p where p.id = new_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function public.signup_set_email(bytea, text) from public, anon, authenticated;
grant execute on function public.signup_set_email(bytea, text) to service_role;
