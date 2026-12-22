-- ===========================================================================
-- Website · codes by email while texts are off (codebase2)
--
-- The app sends a sign-in code to the account's verified email until a
-- text provider is on (Ayora, 14 Dec 2026: 20261214090000_email_connect).
-- The website's sign-in gets the same: this door gives the website the
-- email of the one account in a sign-in that is already past its password
-- (or is a code-only sign-in), and nothing for anything else. It can't be
-- used to look up whose email a number is: there is no number to give it.
-- ===========================================================================

-- The verified email of the account in this sign-in, or null (no such
-- sign-in, not past the password, no email, or the account is closed).
create function web.signin_code_email(token bytea)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  a web.signin_attempts;
begin
  if token is null or octet_length(token) <> 32 then
    raise exception 'A browser secret arrives as a 32-byte hash.' using errcode = '22023';
  end if;
  select x.* into a from web.signin_attempts x
   where x.token_hash = token and x.done_at is null and x.expires_at > now();
  if a.id is null or a.user_id is null or a.method = 'passkey'
     or (a.method = 'password' and a.password_ok_at is null) then
    return null;
  end if;
  return (select u.email::text
            from auth.users u
            join public.profiles p on p.id = u.id
           where u.id = a.user_id and u.email is not null and p.status::text <> 'closed');
end;
$$;

comment on function web.signin_code_email(bytea) is
  'The verified email of the account in a sign-in past its password, for a code while texts are off.';

revoke execute on function web.signin_code_email(bytea) from public, anon, authenticated, service_role;
grant execute on function web.signin_code_email(bytea) to cyberx_website;
