-- ===========================================================================
-- M7 Receive and requests, part 1: requests, payment codes, Settlements
-- (RCV 1, 2, 4, 5, 6)
--
-- Ayora's decisions (22 Nov):
--   1. Incoming payments as drawn (RCV 5.02): a payment is "Arriving" in the
--      payee's Settlements for the payer's 30 seconds; the payee can Decline
--      it then, and it goes back to the payer, fee included. After that it's
--      the payee's; sending it back is a new payment (5.04).
--   2. Requests to anyone verified now; M8 narrows them to mutuals.
--   3. Code fees as drawn (2.03b): retire-when-paid codes are free; codes
--      that keep accepting payments cost nothing up to 1 hour, ₦100 up to
--      12 hours, ₦200 up to 24 hours, taken when the code is made.
--   4. An unpaid request expires after 30 days.
--
--   Paying     a request, a code or a return is an ordinary payment (M6's
--              send_hold), which says what it pays for: the database checks
--              it against what's outstanding, holds it 30 seconds, and only
--              counts it as paid when it goes.
--   Entries    code_fee      owner's wallet -fee, fees +fee
--              (declining finishes a payment with M6's send_undo entry)
-- ===========================================================================

alter table public.ledger_entries drop constraint ledger_entries_kind_check;
alter table public.ledger_entries add constraint ledger_entries_kind_check
  check (kind in ('test_money', 'transfer', 'send', 'send_release', 'send_undo', 'code_fee'));

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers, and a unit
-- test checks they agree)
-- ---------------------------------------------------------------------------

create table public.receive_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- An open request, and a code that retires when paid, last this long.
  request_days integer not null check (request_days between 1 and 365),
  -- Requests one person can send in a day (a brake on spam).
  requests_per_day integer not null check (requests_per_day > 0)
);
insert into public.receive_rules values ('NG', 30, 20);

-- A code that keeps accepting payments: up to this many hours costs this.
create table public.code_fee_bands (
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  up_to_hours integer not null check (up_to_hours between 1 and 168),
  fee bigint not null check (fee >= 0),
  primary key (country_code, up_to_hours)
);
insert into public.code_fee_bands values ('NG', 1, 0), ('NG', 12, 10000), ('NG', 24, 20000);

alter table public.receive_rules enable row level security;
alter table public.code_fee_bands enable row level security;
revoke all on public.receive_rules, public.code_fee_bands from public, anon, authenticated;

create function public.receive_rules_for(person uuid)
returns public.receive_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.receive_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

-- ---------------------------------------------------------------------------
-- Requests (RCV 1, 6) and codes (RCV 2)
-- ---------------------------------------------------------------------------

create table public.money_requests (
  id uuid primary key default gen_random_uuid(),
  -- "CX-7K2B-1509" (RCV 1.06): shared with codes, never with payments (DX-).
  reference text not null unique check (reference ~ '^CX-[0-9A-Z]{4}-[0-9]{4}$'),
  -- Records, like payments: they outlive a person's other details.
  requester uuid references public.profiles (id) on delete set null,
  payer uuid references public.profiles (id) on delete set null,
  amount bigint not null check (amount > 0),
  -- What's gone to the requester for it (payments still in their 30
  -- seconds aren't counted until they go).
  paid bigint not null default 0 check (paid >= 0),
  purpose text not null check (purpose in ('rent', 'goods', 'services', 'loan', 'shared_bill', 'other')),
  purpose_text text check (purpose_text is null or char_length(purpose_text) between 1 and 60),
  status text not null default 'open' check (status in ('open', 'paid', 'cancelled', 'declined')),
  make_key text not null unique check (char_length(make_key) between 8 and 100),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  closed_at timestamptz,
  check ((status = 'open') = (closed_at is null)),
  check (purpose <> 'other' or purpose_text is not null),
  check (paid <= amount)
);
create index money_requests_payer on public.money_requests (payer, created_at desc);
create index money_requests_requester on public.money_requests (requester, created_at desc);

create table public.pay_codes (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique check (reference ~ '^CX-[0-9A-Z]{4}-[0-9]{4}$'),
  owner uuid references public.profiles (id) on delete set null,
  -- Null: the payer chooses (2.01, "They choose").
  amount bigint check (amount is null or amount > 0),
  purpose text not null check (purpose in ('rent', 'goods', 'services', 'loan', 'shared_bill', 'other')),
  purpose_text text check (purpose_text is null or char_length(purpose_text) between 1 and 60),
  -- once: retires after one payment (2.03); live: keeps accepting (2.03b).
  mode text not null check (mode in ('once', 'live')),
  lasts_hours integer check (lasts_hours is null or lasts_hours between 1 and 168),
  fee bigint not null default 0 check (fee >= 0),
  fee_entry bigint references public.ledger_entries (id),
  make_key text not null unique check (char_length(make_key) between 8 and 100),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  retired_at timestamptz,
  retired_why text check (retired_why is null or retired_why in ('paid', 'owner')),
  check ((mode = 'live') = (lasts_hours is not null)),
  check ((retired_at is null) = (retired_why is null)),
  check (purpose <> 'other' or purpose_text is not null)
);
create index pay_codes_owner on public.pay_codes (owner, created_at desc);

alter table public.money_requests enable row level security;
alter table public.pay_codes enable row level security;
revoke all on public.money_requests, public.pay_codes from public, anon, authenticated;
comment on table public.money_requests is 'Payment requests (RCV 1, 6). Server only.';
comment on table public.pay_codes is 'Payment codes (RCV 2). Server only.';

-- Payments say what they pay for; the payee can decline one while it's
-- arriving (5.03): its reason goes in refused_reason.
alter table public.sends drop constraint sends_status_check;
alter table public.sends add constraint sends_status_check
  check (status in ('held', 'sent', 'undone', 'refused', 'declined'));
