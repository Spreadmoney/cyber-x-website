-- ===========================================================================
-- Website · W5 · A payment code's link, opened without the app (codebase2)
--
-- A payment code (RCV 2, M7) is shared as a link, /c/CX-7K2B-1509. Opened
-- by someone without the app, the website shows who is asking and whether
-- the code is still open, never the amount or what it is for: links get
-- forwarded. The app shows the rest once it knows who is signed in.
--
--   Who       The owner's name and alias (their public handle), as the
--             app's own code card shows them.
--   State     open (live), paid (retired after its one payment), cancelled
--             (retired by its owner), expired, or not_real. A code whose one
--             payment is still in its 30 seconds counts as open: the app
--             says "closed" if it is paid by the time the person gets there.
--   Never     the amount, the purpose, the Cyber X ID, a phone number, how
--             many paid it, or the payments.
-- ===========================================================================

create function web.code_link(ref text)
returns table (outcome text, owner_name text, owner_alias text)
language sql
stable
security definer
set search_path = ''
as $$
  select case public.code_status(c)
           when 'live' then 'open'
           when 'paid' then 'paid'
           when 'retired' then 'cancelled'
           when 'expired' then 'expired'
         end,
         nullif(btrim(coalesce(p.display_name, '')), ''),
         p.alias
    from public.pay_codes c
    join public.profiles p on p.id = c.owner
   where c.reference = upper(btrim(coalesce(ref, '')))
  union all
  select 'not_real', null, null
   where not exists (select 1 from public.pay_codes c join public.profiles p on p.id = c.owner
                      where c.reference = upper(btrim(coalesce(ref, ''))))
$$;

revoke execute on function web.code_link(text) from public, anon, authenticated, service_role;
grant execute on function web.code_link(text) to cyberx_website;
