-- ===========================================================================
-- Website · W4 · Check a payment on the website (codebase2)
--
-- "Got a receipt or a payment alert? Check it's real." Anyone, signed in or
-- not, types the reference and the amount from a receipt. The website asks
-- this function, through its own login (cyberx_website, W0.4), and shows
-- Real or Not found.
--
--   Match     M14's receipt_check as it is (a finished payment, by its
--             reference), and the amount must match too. A right reference
--             with the wrong amount is "not found": the real amount is never
--             told, so a receipt can't be fixed up by guessing.
--   Names     First name and an initial, "Maryam B.", never a full name, an
--             alias, a Cyber X ID or an account number.
--   Limit     Per visitor (a hash of the browser's network address): 20
--             checks in 10 minutes, then checks pause from there for 15
--             minutes. Every check counts, real or not: the risk is guessing
--             references, not wrong answers.
--
-- The table lives in the web section and is readable by nobody but its
-- owner. Pauses are written to the app's audit log, marked "website".
-- ===========================================================================

create function web.check_rules()
returns table (visitor_checks integer, visitor_window interval, visitor_pause interval)
language sql
immutable
set search_path = ''
as $$
  select 20, interval '10 minutes', interval '15 minutes'
$$;

-- Checks made from one visitor (a hash of their network address).
create table web.check_visitors (
  visitor_hash bytea primary key check (octet_length(visitor_hash) = 32),
  checks integer not null default 0,
  window_started_at timestamptz not null default now(),
  paused_until timestamptz
);
comment on table web.check_visitors is 'Receipt checks per visitor, for the website''s limit. Owner only.';
alter table web.check_visitors enable row level security;
revoke all on web.check_visitors from public, anon, authenticated, service_role, cyberx_website;

-- "Maryam B.": the first name and the initial of the next, or just the one
-- name, or nothing without a name.
create function web.short_name(full_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(concat_ws(' ', words[1], case when words[2] is not null then upper(left(words[2], 1)) || '.' end), '')
    from (select regexp_split_to_array(btrim(coalesce(full_name, '')), '\s+') as words) w
   where words[1] <> ''
$$;

-- One check. Returns one row:
--   outcome      'paused': checks are paused for this visitor until paused_until
--                'real':   a finished Cyber X payment matches the reference
--                          and the amount; amount, done_at and the two short
--                          names say what it was
--                'not_found': nothing matches (a wrong reference, a wrong
--                          amount, a held or undone payment, or none at all)
create function web.check_payment(visitor bytea, ref text, how_much bigint)
returns table (outcome text, paused_until timestamptz, amount bigint, done_at timestamptz, from_name text, to_name text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  rules record;
  v web.check_visitors%rowtype;
  found record;
begin
  if visitor is null or octet_length(visitor) <> 32 then
    raise exception 'A visitor is 32 bytes.' using errcode = '22023';
  end if;
  if how_much is null or how_much <= 0 then
    raise exception 'An amount is more than nothing.' using errcode = '22023';
  end if;
  select * into rules from web.check_rules();

  insert into web.check_visitors (visitor_hash) values (visitor) on conflict do nothing;
  select * into v from web.check_visitors c where c.visitor_hash = visitor for update;
  if v.paused_until is not null and v.paused_until > now() then
    return query select 'paused'::text, v.paused_until, null::bigint, null::timestamptz, null::text, null::text;
    return;
  end if;
  if v.window_started_at <= now() - rules.visitor_window then
    v.checks := 0;
    v.window_started_at := now();
  end if;
  v.checks := v.checks + 1;
  if v.checks > rules.visitor_checks then
    v.paused_until := now() + rules.visitor_pause;
    v.checks := 0;
    v.window_started_at := now();
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (null, null, 'website.check_paused', jsonb_build_object('until', v.paused_until));
    update web.check_visitors
       set checks = v.checks, window_started_at = v.window_started_at, paused_until = v.paused_until
     where visitor_hash = visitor;
    return query select 'paused'::text, v.paused_until, null::bigint, null::timestamptz, null::text, null::text;
    return;
  end if;
  update web.check_visitors
     set checks = v.checks, window_started_at = v.window_started_at, paused_until = null
   where visitor_hash = visitor;

  select r.outcome, r.amount, r.done_at into found from public.receipt_check(ref) r limit 1;
  if found.outcome = 'real' and found.amount = how_much then
    return query
      select 'real'::text, null::timestamptz, x.amount, x.done_at,
             web.short_name(a.display_name), web.short_name(b.display_name)
        from public.sends x
        left join public.profiles a on a.id = x.payer
        left join public.profiles b on b.id = x.payee
       where x.reference = upper(btrim(coalesce(ref, ''))) and x.status = 'sent'
       limit 1;
    return;
  end if;
  return query select 'not_found'::text, null::timestamptz, null::bigint, null::timestamptz, null::text, null::text;
end;
$$;

revoke execute on function web.check_rules(), web.short_name(text), web.check_payment(bytea, text, bigint)
  from public, anon, authenticated, service_role;
grant execute on function web.check_payment(bytea, text, bigint) to cyberx_website;