alter table public.sends
  add column request_id uuid references public.money_requests (id),
  add column code_id uuid references public.pay_codes (id),
  add column return_of uuid references public.sends (id),
  add constraint sends_pays_one_thing check (num_nonnulls(request_id, code_id, return_of) <= 1);
create index sends_request on public.sends (request_id) where request_id is not null;
create index sends_code on public.sends (code_id, done_at desc) where code_id is not null;
create index sends_return_of on public.sends (return_of) where return_of is not null;

create function public.receive_new_reference()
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
    made := 'CX-';
    for i in 1..4 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    made := made || '-' || lpad(floor(random() * 10000)::int::text, 4, '0');
    exit when not exists (select 1 from public.money_requests r where r.reference = made)
          and not exists (select 1 from public.pay_codes c where c.reference = made);
  end loop;
  return made;
end;
$$;

-- What a request still needs: its amount less what's gone and what's in
-- its 30 seconds. Internal.
create function public.request_outstanding(request uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select (r.amount - r.paid
          - coalesce((select sum(s.amount) from public.sends s
                       where s.request_id = r.id and s.status = 'held'), 0))::bigint
    from public.money_requests r where r.id = request
$$;

-- open | paid | cancelled | declined | expired, as the screens say it.
create function public.request_status(r public.money_requests)
returns text
language sql
stable
set search_path = ''
as $$
  select case when r.status = 'open' and r.expires_at <= now() then 'expired' else r.status end
$$;

-- ---------------------------------------------------------------------------
-- Asking for money (RCV 1)
-- ---------------------------------------------------------------------------

-- made | duplicate | not_verified (you) | not_found | self |
-- payer_unverified | too_many, with the reference.
create function public.request_make(
  session_token_hash bytea, payer_cxid text, how_much bigint, purpose_given text,
  purpose_words text, key text
)
returns table (outcome text, reference text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  payer_id uuid;
  rules public.receive_rules;
  done public.money_requests%rowtype;
  words text := nullif(btrim(coalesce(purpose_words, '')), '');
  ref text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if how_much is null or how_much <= 0 or how_much > 100000000000
     or key is null or char_length(key) not between 8 and 100
     or purpose_given is null
     or purpose_given not in ('rent', 'goods', 'services', 'loan', 'shared_bill', 'other')
     or (words is not null and char_length(words) > 60)
     or (purpose_given = 'other' and words is null) then
    raise exception 'A request needs an amount, what it''s for and a key.' using errcode = '22023';
  end if;
  select * into done from public.money_requests x where x.make_key = key;
  if done.id is not null then
    if done.requester is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference;
    return;
  end if;
  if coalesce((select l.tier from public.limits_for(s.user_id) l), 0) < 1 then
    return query select 'not_verified'::text, null::text;
    return;
  end if;
  payer_id := public.alias_resolve(payer_cxid);
  if payer_id is null then
    return query select 'not_found'::text, null::text;
    return;
  end if;
  if payer_id = s.user_id then
    return query select 'self'::text, null::text;
    return;
  end if;
  if coalesce((select l.tier from public.limits_for(payer_id) l), 0) < 1 then
    return query select 'payer_unverified'::text, null::text;
    return;
  end if;
  rules := public.receive_rules_for(s.user_id);
  if (select count(*) from public.money_requests x
       where x.requester = s.user_id and x.created_at > now() - interval '1 day') >= rules.requests_per_day then
    return query select 'too_many'::text, null::text;
    return;
  end if;
  ref := public.receive_new_reference();
  insert into public.money_requests (reference, requester, payer, amount, purpose, purpose_text, make_key, expires_at)
  values (ref, s.user_id, payer_id, how_much, purpose_given, words, key,
          now() + make_interval(days => rules.request_days));
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, payer_id, 'request.made',
          jsonb_build_object('reference', ref, 'amount', how_much, 'from', s.user_id,
                             'purpose', purpose_given, 'words', words), s.device_id);
  return query select 'made'::text, ref;
end;
$$;

-- One request, for the person who asked or the person asked (RCV 1.07,
-- 6.01, 6.04). Nothing for anyone else.
create function public.request_state(session_token_hash bytea, ref text)
returns table (
  reference text, mine boolean, status text, amount bigint, paid bigint, outstanding bigint,
  purpose text, purpose_text text, other_cxid text, other_name text, other_alias text,
  other_verified boolean, other_reports integer, created_at timestamptz, expires_at timestamptz,
  closed_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select r.reference, r.requester = s.user_id, public.request_status(r), r.amount, r.paid,
           greatest(public.request_outstanding(r.id), 0),
           r.purpose, r.purpose_text, f.cyberx_id, f.display_name, f.alias, f.verified, f.reports,
           r.created_at, r.expires_at, r.closed_at
      from public.money_requests r
      left join lateral public.payee_facts(
        s.user_id, case when r.requester = s.user_id then r.payer else r.requester end) f on true
     where r.reference = upper(btrim(ref))
       and s.user_id in (r.requester, r.payer);
end;
$$;

-- The payments that went to a request (1.07's "Payments received").
create function public.request_payments(session_token_hash bytea, ref text)
returns table (reference text, amount bigint, payer_name text, payer_alias text, done_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select x.reference, x.amount, p.display_name, p.alias, x.done_at
      from public.money_requests r
      join public.sends x on x.request_id = r.id and x.status = 'sent'
      left join public.profiles p on p.id = x.payer
     where r.reference = upper(btrim(ref)) and s.user_id in (r.requester, r.payer)
     order by x.done_at desc;
end;
$$;

-- RCV 1.01's "Recent requests": the ones this person sent.
create function public.requests_mine(session_token_hash bytea, how_many integer)
returns table (
  reference text, status text, amount bigint, paid bigint, purpose text, purpose_text text,
  other_name text, other_alias text, created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  if how_many is null or how_many not between 1 and 50 then
    raise exception 'Ask for 1 to 50.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select r.reference, public.request_status(r), r.amount, r.paid, r.purpose, r.purpose_text,
           p.display_name, p.alias, r.created_at
      from public.money_requests r
      left join public.profiles p on p.id = r.payer
     where r.requester = s.user_id
     order by r.created_at desc
     limit how_many;
end;
$$;

-- Finishes a payment still in its 30 seconds because what it paid for
-- closed. Internal.
create function public.request_close_held(request uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  due uuid;
begin
  for due in select x.id from public.sends x where x.request_id = request and x.status = 'held' loop
    perform public.send_finish(due, 'request_closed');
  end loop;
end;
$$;

-- "Cancel request" (1.07): cancelled | closed | not_found. What's been paid
-- stays paid; payments in their 30 seconds go back to the payer.
create function public.request_cancel(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  r public.money_requests%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into r from public.money_requests x
   where x.reference = upper(btrim(ref)) and x.requester = s.user_id for update;
  if r.id is null then
    return 'not_found';
  end if;
  if public.request_status(r) <> 'open' then
    return 'closed';
  end if;
  update public.money_requests set status = 'cancelled', closed_at = now() where id = r.id;
  perform public.request_close_held(r.id);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, r.payer, 'request.cancelled',
          jsonb_build_object('reference', r.reference, 'amount', r.amount, 'from', s.user_id), s.device_id);
  return 'cancelled';
end;
$$;

-- "Decline" a request (6.01): declined | closed | not_found.
create function public.request_decline(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  r public.money_requests%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into r from public.money_requests x
   where x.reference = upper(btrim(ref)) and x.payer = s.user_id for update;
  if r.id is null then
    return 'not_found';
  end if;
  if public.request_status(r) <> 'open' then
    return 'closed';
  end if;
  update public.money_requests set status = 'declined', closed_at = now() where id = r.id;
  perform public.request_close_held(r.id);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, r.requester, 'request.declined',
          jsonb_build_object('reference', r.reference, 'amount', r.amount, 'by', s.user_id), s.device_id);
  return 'declined';
end;
$$;

-- ---------------------------------------------------------------------------
-- Payment codes (RCV 2)
-- ---------------------------------------------------------------------------

-- made | duplicate | not_verified | bad_length | insufficient |
-- <money_may_move reason>, with the reference, when it ends, the fee and
-- the balance after.
create function public.code_make(
  session_token_hash bytea, how_much bigint, purpose_given text, purpose_words text,
  lasts integer, key text
)
returns table (outcome text, reference text, expires_at timestamptz, fee bigint, balance bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  done public.pay_codes%rowtype;
  words text := nullif(btrim(coalesce(purpose_words, '')), '');
  rules public.receive_rules;
  charge bigint := 0;
  wallet uuid;
  fees uuid := public.ledger_system_account('fees');
  have bigint;
  out_ok record;
  made bigint;
  ref text;
  ends timestamptz;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if (how_much is not null and (how_much <= 0 or how_much > 100000000000))
     or key is null or char_length(key) not between 8 and 100
     or purpose_given is null
     or purpose_given not in ('rent', 'goods', 'services', 'loan', 'shared_bill', 'other')
     or (words is not null and char_length(words) > 60)
     or (purpose_given = 'other' and words is null) then
    raise exception 'A code needs what it''s for and a key.' using errcode = '22023';
  end if;
  select * into done from public.pay_codes x where x.make_key = key;
  if done.id is not null then
    if done.owner is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference, done.expires_at, done.fee,
                        (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id));
    return;
  end if;
  if coalesce((select l.tier from public.limits_for(s.user_id) l), 0) < 1 then
    return query select 'not_verified'::text, null::text, null::timestamptz, null::bigint, null::bigint;
    return;
  end if;
  rules := public.receive_rules_for(s.user_id);
  if lasts is null then
    ends := now() + make_interval(days => rules.request_days);
  else
    select b.fee into charge from public.code_fee_bands b
      join public.profiles p on p.country_code = b.country_code
     where p.id = s.user_id and b.up_to_hours = lasts;
    if charge is null then
      return query select 'bad_length'::text, null::text, null::timestamptz, null::bigint, null::bigint;
      return;
    end if;
    ends := now() + make_interval(hours => lasts);
  end if;
  wallet := public.wallet_of(s.user_id);
  if charge > 0 then
    perform 1 from public.ledger_accounts a where a.id in (wallet, fees) order by a.id for update;
    select a.balance into have from public.ledger_accounts a where a.id = wallet;
    have := coalesce(public.duress_spendable(s.user_id), have);
    select * into out_ok from public.ledger_may_move(s.user_id, 'out', charge, wallet);
    if not out_ok.allowed then
      return query select out_ok.reason, null::text, null::timestamptz, charge,
                          (select a.balance from public.ledger_accounts a where a.id = wallet);
      return;
    end if;
    if have < charge then
      return query select 'insufficient'::text, null::text, null::timestamptz, charge, have;
      return;
    end if;
    made := public.ledger_post_lines('code_fee', key, 'Payment code', s.user_id,
                                     array[wallet, fees], array[-charge, charge]);
  end if;
  ref := public.receive_new_reference();
  insert into public.pay_codes (reference, owner, amount, purpose, purpose_text, mode, lasts_hours,
                                fee, fee_entry, make_key, expires_at)
  values (ref, s.user_id, how_much, purpose_given, words,
          case when lasts is null then 'once' else 'live' end, lasts, charge, made, key, ends);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'code.made',
          jsonb_build_object('reference', ref, 'amount', how_much, 'lasts', lasts, 'fee', charge), s.device_id);
  return query select 'made'::text, ref, ends, charge,
                      (select a.balance from public.ledger_accounts a where a.id = wallet);
end;
$$;

-- live | paid | retired | expired, as the screens say it.
create function public.code_status(c public.pay_codes)
returns text
language sql
stable
set search_path = ''
as $$
  select case when c.retired_why = 'paid' then 'paid'
              when c.retired_at is not null then 'retired'
              when c.expires_at <= now() then 'expired'
              else 'live' end
$$;

-- The owner's view of a code (2.04, 2.06).
create function public.code_mine(session_token_hash bytea, ref text)
returns table (
  reference text, status text, amount bigint, purpose text, purpose_text text, mode text,
  lasts_hours integer, fee bigint, created_at timestamptz, expires_at timestamptz,
  retired_at timestamptz, owner_cxid text, owner_alias text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.reference, public.code_status(c), c.amount, c.purpose, c.purpose_text, c.mode,
           c.lasts_hours, c.fee, c.created_at, c.expires_at, c.retired_at, p.cyberx_id, p.alias
      from public.pay_codes c join public.profiles p on p.id = c.owner
     where c.reference = upper(btrim(ref)) and c.owner = s.user_id;
end;
$$;

-- The payments a code collected (2.06), newest first.
create function public.code_payments(session_token_hash bytea, ref text, how_many integer)
returns table (reference text, amount bigint, payer_name text, payer_alias text, done_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  if how_many is null or how_many not between 1 and 500 then
    raise exception 'Ask for 1 to 500.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select x.reference, x.amount, p.display_name, p.alias, x.done_at
      from public.pay_codes c
      join public.sends x on x.code_id = c.id and x.status = 'sent'
      left join public.profiles p on p.id = x.payer
     where c.reference = upper(btrim(ref)) and c.owner = s.user_id
     order by x.done_at desc
     limit how_many;
end;
$$;

-- The owner's codes still taking payments (RCV 1.01).
create function public.codes_live(session_token_hash bytea)
returns table (
  reference text, amount bigint, purpose text, purpose_text text, mode text, expires_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.reference, c.amount, c.purpose, c.purpose_text, c.mode, c.expires_at
      from public.pay_codes c
     where c.owner = s.user_id and public.code_status(c) = 'live'
     order by c.created_at desc
     limit 20;
end;
$$;

-- "Retire now" (2.06): retired | closed | not_found. The fee isn't returned.
create function public.code_retire(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  c public.pay_codes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into c from public.pay_codes x
   where x.reference = upper(btrim(ref)) and x.owner = s.user_id for update;
  if c.id is null then
    return 'not_found';
  end if;
  if public.code_status(c) <> 'live' then
    return 'closed';
  end if;
  update public.pay_codes set retired_at = now(), retired_why = 'owner' where id = c.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'code.retired', jsonb_build_object('reference', c.reference), s.device_id);
  return 'retired';
end;
$$;

-- What a payer sees of a code before paying it (Send to, Scan):
-- found | not_found | self | closed, with the owner's card and the code.
create function public.code_lookup(session_token_hash bytea, ref text)
returns table (
  outcome text, reference text, amount bigint, purpose text, purpose_text text,
  cyberx_id text, alias text, display_name text, legal_name text, verified boolean,
  joined_at timestamptz, paid_by integer, reports integer, recent_reports integer, new_to_you boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  c public.pay_codes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into c from public.pay_codes x where x.reference = upper(btrim(coalesce(ref, '')));
  if c.id is null or c.owner is null then
    return query select 'not_found'::text, null::text, null::bigint, null::text, null::text,
                        null::text, null::text, null::text, null::text, null::boolean,
                        null::timestamptz, null::int, null::int, null::int, null::boolean;
    return;
  end if;
  if c.owner = s.user_id then
    return query select 'self'::text, c.reference, c.amount, c.purpose, c.purpose_text,
                        null::text, null::text, null::text, null::text, null::boolean,
                        null::timestamptz, null::int, null::int, null::int, null::boolean;
    return;
  end if;
  return query
    select case when public.code_status(c) = 'live'
                     and not (c.mode = 'once' and exists (
                       select 1 from public.sends x where x.code_id = c.id and x.status in ('held', 'sent')))
                then 'found' else 'closed' end,
           c.reference, c.amount, c.purpose, c.purpose_text, f.*
      from public.payee_facts(s.user_id, c.owner) f;
end;
$$;

-- ---------------------------------------------------------------------------
-- Paying a request, a code or a return: M6's send_hold, told what it pays
-- for (for_ref: CX- for a request or a code, DX- for a payment returned)
-- ---------------------------------------------------------------------------

drop function public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid);

-- held | duplicate | not_approved | missing_reason | not_found | self |
-- for_not_found | request_closed | code_closed | wrong_amount |
-- over_outstanding | insufficient | <money_may_move reason> |
-- payee_<reason>, with the reference, when it goes, and the balance after.
create function public.send_hold(
  session_token_hash bytea, payee_cxid text, how_much bigint, memo_text text,
  why_given text, why_other_given text, key text, approval uuid, second_approval uuid,
  for_ref text
)
returns table (outcome text, reference text, release_at timestamptz, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  payee_id uuid;
  rules public.send_rules;
  done public.sends%rowtype;
  from_wallet uuid;
  holding uuid := public.ledger_system_account('send_holding');
  may record;
  first_method text;
  second_method text;
  needs_why boolean;
  memo_clean text := nullif(btrim(coalesce(memo_text, '')), '');
  why_clean text := nullif(btrim(coalesce(why_other_given, '')), '');
  made bigint;
  ref text;
  goes timestamptz;
  pays text := nullif(upper(btrim(coalesce(for_ref, ''))), '');
  req public.money_requests%rowtype;
  code public.pay_codes%rowtype;
  orig public.sends%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select x.id into session_row from public.sessions x
   where x.token_hash = session_token_hash and x.ended_at is null;
  if how_much is null or how_much <= 0 or how_much > 100000000000
     or key is null or char_length(key) not between 8 and 100
     or (memo_clean is not null and char_length(memo_clean) > 140) then
    raise exception 'A payment needs an amount, a key and a short note.' using errcode = '22023';
  end if;
  -- The same key again is the same payment (a double tap, a retry).
  select * into done from public.sends x where x.pay_key = key;
  if done.id is not null then
    if done.payer is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference, done.release_at,
                        (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id));
    return;
  end if;
  payee_id := public.alias_resolve(payee_cxid);
  if payee_id is null then
    return query select 'not_found'::text, null::text, null::timestamptz, null::bigint;
    return;
  end if;
  if payee_id = s.user_id then
    return query select 'self'::text, null::text, null::timestamptz, null::bigint;
    return;
  end if;
  payee_cxid := (select p.cyberx_id from public.profiles p where p.id = payee_id);
  rules := public.send_rules_for(s.user_id);
  needs_why := not public.paid_before(s.user_id, payee_id) or how_much >= rules.scam_check_from;
  -- What it pays for, locked until the payment is held, so two payments
  -- can't both take the last of it.
  if pays is not null then
    if pays ~ '^DX-' then
      select * into orig from public.sends x
       where x.reference = pays and x.payee = s.user_id and x.payer = payee_id and x.status = 'sent'
         for update;
      if orig.id is null then
        return query select 'for_not_found'::text, null::text, null::timestamptz, null::bigint;
        return;
      end if;
      if how_much > orig.amount - coalesce((select sum(x.amount) from public.sends x
                                             where x.return_of = orig.id and x.status in ('held', 'sent')), 0) then
        return query select 'over_outstanding'::text, null::text, null::timestamptz, null::bigint;
        return;
      end if;
      -- Giving back what they sent isn't paying a stranger: no scam check.
      needs_why := false;
    else
      select * into req from public.money_requests x
       where x.reference = pays and x.payer = s.user_id and x.requester = payee_id for update;
      if req.id is not null then
        if public.request_status(req) <> 'open' then
          return query select 'request_closed'::text, null::text, null::timestamptz, null::bigint;
          return;
        end if;
        if how_much > public.request_outstanding(req.id) then
          return query select 'over_outstanding'::text, null::text, null::timestamptz, null::bigint;
          return;
        end if;
      else
        select * into code from public.pay_codes x where x.reference = pays and x.owner = payee_id for update;
        if code.id is null then
          return query select 'for_not_found'::text, null::text, null::timestamptz, null::bigint;
          return;
        end if;
        if public.code_status(code) <> 'live'
           or (code.mode = 'once' and exists (select 1 from public.sends x
                                               where x.code_id = code.id and x.status in ('held', 'sent'))) then
          return query select 'code_closed'::text, null::text, null::timestamptz, null::bigint;
          return;
        end if;
        if code.amount is not null and how_much <> code.amount then
          return query select 'wrong_amount'::text, null::text, null::timestamptz, null::bigint;
          return;
        end if;
      end if;
    end if;
  end if;
  if needs_why and (why_given is null or why_given not in ('goods', 'investment', 'urgent', 'job_fee', 'family', 'other')
                    or (why_given = 'other' and (why_clean is null or char_length(why_clean) > 80))) then
    return query select 'missing_reason'::text, null::text, null::timestamptz, null::bigint;
    return;
  end if;
  -- Face ID or the Payment PIN; large payments a second, different check.
  first_method := public.send_take_approval(session_row, approval, 'send', payee_cxid, how_much);
  if first_method is null or first_method not in ('passkey', 'pin') then
    return query select 'not_approved'::text, null::text, null::timestamptz, null::bigint;
    return;
  end if;
  if how_much >= rules.second_check_from then
    second_method := public.send_take_approval(session_row, second_approval, 'send_second', payee_cxid, how_much);
    if second_method is null or second_method = first_method or second_method not in ('code', 'passkey') then
      return query select 'not_approved'::text, null::text, null::timestamptz, null::bigint;
      return;
    end if;
  end if;
  -- The payer's wallet and the holding account, always in the same order.
  from_wallet := public.wallet_of(s.user_id);
  perform 1 from public.ledger_accounts a where a.id in (from_wallet, holding) order by a.id for update;
  select * into may from public.send_may(s.user_id, payee_id, how_much);
  if may.outcome <> 'ok' then
    if may.outcome = 'insufficient' and public.duress_spendable(s.user_id) is not null then
      -- Held back under the duress PIN: the team is told (M4's decision).
      insert into public.audit_log (actor_id, subject_id, action, details, device_id)
      values (s.user_id, s.user_id, 'duress.payment_held',
              jsonb_build_object('amount', how_much, 'to', payee_id), s.device_id);
      insert into public.duress_alerts (user_id, device_id) values (s.user_id, s.device_id);
    end if;
    return query select may.outcome, null::text, null::timestamptz,
                        (select a.balance from public.ledger_accounts a where a.id = from_wallet);
    return;
  end if;
  made := public.ledger_post_lines('send', key, memo_clean, s.user_id,
                                   array[from_wallet, holding], array[-(how_much + may.fee), how_much + may.fee]);
  ref := public.send_new_reference();
  goes := now() + make_interval(secs => rules.undo_seconds);
  insert into public.sends (reference, payer, payee, amount, fee, note, why, why_other, pay_key,
                            from_wallet, to_wallet, hold_entry, device_id, release_at,
                            request_id, code_id, return_of)
  values (ref, s.user_id, payee_id, how_much, may.fee, memo_clean,
          case when needs_why then why_given end,
          case when needs_why and why_given = 'other' then why_clean end,
          key, from_wallet, public.wallet_of(payee_id), made, s.device_id, goes,
          req.id, code.id, orig.id);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'money.send_approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', may.fee, 'to', payee_id,
                             'method', first_method, 'second', second_method, 'for', pays), s.device_id);
  return query select 'held'::text, ref, goes,
                      (select a.balance from public.ledger_accounts a where a.id = from_wallet);
end;
$$;

-- Finishes one held payment: to the payee (release), or back to the payer
-- on Undo, when the payee declines it (5.03), when the request it paid for
-- closed, or when the payee can't receive it after all. Internal.
create or replace function public.send_finish(send_id uuid, how text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  p public.sends%rowtype;
  holding uuid := public.ledger_system_account('send_holding');
  fees uuid := public.ledger_system_account('fees');
  from_wallet uuid;
  to_wallet uuid;
  in_ok record;
  refusal text;
  req public.money_requests%rowtype;
  made bigint;
  ending text;
begin
  if how not in ('release', 'undo', 'decline', 'request_closed') then
    raise exception 'Unknown way to finish a payment.' using errcode = '22023';
  end if;
  select * into p from public.sends x where x.id = send_id and x.status = 'held' for update skip locked;
  if p.id is null then
    return 'not_held';
  end if;
  if p.request_id is not null then
    select * into req from public.money_requests r where r.id = p.request_id for update;
  end if;
  from_wallet := p.from_wallet;
  to_wallet := p.to_wallet;
  perform 1 from public.ledger_accounts a where a.id in (from_wallet, to_wallet, holding, fees)
   order by a.id for update;
  if how = 'release' then
    if p.payee is null then
      -- The payee's details were deleted meanwhile: it comes back.
      refusal := 'unavailable';
    elsif req.id is not null and req.status <> 'open' then
      -- The request was cancelled or declined while it waited.
      refusal := 'request_closed';
    else
      select * into in_ok from public.ledger_may_move(p.payee, 'in', p.amount, to_wallet);
    end if;
    if refusal is null and in_ok.allowed then
      made := public.ledger_post_lines('send_release', p.pay_key || ':sent', p.note, p.payer,
                                       array[holding, to_wallet, fees], array[-(p.amount + p.fee), p.amount, p.fee]);
      update public.sends set status = 'sent', done_entry = made, done_at = now() where id = p.id;
      if req.id is not null then
        update public.money_requests
           set paid = paid + p.amount,
               status = case when paid + p.amount >= amount then 'paid' else status end,
               closed_at = case when paid + p.amount >= amount then now() else closed_at end
         where id = req.id;
      end if;
      if p.code_id is not null then
        update public.pay_codes set retired_at = now(), retired_why = 'paid'
         where id = p.code_id and mode = 'once' and retired_at is null;
      end if;
      insert into public.audit_log (actor_id, subject_id, action, details)
      values (p.payer, p.payer, 'money.sent',
              jsonb_build_object('entry', made, 'amount', p.amount + p.fee, 'to', p.payee, 'reference', p.reference)),
             (p.payer, p.payee, 'money.received',
              jsonb_build_object('entry', made, 'amount', p.amount, 'from', p.payer, 'reference', p.reference));
      return 'sent';
    end if;
    if refusal is null then
      refusal := in_ok.reason;
    end if;
  elsif how = 'request_closed' then
    refusal := 'request_closed';
  end if;
  ending := case how when 'undo' then 'undone' when 'decline' then 'declined' else 'refused' end;
  made := public.ledger_post_lines('send_undo', p.pay_key || ':back', null, p.payer,
                                   array[holding, from_wallet], array[-(p.amount + p.fee), p.amount + p.fee]);
  update public.sends
     set status = ending, refused_reason = refusal, done_entry = made, done_at = now()
   where id = p.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (p.payer, p.payer,
          case ending when 'undone' then 'money.send_undone'
                      when 'declined' then 'money.send_declined'
                      else 'money.send_refused' end,
          jsonb_build_object('entry', made, 'amount', p.amount, 'to', p.payee, 'reference', p.reference,
                             'reason', refusal));
  return ending;
end;
$$;

-- ---------------------------------------------------------------------------
-- Settlements (RCV 5)
-- ---------------------------------------------------------------------------

-- What waits for this person: payments arriving (arriving), requests to
-- pay (request) and the last payment recalled in the past day (recalled).
create function public.settlements(session_token_hash bytea)
returns table (
  kind text, reference text, other_name text, other_alias text, amount bigint,
  purpose text, purpose_text text, note text, at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select 'arriving'::text, x.reference, p.display_name, p.alias, x.amount,
           r.purpose, r.purpose_text, x.note, x.release_at
      from public.sends x
      left join public.profiles p on p.id = x.payer
      left join public.money_requests r on r.id = x.request_id
     where x.payee = s.user_id and x.status = 'held' and x.release_at > now()
    union all
    select 'request'::text, r.reference, p.display_name, p.alias,
           greatest(public.request_outstanding(r.id), 0), r.purpose, r.purpose_text, null::text, r.created_at
      from public.money_requests r
      left join public.profiles p on p.id = r.requester
     where r.payer = s.user_id and public.request_status(r) = 'open'
    union all
    (select 'recalled'::text, x.reference, p.display_name, p.alias, x.amount,
            null::text, null::text, x.note, x.done_at
       from public.sends x
       left join public.profiles p on p.id = x.payer
      where x.payee = s.user_id and x.status = 'undone' and x.done_at > now() - interval '1 day'
      order by x.done_at desc limit 1);
end;
$$;

-- How many requests wait for this person (the tab's red dot).
create function public.settlements_waiting(session_token_hash bytea)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select count(*)::int from public.money_requests r
           where r.payer = s.user_id and public.request_status(r) = 'open');
end;
$$;

-- A payment to this person (5.02, 5.02b, 5.04, 6.04's return): what it is
-- and how much of it can still be given back.
create function public.incoming_state(session_token_hash bytea, ref text)
returns table (
  reference text, status text, reason text, amount bigint, note text, purpose text, purpose_text text,
  payer_cxid text, payer_name text, payer_alias text, payer_verified boolean,
  created_at timestamptz, release_at timestamptz, done_at timestamptz, returnable bigint
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select x.reference, x.status, x.refused_reason, x.amount, x.note, r.purpose, r.purpose_text,
           f.cyberx_id, f.display_name, f.alias, f.verified, x.created_at, x.release_at, x.done_at,
           case when x.status = 'sent' and x.payer is not null then
             greatest(x.amount - coalesce((select sum(y.amount) from public.sends y
                                            where y.return_of = x.id and y.status in ('held', 'sent')), 0), 0)::bigint
           else 0::bigint end
      from public.sends x
      left join public.money_requests r on r.id = x.request_id
      left join lateral public.payee_facts(s.user_id, x.payer) f on true
     where x.reference = upper(btrim(ref)) and x.payee = s.user_id;
end;
$$;

-- "Decline" while it's arriving (5.03): declined | too_late | not_found.
create function public.send_decline(session_token_hash bytea, ref text, reason_given text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  p public.sends%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if reason_given is not null and reason_given not in ('wrong_person', 'not_wanted', 'other') then
    raise exception 'Unknown reason.' using errcode = '22023';
  end if;
  select * into p from public.sends x where x.reference = upper(btrim(ref)) and x.payee = s.user_id;
  if p.id is null then
    return 'not_found';
  end if;
  if p.status <> 'held' or p.release_at <= now() then
    return 'too_late';
  end if;
  if public.send_finish(p.id, 'decline') <> 'declined' then
    return 'too_late';
  end if;
  update public.sends set refused_reason = reason_given where id = p.id;
  return 'declined';
end;
$$;

-- RCV 4.01: a reference from an alert, checked against payments to this
-- person only. real | arriving | not_arrived | not_found.
create function public.alert_check(session_token_hash bytea, ref text)
returns table (outcome text, payer_name text, payer_alias text, amount bigint, at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  p public.sends%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into p from public.sends x
   where x.reference = upper(btrim(coalesce(ref, ''))) and x.payee = s.user_id;
  if p.id is null then
    return query select 'not_found'::text, null::text, null::text, null::bigint, null::timestamptz;
    return;
  end if;
  return query
    select case p.status when 'sent' then 'real' when 'held' then 'arriving' else 'not_arrived' end,
           pr.display_name, pr.alias, p.amount, coalesce(p.done_at, p.created_at)
      from (select 1) one
      left join public.profiles pr on pr.id = p.payer;
end;
$$;

-- ---------------------------------------------------------------------------
-- The wallet's activity (M4): a declined payment never happened for either
-- side; a code's fee shows as itself.
-- ---------------------------------------------------------------------------

create or replace function public.wallet_activity(session_token_hash bytea, how_many integer)
returns table (
  entry bigint, kind text, amount bigint, other_name text, other_alias text, memo text, at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wallet uuid;
  shown bigint;
begin
  if how_many is null or how_many not between 1 and 50 then
    raise exception 'Ask for 1 to 50.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  wallet := public.wallet_of(s.user_id);
  shown := public.duress_spendable(s.user_id);
  return query
    select e.id,
           case when e.kind in ('send', 'send_release') then 'transfer' else e.kind end,
           mine.amount,
           case when e.kind = 'transfer' then p.display_name
                when e.kind = 'send' then sp.display_name
                when e.kind = 'send_release' then rp.display_name end,
           case when e.kind = 'transfer' then p.alias
                when e.kind = 'send' then sp.alias
                when e.kind = 'send_release' then rp.alias end,
           case when e.kind in ('transfer', 'send', 'send_release', 'code_fee') then e.memo end,
           e.created_at
      from public.ledger_lines mine
      join public.ledger_entries e on e.id = mine.entry_id
      left join public.ledger_lines other
        on e.kind = 'transfer' and other.entry_id = e.id and other.account_id <> wallet
      left join public.ledger_accounts oa on oa.id = other.account_id and oa.kind = 'wallet'
      left join public.profiles p on p.id = oa.owner
      left join public.sends sh on e.kind = 'send' and sh.hold_entry = e.id
      left join public.profiles sp on sp.id = sh.payee
      left join public.sends sr on e.kind = 'send_release' and sr.done_entry = e.id
      left join public.profiles rp on rp.id = sr.payer
     where mine.account_id = wallet
       and e.kind <> 'send_undo'
       and not (e.kind = 'send' and sh.status in ('undone', 'refused', 'declined'))
       and (shown is null or abs(mine.amount) <= shown)
     order by mine.id desc
     limit how_many;
end;
$$;

-- ---------------------------------------------------------------------------
-- Alerts (M5): a request to pay, one cancelled or declined, and a payment
-- declined. Everything else as before.
-- ---------------------------------------------------------------------------

create or replace function public.notify_from_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := new.subject_id;
  d jsonb := new.details;
  phone text := (select x.label from public.devices x where x.id = new.device_id);
  other record;
  old_phones uuid[];
begin
  if owner is null then
    return null;
  end if;
  case new.action
    when 'money.test_added' then
      perform public.notify(owner, 'money_in', 'test_money', jsonb_build_object('amount', d -> 'amount'));
    when 'money.received' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'from')::uuid;
      perform public.notify(owner, 'money_in', 'money_received', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias, 'entry', d -> 'entry'));
    when 'money.sent' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'to')::uuid;
      perform public.notify(owner, 'money_out', 'money_sent', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias, 'entry', d -> 'entry'));
    when 'money.send_declined' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'to')::uuid;
      perform public.notify(owner, 'money_out', 'payment_declined', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
        'reference', d ->> 'reference'));
    when 'request.made' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'from')::uuid;
      perform public.notify(owner, 'requests', 'request_received', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
        'reference', d ->> 'reference', 'purpose', d ->> 'purpose', 'words', d ->> 'words'));
    when 'request.cancelled' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'from')::uuid;
      perform public.notify(owner, 'requests', 'request_cancelled', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
        'reference', d ->> 'reference'));
    when 'request.declined' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'by')::uuid;
      perform public.notify(owner, 'requests', 'request_declined', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
        'reference', d ->> 'reference'));
    when 'signin.succeeded' then
      perform public.notify(owner, 'security',
        case when d ->> 'where' = 'website' then 'signed_in_website' else 'signed_in' end,
        jsonb_strip_nulls(jsonb_build_object('phone', phone, 'method', d ->> 'method')));
    when 'device.moved' then
      -- The phone that was replaced hears about it, once (NTF 2.03).
      select array_agg(x.id) into old_phones from public.devices x
       where x.user_id = owner and x.id is distinct from new.device_id;
      perform public.notify(owner, 'security', 'phone_moved',
        jsonb_strip_nulls(jsonb_build_object('phone', phone)), coalesce(old_phones, '{}'));
    when 'recovery.started' then
      perform public.notify(owner, 'security', 'recovery_started', jsonb_build_object('kind', d ->> 'kind'));
    when 'password.changed', 'password.reset' then
      perform public.notify(owner, 'security', 'password_changed', '{}'::jsonb);
    when 'pin.changed', 'pin.reset' then
      perform public.notify(owner, 'security', 'pin_changed', '{}'::jsonb);
    when 'account.frozen' then
      perform public.notify(owner, 'security', 'frozen', '{}'::jsonb);
    when 'account.unfrozen' then
      perform public.notify(owner, 'security', 'unfrozen', '{}'::jsonb);
    when 'trusted_country.added' then
      perform public.notify(owner, 'security', 'trusted_country',
        jsonb_build_object('country', d ->> 'country', 'active_from', d ->> 'active_from'));
    when 'phone.changed' then
      perform public.notify(owner, 'security', 'phone_changed', jsonb_build_object('to', d ->> 'to'));
    when 'email.changed' then
      perform public.notify(owner, 'security', 'email_changed', '{}'::jsonb);
    when 'limit.raise_started' then
      perform public.notify(owner, 'security', 'limit_raising',
        jsonb_build_object('amount', d -> 'to', 'from_time', d ->> 'from_time'));
    when 'instant.on' then
      perform public.notify(owner, 'security', 'instant_on', '{}'::jsonb);
    when 'tier.changed' then
      if (d ->> 'to')::int > coalesce((d ->> 'from')::int, 0) then
        perform public.notify(owner, 'account', 'verified', jsonb_build_object('tier', (d ->> 'to')::int));
      end if;
    when 'identity.recheck_requested' then
      perform public.notify(owner, 'account', 'recheck', '{}'::jsonb);
    when 'account.hold_set' then
      perform public.notify(owner, 'account', 'hold_set', jsonb_build_object('hold', d ->> 'kind'));
    when 'account.hold_lifted' then
      perform public.notify(owner, 'account', 'hold_lifted', jsonb_build_object('hold', d ->> 'kind'));
    else
      null;
  end case;
  return null;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.receive_rules_for(uuid),
  public.receive_new_reference(),
  public.request_outstanding(uuid),
  public.request_status(public.money_requests),
  public.request_make(bytea, text, bigint, text, text, text),
  public.request_state(bytea, text),
  public.request_payments(bytea, text),
  public.requests_mine(bytea, integer),
  public.request_close_held(uuid),
  public.request_cancel(bytea, text),
  public.request_decline(bytea, text),
  public.code_make(bytea, bigint, text, text, integer, text),
  public.code_status(public.pay_codes),
  public.code_mine(bytea, text),
  public.code_payments(bytea, text, integer),
  public.codes_live(bytea),
  public.code_retire(bytea, text),
  public.code_lookup(bytea, text),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text),
  public.settlements(bytea),
  public.settlements_waiting(bytea),
  public.incoming_state(bytea, text),
  public.send_decline(bytea, text, text),
  public.alert_check(bytea, text)
  from public, anon, authenticated, service_role;

grant execute on function
  public.request_make(bytea, text, bigint, text, text, text),
  public.request_state(bytea, text),
  public.request_payments(bytea, text),
  public.requests_mine(bytea, integer),
  public.request_cancel(bytea, text),
  public.request_decline(bytea, text),
  public.code_make(bytea, bigint, text, text, integer, text),
  public.code_mine(bytea, text),
  public.code_payments(bytea, text, integer),
  public.codes_live(bytea),
  public.code_retire(bytea, text),
  public.code_lookup(bytea, text),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text),
  public.settlements(bytea),
  public.settlements_waiting(bytea),
  public.incoming_state(bytea, text),
  public.send_decline(bytea, text, text),
  public.alert_check(bytea, text)
  to service_role;
