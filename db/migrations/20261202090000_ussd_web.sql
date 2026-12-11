-- ===========================================================================
-- M18 · USSD and web (USSD 1, WEB 1–3).
--
--   USSD       *[partner code]#: the phone number the network gives is the
--              account; the Payment PIN for the balance and for sending.
--              Africa's Talking calls the app (decision 1); these functions
--              are what the app's menu asks of the database.
--   WEB 1      Freeze on the web, in the app (decision 4): M2's web sign-in
--              functions, opened to the app's server too.
--   WEB 2      Pay me safely for a buyer without the app (decision 3): the
--              card partner's account pays into the same holding as an app
--              payment, so M9's sending, settling and team page work as
--              they are. Simulated and labelled Test.
--   WEB 3      Checking a payment uses M14's receipt_check as it is.
--
--   Decisions (Ayora, 24 Nov 2026): Africa's Talking sandbox; all four USSD
--   options as drawn; pay by card without the app, simulated; freeze on the
--   web in this app.
-- ===========================================================================

alter table public.account_freezes drop constraint account_freezes_source_check;
alter table public.account_freezes add constraint account_freezes_source_check
  check (source in ('owner_code', 'owner_phone', 'website', 'ussd'));

alter table public.safe_sales drop constraint safe_sales_settled_check;
alter table public.safe_sales add constraint safe_sales_settled_check check (settled is null or settled in
  ('confirmed', 'no_reply', 'not_sent', 'team_released', 'team_returned', 'seller_gone', 'buyer_cancelled'));

-- ---------------------------------------------------------------------------
-- USSD 1
-- ---------------------------------------------------------------------------

create table public.ussd_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- A menu waits this long for a reply (USSD 1.06).
  session_seconds integer not null check (session_seconds between 30 and 600),
  -- USSD 1.03b: "After 5 wrong tries we pause it for 5 minutes."
  pin_tries integer not null check (pin_tries between 1 and 10),
  pin_pause_minutes integer not null check (pin_pause_minutes between 1 and 1440)
);
alter table public.ussd_rules enable row level security;
revoke all on public.ussd_rules from public, anon, authenticated;
insert into public.ussd_rules values ('NG', 180, 5, 5);

