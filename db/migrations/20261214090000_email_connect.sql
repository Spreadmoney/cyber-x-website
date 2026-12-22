-- Profile › Email through Connect with Google (Ayora, 14 Dec 2026).
--
-- An email is added or changed from Profile the way it is at sign-up: the
-- person goes to Google's own screen and comes back with the one address
-- Google has verified. This keeps that address on the account. Typed
-- addresses with a link (email_change_begin / _confirm) stay for where
-- Google isn't set up.
--
--   email_connect(session, address)  changed | same | taken
--
-- Codes by email until texts are on (Ayora, 14 Dec 2026): while no text can
-- be sent, a code goes to the verified email of the account that has the
-- number.
--
--   code_email_for(phone)            that account's email, or null

create function public.email_connect(session_token_hash bytea, new_address text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  clean text := lower(btrim(new_address));
begin
  select * into s from public.session_unlocked(session_token_hash);
  if clean is null or char_length(clean) > 254 or clean !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'An email address is needed.' using errcode = '22023';
  end if;
  if exists (select 1 from auth.users u where u.id = s.user_id and lower(u.email) = clean) then
    return 'same';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = clean and u.id <> s.user_id) then
    return 'taken';
  end if;
  update auth.users set email = clean where id = s.user_id;
  -- A link still waiting for another address is no longer wanted.
  update public.email_changes set cancelled_at = now()
   where user_id = s.user_id and confirmed_at is null and cancelled_at is null;
  -- The same record a link leaves, so the same security alert goes out.
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'email.changed', jsonb_build_object('by', 'google'), s.device_id);
  return 'changed';
end;
$$;

comment on function public.email_connect(bytea, text) is
  'Keeps the address Google verified as the account''s email (Profile, PRF 1.06).';

revoke all on function public.email_connect(bytea, text) from public, anon, authenticated;
grant execute on function public.email_connect(bytea, text) to service_role;

-- The email a code for this number may go to: the open account's own, and
-- nobody else's. Null for a number with no account, or an account with no
-- email (the code then shows on the screen in test mode, as before).
create function public.code_email_for(for_phone text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select u.email::text
    from auth.users u
    join public.profiles p on p.id = u.id
   -- Named apart from the column: "phone" alone would be the account's own.
   where u.phone = regexp_replace(coalesce(code_email_for.for_phone, ''), '\D', '', 'g')
     and u.email is not null
     and p.status::text <> 'closed'
   limit 1
$$;

comment on function public.code_email_for(text) is
  'The verified email of the open account with this number, for a code while texts are off.';

revoke all on function public.code_email_for(text) from public, anon, authenticated;
grant execute on function public.code_email_for(text) to service_role;
