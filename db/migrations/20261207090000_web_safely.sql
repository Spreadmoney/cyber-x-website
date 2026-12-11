-- ===========================================================================
-- Website · W6 · Pay me safely without the app (codebase2)
--
-- The website owns the public pages (Ayora, 28 Nov 2026): a seller's link
-- opened by someone without the app, paying by card, and the buyer's order
-- afterwards. M18's WEB 2 functions (safe_public, safe_guest_*) do the work
-- and stay granted to service_role for the app's own pages; these are the
-- website's doors to them, for its role alone (cyberx_website), each
-- giving back only what the page shows.
--
--   The link     who's selling, what, the price, how many days to send, the
--                seller's record (since when, protected sales, scam reports).
--                Never the seller's phone, Cyber X ID or account.
--   Paying       the card partner is simulated (decision 3, M10): the
--                website takes a test card's token and the last 4 digits,
--                never a card number. The money leaves the card partner's
--                account and is held (M9's rules); the buyer gets their
--                order's own code (cyberx.ng/o/8QK3).
--   The order    opened with a 6-digit code texted to the number that paid
--                (10 minutes, 5 tries, one every 45 seconds; 10 asks an hour
--                per visitor), or at once in the browser that paid (an
--                hour). A session lasts 2 hours.
--                Then: cancel until it's sent, It arrived, Something's wrong.
--
-- Rule 8 holds as in M9: the buyer's money is their own, held until
-- delivery, returned or released; nothing is paid out of anyone else's.
-- ===========================================================================

-- The ledger's end-of-transaction check (M4: every entry adds up to zero) is
-- a deferred trigger, so it runs at commit as whoever opened the transaction.
-- From the website that is cyberx_website, which can't read the ledger: a
-- card payment would be held and then refused at the very end. The check
-- now runs with its owner's rights, as the functions that post lines do.
alter function public.ledger_entry_balances() security definer;

-- The seller's link as anyone sees it. outcome: open | closed | not_real.
create function web.safe_link(code text)
returns table (
  outcome text, reference text, item text, price bigint, send_days integer,
  seller_name text, seller_alias text, verified boolean, joined_at timestamptz,
  protected_sales integer, reports integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  p record;
begin
  if code is null or code !~ '^[0-9A-Za-z]{4}$' then
    return query select 'not_real'::text, null::text, null::text, null::bigint, null::integer,
                        null::text, null::text, null::boolean, null::timestamptz, null::integer, null::integer;
    return;
  end if;
  select * into p from public.safe_public(upper(code));
  if p.reference is null then
    return query select 'not_real'::text, null::text, null::text, null::bigint, null::integer,
                        null::text, null::text, null::boolean, null::timestamptz, null::integer, null::integer;
    return;
  end if;
  return query select case when p.status = 'open' then 'open' else 'closed' end::text,
                      p.reference, p.item, p.price, p.send_days, p.seller_name, p.seller_alias,
                      p.verified, p.joined_at, p.protected_sales, p.reports;
end;
$$;

-- Paid by card on the website (the partner simulated; the website has
-- checked the test card's token). held | closed | invalid, with the sale's
-- reference, the order's code and when it must be sent by. The same key
-- twice is the same payment.
create function web.safe_pay(code text, buyer_name text, buyer_phone text, last4 text, key text)
returns table (outcome text, reference text, order_code text, ship_by timestamptz)
language sql
security definer
set search_path = ''
as $$
  select * from public.safe_guest_pay(upper(coalesce(code, '')), buyer_name, buyer_phone, last4, key)
$$;

-- Order codes are four letters, so a stranger could try many. Each visitor
-- (a hash of the browser's network address) may ask for 10 texted codes in
-- an hour, then waits an hour. Every ask counts, found or not.
create function web.safe_rules()
returns table (visitor_codes integer, visitor_window interval, visitor_pause interval)
language sql
immutable
set search_path = ''
as $$
  select 10, interval '1 hour', interval '1 hour'
$$;

create table web.safe_visitors (
  visitor_hash bytea primary key check (octet_length(visitor_hash) = 32),
  asked integer not null default 0,
  window_started_at timestamptz not null default now(),
  paused_until timestamptz
);
comment on table web.safe_visitors is 'Texted order codes asked for per visitor, for the website''s limit. Owner only.';
alter table web.safe_visitors enable row level security;
revoke all on web.safe_visitors from public, anon, authenticated, service_role, cyberx_website;

-- A 6-digit code for the order's phone (the website texts it; here only its
-- hash). sent | too_soon | paused | not_found, with the number to show
-- masked and when another can be asked for.
create function web.safe_order_code(visitor bytea, order_code text, new_code_hash bytea)
returns table (outcome text, phone text, resend_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  rules record;
  v web.safe_visitors%rowtype;
begin
  if visitor is null or octet_length(visitor) <> 32 then
    raise exception 'A visitor is 32 bytes.' using errcode = '22023';
  end if;
  select * into rules from web.safe_rules();
  insert into web.safe_visitors (visitor_hash) values (visitor) on conflict do nothing;
  select * into v from web.safe_visitors c where c.visitor_hash = visitor for update;
  if v.paused_until is not null and v.paused_until > now() then
    return query select 'paused'::text, null::text, v.paused_until;
    return;
  end if;
  if v.window_started_at <= now() - rules.visitor_window then
    v.asked := 0;
    v.window_started_at := now();
  end if;
  v.asked := v.asked + 1;
  if v.asked > rules.visitor_codes then
    v.paused_until := now() + rules.visitor_pause;
    v.asked := 0;
    v.window_started_at := now();
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (null, null, 'website.order_codes_paused', jsonb_build_object('until', v.paused_until));
    update web.safe_visitors
       set asked = v.asked, window_started_at = v.window_started_at, paused_until = v.paused_until
     where visitor_hash = visitor;
    return query select 'paused'::text, null::text, v.paused_until;
    return;
  end if;
  update web.safe_visitors
     set asked = v.asked, window_started_at = v.window_started_at, paused_until = null
   where visitor_hash = visitor;
  return query select * from public.safe_guest_code(upper(coalesce(order_code, '')), new_code_hash);
end;
$$;

-- Open my order with the texted code. opened | wrong | expired | burned | not_found.
create function web.safe_order_open(order_code text, try_hash bytea, session_hash bytea)
returns text
language sql
security definer
set search_path = ''
as $$
  select public.safe_guest_open(upper(coalesce(order_code, '')), try_hash, session_hash)
$$;

-- The browser that paid has the order open at once (it holds the payment's key).
create function web.safe_order_session(order_code text, key text, session_hash bytea)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select public.safe_guest_session(upper(coalesce(order_code, '')), key, session_hash)
$$;

-- The buyer's order, for the session that opened it.
create function web.safe_order(session_hash bytea)
returns table (
  order_code text, reference text, item text, price bigint, buyer_name text, phone text, card_last4 text,
  seller_name text, seller_alias text, status text, settled text, paid_at timestamptz, ship_by timestamptz,
  sent_at timestamptz, sent_how text, sent_proof text, confirm_by timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.safe_guest_order(session_hash)
$$;

-- Cancel (until it's sent), It arrived, or Something's wrong.
-- returned | released | reported | not_allowed | not_found.
create function web.safe_order_act(session_hash bytea, what text, problem_given text, words text)
returns text
language sql
security definer
set search_path = ''
as $$
  select public.safe_guest_act(session_hash, what, problem_given, words)
$$;

revoke execute on function
  web.safe_rules(),
  web.safe_link(text),
  web.safe_pay(text, text, text, text, text),
  web.safe_order_code(bytea, text, bytea),
  web.safe_order_open(text, bytea, bytea),
  web.safe_order_session(text, text, bytea),
  web.safe_order(bytea),
  web.safe_order_act(bytea, text, text, text)
  from public, anon, authenticated, service_role;

grant execute on function
  web.safe_link(text),
  web.safe_pay(text, text, text, text, text),
  web.safe_order_code(bytea, text, bytea),
  web.safe_order_open(text, bytea, bytea),
  web.safe_order_session(text, text, bytea),
  web.safe_order(bytea),
  web.safe_order_act(bytea, text, text, text)
  to cyberx_website;