-- Where a menu is up to: the gateway sends everything typed so far each
-- time, so only the new answers are worked through.
create table public.ussd_sessions (
  session_id text primary key check (char_length(session_id) between 4 and 120),
  phone text not null check (phone ~ '^\+[1-9][0-9]{7,14}$'),
  processed integer not null default 0 check (processed >= 0),
  state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.ussd_sessions enable row level security;
revoke all on public.ussd_sessions from public, anon, authenticated;

create table public.ussd_pin_pauses (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  failures integer not null default 0,
  paused_until timestamptz
);
alter table public.ussd_pin_pauses enable row level security;
revoke all on public.ussd_pin_pauses from public, anon, authenticated;

-- The account behind a phone number (+234…), if there is one.
create function public.ussd_person(phone_number text)
returns table (user_id uuid, display_name text, alias text, status text, tier smallint, has_pin boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.display_name, p.alias, p.status::text, p.tier,
         exists (select 1 from public.payment_pins x where x.user_id = p.id and x.locked_at is null)
    from auth.users u join public.profiles p on p.id = u.id
   where u.phone = ltrim(phone_number, '+') and p.purged_at is null
$$;

-- A menu's state, made when it starts. expired: the gateway kept it longer
-- than the menu waits (USSD 1.06).
create function public.ussd_session_take(sid text, phone_number text)
returns table (processed integer, state jsonb, expired boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_now public.ussd_sessions%rowtype;
begin
  delete from public.ussd_sessions x where x.updated_at < now() - interval '1 day';
  insert into public.ussd_sessions (session_id, phone) values (sid, phone_number)
  on conflict (session_id) do nothing;
  select * into row_now from public.ussd_sessions x where x.session_id = sid for update;
  if row_now.phone <> phone_number then
    raise exception 'Another phone''s session.' using errcode = '42501';
  end if;
  return query select row_now.processed, row_now.state,
                      row_now.updated_at < now() - make_interval(secs => (select r.session_seconds from public.ussd_rules r));
end;
$$;

create function public.ussd_session_save(sid text, done integer, new_state jsonb)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.ussd_sessions set processed = done, state = new_state, updated_at = now() where session_id = sid
$$;

-- The PIN's hash to compare, and when it's paused until (if it is).
create function public.ussd_pin(person uuid)
returns table (pin_hash text, paused_until timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select p.pin_hash,
         (select z.paused_until from public.ussd_pin_pauses z where z.user_id = person and z.paused_until > now())
    from public.payment_pins p where p.user_id = person and p.locked_at is null
$$;

-- A PIN tried on USSD. Returns when it's paused until (wrong for the last
-- time), or null.
create function public.ussd_pin_result(person uuid, correct boolean)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  rules public.ussd_rules := (select r from public.ussd_rules r where r.country_code = 'NG');
  tries integer;
  until timestamptz;
begin
  if correct then
    delete from public.ussd_pin_pauses z where z.user_id = person;
    return null;
  end if;
  insert into public.ussd_pin_pauses (user_id, failures) values (person, 1)
  on conflict (user_id) do update set failures = case when public.ussd_pin_pauses.paused_until < now()
                                                      then 1 else public.ussd_pin_pauses.failures + 1 end,
                                      paused_until = null
  returning failures into tries;
  if tries >= rules.pin_tries then
    until := now() + make_interval(mins => rules.pin_pause_minutes);
    update public.ussd_pin_pauses set paused_until = until, failures = 0 where user_id = person;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (person, person, 'ussd.pin_paused', jsonb_build_object('until', until));
  end if;
  return until;
end;
$$;

-- USSD 1.03: available, and what's held (Pay me safely, a payment's 30 seconds).
create function public.ussd_balance(person uuid)
returns table (available bigint, held bigint)
language sql
stable
security definer
set search_path = ''
as $$
  select (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(person)),
         coalesce((select sum(s.amount + s.fee) from public.sends s
                    where s.payer = person and s.status in ('held', 'protected')), 0)::bigint
$$;

-- USSD 1.02: your own account number (rule 9: only for your own money).
create function public.ussd_account_number(person uuid)
returns table (bank_name text, account_number text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select p.tier from public.profiles p where p.id = person) < 1 then
    return;
  end if;
  perform public.funding_open(person);
  return query select f.bank_name, f.account_number from public.funding_accounts f
                where f.owner = person order by f.slot limit 1;
end;
$$;

-- USSD 1.04a: an alias or a Cyber X ID, never a phone or account number.
create function public.ussd_lookup(person uuid, candidate text)
returns table (outcome text, cyberx_id text, display_name text, alias text, verified boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  found uuid;
begin
  if candidate is null or char_length(btrim(candidate)) not between 1 and 60
     or btrim(candidate) ~ '^\+?[0-9 ]+$' then
    return query select 'not_found'::text, null::text, null::text, null::text, null::boolean;
    return;
  end if;
  found := public.alias_resolve(candidate);
  if found is null then
    return query select 'not_found'::text, null::text, null::text, null::text, null::boolean;
    return;
  end if;
  if found = person then
    return query select 'self'::text, null::text, null::text, null::text, null::boolean;
    return;
  end if;
  return query select 'found'::text, p.cyberx_id, p.display_name, p.alias, p.tier >= 1
                 from public.profiles p where p.id = found;
end;
$$;

-- USSD 1.04b: can this much go? ok or the app's reasons; the fee; whether
-- 1.04c asks why; too_large: the app's second check is needed.
create function public.ussd_send_check(person uuid, payee_cxid text, how_much bigint)
returns table (outcome text, fee bigint, have bigint, needs_why boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  payee uuid := public.alias_resolve(payee_cxid);
  rules public.send_rules := public.send_rules_for(person);
  may record;
begin
  if payee is null or payee = person or how_much is null or how_much <= 0 then
    return query select 'invalid'::text, 0::bigint, 0::bigint, false;
    return;
  end if;
  select * into may from public.send_may(person, payee, how_much);
  if may.outcome = 'ok' and how_much >= rules.second_check_from then
    return query select 'too_large'::text, may.fee, may.have, false;
    return;
  end if;
  return query select may.outcome, may.fee, may.have,
                      not public.paid_before(person, payee) or how_much >= rules.scam_check_from;
end;
$$;

-- USSD 1.04e: the payment, after the PIN. There's no undo on USSD: it goes
-- at once. The same key again is the same payment.
create function public.ussd_send(person uuid, payee_cxid text, how_much bigint, why_given text, key text)
returns table (outcome text, reference text, fee bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  payee uuid := public.alias_resolve(payee_cxid);
  check_row record;
  from_wallet uuid := public.wallet_of(person);
  holding uuid := public.ledger_system_account('send_holding');
  made bigint;
  ref text;
  done public.sends%rowtype;
begin
  if key is null or char_length(key) not between 8 and 100 then
    raise exception 'A payment needs a key.' using errcode = '22023';
  end if;
  select * into done from public.sends x where x.pay_key = key;
  if done.id is not null then
    return query select 'sent'::text, done.reference, done.fee;
    return;
  end if;
  perform 1 from public.ledger_accounts a where a.id in (from_wallet, holding) order by a.id for update;
  select * into check_row from public.ussd_send_check(person, payee_cxid, how_much);
  if check_row.outcome <> 'ok' then
    return query select check_row.outcome, null::text, check_row.fee;
    return;
  end if;
  if check_row.needs_why and (why_given is null or why_given not in ('goods', 'investment', 'urgent', 'job_fee', 'family', 'other')) then
    return query select 'missing_reason'::text, null::text, check_row.fee;
    return;
  end if;
  made := public.ledger_post_lines('send', key, null, person,
                                   array[from_wallet, holding], array[-(how_much + check_row.fee), how_much + check_row.fee]);
  ref := public.send_new_reference();
  insert into public.sends (reference, payer, payee, amount, fee, why, why_other, pay_key, from_wallet, to_wallet,
                            hold_entry, release_at)
  values (ref, person, payee, how_much, check_row.fee,
          case when check_row.needs_why then why_given end,
          case when check_row.needs_why and why_given = 'other' then 'Told on USSD' end,
          key, from_wallet, public.wallet_of(payee), made, now());
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (person, person, 'money.send_approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', check_row.fee, 'to', payee,
                             'method', 'ussd_pin'));
  perform public.send_finish((select x.id from public.sends x where x.reference = ref), 'release');
  return query select 'sent'::text, ref, check_row.fee;
end;
$$;

-- USSD 1.05: the app's own freeze. Returns when it was frozen.
create function public.ussd_freeze(person uuid)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.account_freeze(person, 'ussd');
  return (select f.frozen_at from public.account_freezes f where f.user_id = person and f.unfrozen_at is null);
end;
$$;

-- ---------------------------------------------------------------------------
-- WEB 1 · Freeze on the web, in the app (decision 4)
-- ---------------------------------------------------------------------------

grant usage on schema web to service_role;
grant execute on function
  web.signin_start(bytea, bytea, text, text, text),
  web.signin_password(bytea, boolean),
  web.signin_send_code(bytea, bytea),
  web.signin_verify_code(bytea, bytea, bytea, text),
  web.session_get(bytea),
  web.session_end(bytea),
  web.freeze(bytea)
to service_role;

-- ---------------------------------------------------------------------------
-- WEB 2 · Pay me safely without the app (decision 3)
-- ---------------------------------------------------------------------------

-- A buyer who paid by card: who they are, how to reach them, and their
-- order's own link (cyberx.ng/o/8QK3).
create table public.safe_guests (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null unique references public.safe_sales (id) on delete cascade,
  order_code text not null unique check (order_code ~ '^[0-9A-Z]{4}$'),
  name text not null check (char_length(btrim(name)) between 2 and 60),
  phone text not null check (phone ~ '^\+[1-9][0-9]{7,14}$'),
  card_last4 text not null check (card_last4 ~ '^[0-9]{4}$'),
  -- WEB 2.04: the texted code that opens the order.
  code_hash bytea check (code_hash is null or octet_length(code_hash) = 32),
  code_sent_at timestamptz,
  code_tries integer not null default 0,
  created_at timestamptz not null default now()
);
alter table public.safe_guests enable row level security;
revoke all on public.safe_guests from public, anon, authenticated;

create table public.safe_guest_sessions (
  token_hash bytea primary key check (octet_length(token_hash) = 32),
  guest_id uuid not null references public.safe_guests (id) on delete cascade,
  expires_at timestamptz not null
);
alter table public.safe_guest_sessions enable row level security;
revoke all on public.safe_guest_sessions from public, anon, authenticated;

-- WEB 2.01: the seller's link as anyone sees it, signed in or not.
create function public.safe_public(code text)
returns table (
  reference text, item text, price bigint, send_days integer, status text, seller_name text,
  seller_alias text, verified boolean, joined_at timestamptz, protected_sales integer, reports integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select x.reference, x.item, x.price, x.send_days, public.safe_status(x), p.display_name, p.alias, p.tier >= 1,
         p.created_at,
         (select count(*)::int from public.safe_sales y where y.seller = x.seller and y.settled in ('confirmed', 'no_reply', 'team_released')),
         (select count(*)::int from public.payee_reports r where r.subject = x.seller)
    from public.safe_sales x
    join public.profiles p on p.id = x.seller
   where x.link = upper(code)
$$;

create function public.safe_new_order_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  letters constant text := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
  made text;
begin
  loop
    made := '';
    for i in 1..4 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    exit when not exists (select 1 from public.safe_guests g where g.order_code = made);
  end loop;
  return made;
end;
$$;

-- WEB 2.02–2.03: paid by card (the card partner, simulated: the app has
-- already checked the test card). held | closed | invalid, with the sale's
-- reference, the order's link and when it must be sent by.
create function public.safe_guest_pay(code text, buyer_name text, buyer_phone text, last4 text, key text)
returns table (outcome text, reference text, order_code text, ship_by timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  x public.safe_sales%rowtype;
  card uuid := public.ledger_system_account('card_partner');
  holding uuid := public.ledger_system_account('send_holding');
  made bigint;
  ref text;
  goes timestamptz;
  order_made text;
  already public.sends%rowtype;
begin
  select * into already from public.sends s where s.pay_key = key;
  if already.id is not null then
    return query select 'held'::text, y.reference, g.order_code, y.ship_by
                   from public.safe_sales y join public.safe_guests g on g.sale_id = y.id where y.send_id = already.id;
    return;
  end if;
  if char_length(btrim(coalesce(buyer_name, ''))) not between 2 and 60 or buyer_phone !~ '^\+[1-9][0-9]{7,14}$'
     or last4 !~ '^[0-9]{4}$' or key is null or char_length(key) not between 8 and 100 then
    return query select 'invalid'::text, null::text, null::text, null::timestamptz;
    return;
  end if;
  select * into x from public.safe_sales y where y.link = upper(code) for update;
  if x.id is null or public.safe_status(x) <> 'open' or x.seller is null then
    return query select 'closed'::text, null::text, null::text, null::timestamptz;
    return;
  end if;
  perform 1 from public.ledger_accounts a where a.id in (card, holding) order by a.id for update;
  made := public.ledger_post_lines('send', key, 'Card payment', null, array[card, holding], array[-x.price, x.price]);
  ref := public.send_new_reference();
  goes := now() + make_interval(days => x.send_days);
  insert into public.sends (reference, payer, payee, amount, fee, note, pay_key, from_wallet, to_wallet, hold_entry,
                            release_at, status)
  values (ref, null, x.seller, x.price, 0, 'Card payment', key, card, public.wallet_of(x.seller), made, goes, 'protected');
  update public.safe_sales y
     set send_id = (select s.id from public.sends s where s.pay_key = key), paid_at = now(), ship_by = goes
   where y.id = x.id;
  order_made := public.safe_new_order_code();
  insert into public.safe_guests (sale_id, order_code, name, phone, card_last4)
  values (x.id, order_made, btrim(buyer_name), buyer_phone, last4);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (null, x.seller, 'safe.paid',
          jsonb_build_object('reference', x.reference, 'amount', x.price, 'from', null, 'item', x.item,
                             'ship_by', goes, 'card', true));
  return query select 'held'::text, x.reference, order_made, goes;
end;
$$;

-- WEB 2.04: a code for the order's phone. sent | too_soon | not_found, with
-- the number to show (masked) and when another can be asked for.
create function public.safe_guest_code(code text, new_code_hash bytea)
returns table (outcome text, phone text, resend_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.safe_guests%rowtype;
begin
  select * into g from public.safe_guests x where x.order_code = upper(code) for update;
  if g.id is null then
    return query select 'not_found'::text, null::text, null::timestamptz;
    return;
  end if;
  if g.code_sent_at > now() - interval '45 seconds' then
    return query select 'too_soon'::text, g.phone, g.code_sent_at + interval '45 seconds';
    return;
  end if;
  update public.safe_guests x set code_hash = new_code_hash, code_sent_at = now(), code_tries = 0 where x.id = g.id;
  return query select 'sent'::text, g.phone, now() + interval '45 seconds';
end;
$$;

-- WEB 2.04 Open my order. opened | wrong | expired | burned | not_found.
create function public.safe_guest_open(code text, try_hash bytea, session_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.safe_guests%rowtype;
begin
  select * into g from public.safe_guests x where x.order_code = upper(code) for update;
  if g.id is null then
    return 'not_found';
  end if;
  if g.code_hash is null or g.code_sent_at < now() - interval '10 minutes' then
    return 'expired';
  end if;
  if g.code_tries >= 5 then
    return 'burned';
  end if;
  if try_hash is distinct from g.code_hash then
    update public.safe_guests x set code_tries = code_tries + 1 where x.id = g.id;
    return case when g.code_tries + 1 >= 5 then 'burned' else 'wrong' end;
  end if;
  update public.safe_guests x set code_hash = null where x.id = g.id;
  delete from public.safe_guest_sessions s where s.expires_at < now();
  insert into public.safe_guest_sessions (token_hash, guest_id, expires_at)
  values (session_hash, g.id, now() + interval '2 hours');
  return 'opened';
end;
$$;

-- WEB 2.03: the browser that paid (it holds the payment's key) has the
-- order open at once. true when it does.
create function public.safe_guest_session(code text, key text, session_hash bytea)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  g uuid;
begin
  select gu.id into g from public.safe_guests gu
    join public.safe_sales x on x.id = gu.sale_id
    join public.sends s on s.id = x.send_id
   where gu.order_code = upper(code) and s.pay_key = key and gu.created_at > now() - interval '1 hour';
  if g is null then
    return false;
  end if;
  insert into public.safe_guest_sessions (token_hash, guest_id, expires_at)
  values (session_hash, g, now() + interval '2 hours')
  on conflict (token_hash) do nothing;
  return true;
end;
$$;

-- WEB 2.05–2.06c: the order, for the buyer who opened it.
create function public.safe_guest_order(session_hash bytea)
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
  select g.order_code, x.reference, x.item, x.price, g.name, g.phone, g.card_last4, p.display_name, p.alias,
         public.safe_status(x), x.settled, x.paid_at, x.ship_by, x.sent_at, x.sent_how, x.sent_proof, x.confirm_by
    from public.safe_guest_sessions s
    join public.safe_guests g on g.id = s.guest_id
    join public.safe_sales x on x.id = g.sale_id
    left join public.profiles p on p.id = x.seller
   where s.token_hash = session_hash and s.expires_at > now()
$$;

-- WEB 2.05b Cancel (until it's sent), 2.06b It arrived, 2.07 What's wrong.
-- returned | released | reported | not_allowed | not_found.
create function public.safe_guest_act(session_hash bytea, what text, problem_given text, words text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  g public.safe_guests%rowtype;
  x public.safe_sales%rowtype;
  state text;
begin
  select g2.* into g from public.safe_guest_sessions s join public.safe_guests g2 on g2.id = s.guest_id
   where s.token_hash = session_hash and s.expires_at > now();
  if g.id is null then
    return 'not_found';
  end if;
  select * into x from public.safe_sales y where y.id = g.sale_id for update;
  state := public.safe_status(x);
  if what = 'cancel' and state = 'paid' then
    return public.safe_finish(x.id, 'return', 'buyer_cancelled', null);
  end if;
  if what = 'confirm' and state = 'sent' then
    return public.safe_finish(x.id, 'release', 'confirmed', null);
  end if;
  if what = 'problem' and state in ('paid', 'sent')
     and problem_given in ('not_arrived', 'not_as_ordered', 'damaged', 'part_only', 'other')
     and (words is null or char_length(btrim(words)) between 1 and 280) then
    update public.safe_sales y set problem = problem_given, problem_words = nullif(btrim(words), ''), problem_at = now()
     where y.id = x.id;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (null, x.seller, 'safe.problem',
            jsonb_build_object('reference', x.reference, 'item', x.item, 'what', problem_given));
    return 'reported';
  end if;
  return 'not_allowed';
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.ussd_person(text),
  public.ussd_session_take(text, text),
  public.ussd_session_save(text, integer, jsonb),
  public.ussd_pin(uuid),
  public.ussd_pin_result(uuid, boolean),
  public.ussd_balance(uuid),
  public.ussd_account_number(uuid),
  public.ussd_lookup(uuid, text),
  public.ussd_send_check(uuid, text, bigint),
  public.ussd_send(uuid, text, bigint, text, text),
  public.ussd_freeze(uuid),
  public.safe_public(text),
  public.safe_new_order_code(),
  public.safe_guest_pay(text, text, text, text, text),
  public.safe_guest_code(text, bytea),
  public.safe_guest_open(text, bytea, bytea),
  public.safe_guest_session(text, text, bytea),
  public.safe_guest_order(bytea),
  public.safe_guest_act(bytea, text, text, text)
  from public, anon, authenticated, service_role;

grant execute on function
  public.ussd_person(text),
  public.ussd_session_take(text, text),
  public.ussd_session_save(text, integer, jsonb),
  public.ussd_pin(uuid),
  public.ussd_pin_result(uuid, boolean),
  public.ussd_balance(uuid),
  public.ussd_account_number(uuid),
  public.ussd_lookup(uuid, text),
  public.ussd_send_check(uuid, text, bigint),
  public.ussd_send(uuid, text, bigint, text, text),
  public.ussd_freeze(uuid),
  public.safe_public(text),
  public.safe_guest_pay(text, text, text, text, text),
  public.safe_guest_code(text, bytea),
  public.safe_guest_open(text, bytea, bytea),
  public.safe_guest_session(text, text, bytea),
  public.safe_guest_order(bytea),
  public.safe_guest_act(bytea, text, text, text)
  to service_role;
