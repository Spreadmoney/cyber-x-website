-- ===========================================================================
-- M11 · Bills and airtime (BIL 1, ATD 1).
--
--   A bill: choose the biller, give the meter, smartcard or account number,
--   see the name the biller gives (1.05), choose a package or an amount, and
--   pay with a ₦50 fee. Electricity prepaid gives a token, kept with the
--   purchase. Airtime and data: a number, its network (detected, changeable),
--   an amount or a bundle; no fee.
--
--   The provider is simulated (decision 1): names come back from Cyber X's
--   stand-in, tokens are made here, and the team can make a biller or
--   network slow or unavailable, or fail the next purchase.
--
--   Ledger   bill        wallet -(a+f), bill_holding +(a+f)
--            bill_done   bill_holding -(a+f), biller_partner +a, fees +f
--            bill_back   bill_holding -(a+f), wallet +(a+f)
--            (airtime and data use the same three, with no fee)
--   A purchase that can't start moves nothing (1.09e, 1.08c). One that fails
--   after it left comes back whole (1.09f, 1.08d). One that's late (1.09d,
--   1.08b) comes back by itself when its wait runs out (decision 4).
--   Decisions (Ayora, 24 Nov 2026): simulated provider; real names, no
--   logos; ₦50 a bill, airtime and data free; automatic refunds, the support
--   ticket waits for M16; contacts where the phone allows; a text code from
--   ₦100,000 on bills; verified people only.
-- ===========================================================================

alter table public.ledger_entries drop constraint ledger_entries_kind_check;
alter table public.ledger_entries add constraint ledger_entries_kind_check
  check (kind in ('test_money', 'transfer', 'send', 'send_release', 'send_undo', 'code_fee',
                  'bank_in', 'card_in', 'withdraw', 'withdraw_sent', 'withdraw_back',
                  'bill', 'bill_done', 'bill_back'));

insert into public.ledger_accounts (kind, code, currency)
values ('system', 'bill_holding', 'NGN'), ('system', 'biller_partner', 'NGN');

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers)
-- ---------------------------------------------------------------------------

create table public.bill_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  bill_fee bigint not null check (bill_fee >= 0),
  airtime_fee bigint not null check (airtime_fee >= 0),
  -- How long a late purchase waits before it comes back by itself.
  bill_wait_minutes integer not null check (bill_wait_minutes between 1 and 1440),
  airtime_wait_minutes integer not null check (airtime_wait_minutes between 1 and 1440),
  second_check_from bigint not null check (second_check_from > 0),
  bill_min bigint not null check (bill_min > 0),
  airtime_min bigint not null check (airtime_min > 0),
  airtime_max bigint not null check (airtime_max > 0),
  -- A mobile number in the country, as stored (+234…).
  mobile_pattern text not null
);
insert into public.bill_rules values
  ('NG', 5000, 0, 30, 5, 10000000, 10000, 5000, 5000000, '^\+234(70|80|81|90|91)[0-9]{8}$');
alter table public.bill_rules enable row level security;
revoke all on public.bill_rules from public, anon, authenticated;

create function public.bill_rules_for(person uuid)
returns public.bill_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.bill_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

-- ---------------------------------------------------------------------------
-- The catalogue (decision 2: real names, no logos; prices as the simulated
-- provider lists them, replaced by the real one's)
-- ---------------------------------------------------------------------------

create table public.billers (
  code text primary key check (code ~ '^[a-z0-9]+(_[a-z0-9]+)*$'),
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  category text not null check (category in ('cable', 'electricity', 'internet', 'water')),
  name text not null,
  short text not null check (char_length(short) between 1 and 3),
  -- package: choose one (cable); meter: prepaid or postpaid (electricity);
  -- amount: any amount (internet, water).
  kind text not null check (kind in ('package', 'meter', 'amount')),
  account_label text not null,
  account_digits integer[] not null,
  hint text not null,
  -- The simulated provider's state (the team page): ok, slow, down.
  status text not null default 'ok' check (status in ('ok', 'slow', 'down')),
  position integer not null
);
alter table public.billers enable row level security;
revoke all on public.billers from public, anon, authenticated;

insert into public.billers (code, country_code, category, name, short, kind, account_label, account_digits, hint, position) values
  ('dstv', 'NG', 'cable', 'DStv', 'DS', 'package', 'Smartcard number', '{10}', 'It’s on the back of your decoder, or under My account in the DStv app.', 1),
  ('gotv', 'NG', 'cable', 'GOtv', 'GO', 'package', 'IUC number', '{10}', 'It’s on the sticker under your decoder.', 2),
  ('startimes', 'NG', 'cable', 'StarTimes', 'ST', 'package', 'Smartcard number', '{11}', 'It’s on the back of your decoder.', 3),
  ('ikeja', 'NG', 'electricity', 'Ikeja Electric', 'IE', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 1),
  ('eko', 'NG', 'electricity', 'Eko Electric', 'EK', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 2),
  ('abuja', 'NG', 'electricity', 'Abuja Electric', 'AB', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 3),
  ('enugu', 'NG', 'electricity', 'Enugu Electric', 'EN', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 4),
  ('port_harcourt', 'NG', 'electricity', 'Port Harcourt Electric', 'PH', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 5),
  ('ibadan', 'NG', 'electricity', 'Ibadan Electric', 'IB', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 6),
  ('kaduna', 'NG', 'electricity', 'Kaduna Electric', 'KA', 'meter', 'Meter number', '{11,13}', 'Find this on your last bill, or on the meter itself.', 7),
  ('spectranet', 'NG', 'internet', 'Spectranet', 'SP', 'amount', 'Account number', '{10}', 'It’s on your welcome email or in the Spectranet app.', 1),
  ('smile', 'NG', 'internet', 'Smile', 'SM', 'amount', 'Account number', '{10}', 'It’s on your router’s sticker or in the Smile app.', 2),
  ('lagos_water', 'NG', 'water', 'Lagos Water Corporation', 'LW', 'amount', 'Customer number', '{10}', 'It’s at the top of your water bill.', 1),
  ('fct_water', 'NG', 'water', 'FCT Water Board', 'FW', 'amount', 'Customer number', '{10}', 'It’s at the top of your water bill.', 2);

create table public.biller_packages (
  biller text not null references public.billers (code),
  code text not null check (code ~ '^[a-z0-9]+(_[a-z0-9]+)*$'),
  name text not null,
  months integer not null check (months between 1 and 12),
  price bigint not null check (price > 0),
  position integer not null,
  primary key (biller, code)
);
alter table public.biller_packages enable row level security;
revoke all on public.biller_packages from public, anon, authenticated;

insert into public.biller_packages values
  ('dstv', 'padi', 'Padi', 1, 440000, 1), ('dstv', 'yanga', 'Yanga', 1, 600000, 2),
  ('dstv', 'confam', 'Confam', 1, 1100000, 3), ('dstv', 'compact', 'Compact', 1, 1900000, 4),
  ('dstv', 'compact_plus', 'Compact Plus', 1, 3000000, 5), ('dstv', 'premium', 'Premium', 1, 4450000, 6),
  ('gotv', 'smallie', 'Smallie', 1, 190000, 1), ('gotv', 'jinja', 'Jinja', 1, 390000, 2),
  ('gotv', 'jolli', 'Jolli', 1, 580000, 3), ('gotv', 'max', 'Max', 1, 850000, 4),
  ('startimes', 'nova', 'Nova', 1, 190000, 1), ('startimes', 'basic', 'Basic', 1, 370000, 2),
  ('startimes', 'classic', 'Classic', 1, 550000, 3);

create table public.networks (
  code text primary key check (code ~ '^[a-z0-9]+$'),
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  name text not null,
  short text not null check (char_length(short) between 1 and 3),
  -- The first digits after the dial code (without the 0), longest first.
  prefixes text[] not null,
  status text not null default 'ok' check (status in ('ok', 'slow', 'down')),
  position integer not null
);
alter table public.networks enable row level security;
revoke all on public.networks from public, anon, authenticated;

insert into public.networks values
  ('mtn', 'NG', 'MTN', 'MT', '{803,806,703,706,813,816,810,814,903,906,913,916,704,707}', 'ok', 1),
  ('glo', 'NG', 'Glo', 'GL', '{805,807,705,815,811,905,915}', 'ok', 2),
  ('airtel', 'NG', 'Airtel', 'AI', '{802,808,708,812,701,902,901,904,907,912}', 'ok', 3),
  ('9mobile', 'NG', '9mobile', '9M', '{809,818,817,909,908}', 'ok', 4);

create table public.data_bundles (
  network text not null references public.networks (code),
  code text not null check (code ~ '^[a-z0-9]+(_[a-z0-9]+)*$'),
  size text not null,
  days integer not null check (days between 1 and 365),
  period text not null check (period in ('daily', 'weekly', 'monthly')),
  price bigint not null check (price > 0),
  includes text[] not null default '{}',
  position integer not null,
  primary key (network, code)
);
alter table public.data_bundles enable row level security;
revoke all on public.data_bundles from public, anon, authenticated;

insert into public.data_bundles
select n.code, b.code, b.size, b.days, b.period, b.price, b.includes, b.position
  from public.networks n
 cross join (values
   ('d500mb', '500MB', 1, 'daily', 15000, '{"500MB anytime data","No rollover"}'::text[], 1),
   ('m1_5gb', '1.5GB', 30, 'monthly', 100000, '{"1.5GB anytime data","No rollover"}'::text[], 2),
   ('w6gb', '6GB', 7, 'weekly', 150000, '{"4GB anytime data","2GB night data, 12am–5am","No rollover","Doesn’t stack with an active bundle"}'::text[], 3),
   ('m10gb', '10GB', 30, 'monthly', 400000, '{"10GB anytime data","No rollover"}'::text[], 4),
   ('m25gb', '25GB', 30, 'monthly', 800000, '{"25GB anytime data","Rolls over if you renew in time"}'::text[], 5)
 ) as b(code, size, days, period, price, includes, position);

-- The simulated provider's switch (decision 1): the next purchase fails
-- before it leaves, after (refunded), or is late. One row.
create table public.bill_sim (
  id boolean primary key default true check (id),
  simulated boolean not null default true,
  fail_next text check (fail_next is null or fail_next in ('before', 'after', 'late')),
  updated_at timestamptz not null default now()
);
insert into public.bill_sim default values;
alter table public.bill_sim enable row level security;
revoke all on public.bill_sim from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- What the screens read
-- ---------------------------------------------------------------------------

create function public.bill_catalogue(session_token_hash bytea)
returns table (
  code text, category text, name text, short text, kind text, account_label text,
  account_digits integer[], hint text, status text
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
    select b.code, b.category, b.name, b.short, b.kind, b.account_label, b.account_digits, b.hint, b.status
      from public.billers b
      join public.profiles p on p.id = s.user_id and p.country_code = b.country_code
     order by b.category, b.position;
end;
$$;

create function public.bill_packages(session_token_hash bytea, which text)
returns table (code text, name text, months integer, price bigint)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.session_unlocked(session_token_hash);
  return query
    select x.code, x.name, x.months, x.price from public.biller_packages x
     where x.biller = which order by x.position;
end;
$$;

create function public.network_catalogue(session_token_hash bytea)
returns table (code text, name text, short text, prefixes text[], status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select n.code, n.name, n.short, n.prefixes, n.status from public.networks n
      join public.profiles p on p.id = s.user_id and p.country_code = n.country_code
     order by n.position;
end;
$$;

create function public.data_bundle_list(session_token_hash bytea, which text)
returns table (code text, size text, days integer, period text, price bigint, includes text[])
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.session_unlocked(session_token_hash);
  return query
    select d.code, d.size, d.days, d.period, d.price, d.includes from public.data_bundles d
     where d.network = which order by d.position;
end;
$$;

-- The simulated biller's answer for an account. Internal. A number ending
-- 0000 isn't found; an electricity meter starting 66 is postpaid, with
-- ₦34,280.00 outstanding; a cable account is on its third-dearest package (DStv Compact).
create function public.bill_lookup(person uuid, which text, account text)
returns table (
  found boolean, account_name text, meter_type text, outstanding bigint, due_on date,
  current_package text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  b public.billers%rowtype;
begin
  select * into b from public.billers x where x.code = which;
  if account ~ '0000$' then
    return query select false, null::text, null::text, null::bigint, null::date, null::text;
    return;
  end if;
  return query
    select true, public.bank_holder_name(person),
           case when b.kind = 'meter' then case when account ~ '^66' then 'postpaid' else 'prepaid' end end,
           case when b.kind = 'meter' and account ~ '^66' then 3428000::bigint end,
           case when b.kind = 'meter' and account ~ '^66'
                then (date_trunc('month', now()) + interval '1 month' + interval '27 days')::date end,
           case when b.kind = 'package'
                then (select p.code from public.biller_packages p where p.biller = which
                       order by p.price desc offset 2 limit 1) end;
end;
$$;

-- BIL 1.03–1.05: who the account belongs to. found | not_found |
-- unavailable | invalid, with what the biller says.
create function public.bill_account_check(session_token_hash bytea, which text, account text)
returns table (
  outcome text, account_name text, meter_type text, outstanding bigint, due_on date,
  current_package text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  b public.billers%rowtype;
  digits text := regexp_replace(coalesce(account, ''), '\D', '', 'g');
  answer record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into b from public.billers x where x.code = which;
  if b.code is null or not (char_length(digits) = any(b.account_digits)) then
    return query select 'invalid'::text, null::text, null::text, null::bigint, null::date, null::text;
    return;
  end if;
  if b.status = 'down' then
    return query select 'unavailable'::text, null::text, null::text, null::bigint, null::date, null::text;
    return;
  end if;
  select * into answer from public.bill_lookup(s.user_id, which, digits);
  if not answer.found then
    return query select 'not_found'::text, null::text, null::text, null::bigint, null::date, null::text;
    return;
  end if;
  return query select 'found'::text, answer.account_name, answer.meter_type, answer.outstanding,
                      answer.due_on, answer.current_package;
end;
$$;

-- ---------------------------------------------------------------------------
-- Purchases
-- ---------------------------------------------------------------------------

create table public.purchases (
  id uuid primary key default gen_random_uuid(),
  -- BX-5519-4512 (bills), AX-3H6N-8014 (airtime and data).
  reference text not null unique,
  owner uuid references public.profiles (id) on delete set null,
  kind text not null check (kind in ('bill', 'airtime', 'data')),
  -- The biller's or the network's code, and its name then.
  provider text not null,
  provider_name text not null,
  -- The meter, smartcard or account number; or the phone (+234…).
  account text not null,
  account_name text,
  -- prepaid | postpaid (electricity).
  meter_type text,
  item text,
  item_name text,
  amount bigint not null check (amount > 0),
  fee bigint not null check (fee >= 0),
  status text not null check (status in ('done', 'late', 'refunded')),
  -- A prepaid electricity token (BIL 1.09b): kept, so it's never lost.
  token text check (token is null or token ~ '^[0-9]{20}$'),
  hold_entry bigint not null references public.ledger_entries (id),
  done_entry bigint references public.ledger_entries (id),
  -- A late one comes back by itself at this time (decision 4).
  back_by timestamptz,
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  device_id uuid,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  check ((status = 'late') = (done_entry is null)),
  check ((status = 'late') = (back_by is not null))
);
create index purchases_owner on public.purchases (owner, created_at desc);
create index purchases_late on public.purchases (back_by) where status = 'late';
alter table public.purchases enable row level security;
revoke all on public.purchases from public, anon, authenticated;

-- Pay again (BIL 1.01): billers paid before, under a name you gave.
create table public.saved_billers (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  biller text not null references public.billers (code),
  account text not null,
  account_name text,
  label text check (label is null or char_length(btrim(label)) between 1 and 30),
  last_item text,
  last_amount bigint,
  last_paid_at timestamptz,
  unique (owner, biller, account)
);
alter table public.saved_billers enable row level security;
revoke all on public.saved_billers from public, anon, authenticated;

-- ATD 1.02's saved numbers ("Mum", "Tunde").
create table public.saved_numbers (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  phone text not null,
  label text not null check (char_length(btrim(label)) between 1 and 30),
  network text references public.networks (code),
  created_at timestamptz not null default now(),
  unique (owner, phone)
);
alter table public.saved_numbers enable row level security;
revoke all on public.saved_numbers from public, anon, authenticated;

-- What a person has sent today counts bills and airtime too (unless refunded).
create or replace function public.ledger_sent_today(person uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select (
    select coalesce(sum(-l.amount), 0)
      from public.ledger_lines l
      join public.ledger_entries e on e.id = l.entry_id and e.kind = 'transfer'
      join public.ledger_accounts a on a.id = l.account_id and a.kind = 'wallet' and a.owner = person
     where l.amount < 0 and l.created_at >= (select d.starts from public.essentials_day(person) d)
  ) + (
    select coalesce(sum(s.amount), 0) from public.sends s
     where s.payer = person and s.status in ('held', 'sent', 'protected')
       and s.created_at >= (select d.starts from public.essentials_day(person) d)
  ) + (
    select coalesce(sum(w.amount), 0) from public.withdrawals w
     where w.owner = person and w.status <> 'returned'
       and w.created_at >= (select d.starts from public.essentials_day(person) d)
  ) + (
    select coalesce(sum(p.amount), 0) from public.purchases p
     where p.owner = person and p.status <> 'refunded'
       and p.created_at >= (select d.starts from public.essentials_day(person) d)
  )
$$;

-- A 20-digit token (simulated; the real biller's comes back instead).
create function public.bill_new_token()
returns text
language sql
volatile
set search_path = ''
as $$
  select string_agg(floor(random() * 10)::int::text, '') from generate_series(1, 20)
$$;

-- Delivered: the token (prepaid electricity) and the provider paid. Internal.
create function public.purchase_deliver(which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  p public.purchases%rowtype;
  holding uuid := public.ledger_system_account('bill_holding');
  partner uuid := public.ledger_system_account('biller_partner');
  fees uuid := public.ledger_system_account('fees');
  made bigint;
  given text;
begin
  select * into p from public.purchases x where x.id = which and x.status = 'late' for update skip locked;
  if p.id is null then
    return 'not_waiting';
  end if;
  perform 1 from public.ledger_accounts a where a.id in (holding, partner, fees) order by a.id for update;
  made := public.ledger_post_lines('bill_done', p.idem_key || ':done', null, p.owner,
                                   array[holding, partner, fees], array[-(p.amount + p.fee), p.amount, p.fee]);
  given := case when p.meter_type = 'prepaid' then public.bill_new_token() end;
  update public.purchases
     set status = 'done', done_entry = made, done_at = now(), back_by = null, token = given
   where id = p.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (p.owner, p.owner, 'bill.done',
          jsonb_build_object('reference', p.reference, 'amount', p.amount, 'fee', p.fee, 'kind', p.kind,
                             'provider', p.provider_name, 'item', p.item_name, 'token', given is not null,
                             'account', right(p.account, 4)));
  return 'done';
end;
$$;

-- Comes back whole, fee included (1.09f, 1.08d). Internal.
create function public.purchase_refund(which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  p public.purchases%rowtype;
  holding uuid := public.ledger_system_account('bill_holding');
  wallet uuid;
  made bigint;
begin
  select * into p from public.purchases x where x.id = which and x.status = 'late' for update skip locked;
  if p.id is null then
    return 'not_waiting';
  end if;
  wallet := public.wallet_of(p.owner);
  perform 1 from public.ledger_accounts a where a.id in (holding, wallet) order by a.id for update;
  made := public.ledger_post_lines('bill_back', p.idem_key || ':back', null, p.owner,
                                   array[holding, wallet], array[-(p.amount + p.fee), p.amount + p.fee]);
  update public.purchases set status = 'refunded', done_entry = made, done_at = now(), back_by = null
   where id = p.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (p.owner, p.owner, 'bill.refunded',
          jsonb_build_object('reference', p.reference, 'amount', p.amount + p.fee, 'kind', p.kind,
                             'provider', p.provider_name, 'account', right(p.account, 4)));
  return 'refunded';
end;
$$;

-- Late ones whose wait has run out come back (page loads, the daily job).
create function public.purchases_settle_due(how_many integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  due uuid;
  finished integer := 0;
begin
  for due in
    select p.id from public.purchases p where p.status = 'late' and p.back_by <= now()
     order by p.back_by limit greatest(1, least(coalesce(how_many, 50), 500))
  loop
    if public.purchase_refund(due) = 'refunded' then
      finished := finished + 1;
    end if;
  end loop;
  return finished;
end;
$$;

create function public.purchase_new_reference(prefix text, last4 text)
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
    made := prefix || '-';
    for i in 1..4 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    made := made || '-' || last4;
    exit when not exists (select 1 from public.purchases p where p.reference = made);
  end loop;
  return made;
end;
$$;

-- The common part of paying a bill or buying airtime: the approvals, the
-- limits, the hold, then the simulated provider's answer. Internal.
create function public.purchase_make(
  person uuid, session_row uuid, device uuid, what text, provider_code text, provider_label text,
  provider_status text, account text, account_label text, meter text, item_code text, item_label text,
  how_much bigint, charge bigint, key text, approval uuid, second_approval uuid, approval_kind text,
  needs_second boolean, wait_minutes integer
)
returns table (outcome text, reference text, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  wallet uuid := public.wallet_of(person);
  holding uuid := public.ledger_system_account('bill_holding');
  total bigint := how_much + charge;
  target text := provider_code || ':' || account;
  first_method text;
  second_method text;
  ok record;
  have bigint;
  sim public.bill_sim%rowtype;
  made bigint;
  ref text;
  p public.purchases%rowtype;
  result text;
begin
  first_method := public.bank_take_approval(session_row, approval, approval_kind, target, total);
  if first_method is null or first_method not in ('passkey', 'pin') then
    return query select 'not_approved'::text, null::text, null::bigint;
    return;
  end if;
  if needs_second then
    second_method := public.bank_take_approval(session_row, second_approval, approval_kind || '_second', target, total);
    if second_method is null or second_method = first_method or second_method not in ('code', 'passkey') then
      return query select 'not_approved'::text, null::text, null::bigint;
      return;
    end if;
  end if;
  perform 1 from public.ledger_accounts a where a.id in (wallet, holding) order by a.id for update;
  select * into ok from public.ledger_may_move(person, 'out', total, wallet);
  if not ok.allowed then
    return query select ok.reason, null::text, (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  have := coalesce(public.duress_spendable(person), (select a.balance from public.ledger_accounts a where a.id = wallet));
  if have < total then
    if public.duress_spendable(person) is not null then
      insert into public.audit_log (actor_id, subject_id, action, details, device_id)
      values (person, person, 'duress.payment_held', jsonb_build_object('amount', total, 'to', what), device);
      insert into public.duress_alerts (user_id, device_id) values (person, device);
    end if;
    return query select 'insufficient'::text, null::text, (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  select * into sim from public.bill_sim for update;
  -- It can't start: nothing moves (1.09e, 1.08c).
  if provider_status = 'down' or (sim.simulated and sim.fail_next = 'before') then
    if sim.fail_next = 'before' then
      update public.bill_sim set fail_next = null, updated_at = now();
    end if;
    return query select 'unavailable'::text, null::text, (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  made := public.ledger_post_lines('bill', key, provider_label || ' · ' || coalesce(item_label, account),
                                   person, array[wallet, holding], array[-total, total]);
  -- BX-5512-7032 (the account's first 4, as drawn); AX-3H6N-8014 (the
  -- number's last 4).
  ref := public.purchase_new_reference(case when what = 'bill' then 'BX' else 'AX' end,
                                       case when what = 'bill' then left(account, 4) else right(account, 4) end);
  insert into public.purchases (reference, owner, kind, provider, provider_name, account, account_name, meter_type,
                                item, item_name, amount, fee, status, hold_entry, back_by, idem_key, device_id)
  values (ref, person, what, provider_code, provider_label, account, account_label, meter, item_code, item_label,
          how_much, charge, 'late', made, now() + make_interval(mins => wait_minutes), key, device)
  returning * into p;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (person, person, 'bill.approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', charge, 'kind', what,
                             'provider', provider_label, 'method', first_method, 'second', second_method), device);
  if provider_status = 'slow' or (sim.simulated and sim.fail_next = 'late') then
    -- Late (1.09d, 1.08b): it comes back by itself at back_by.
    if sim.fail_next = 'late' then
      update public.bill_sim set fail_next = null, updated_at = now();
    end if;
    result := 'late';
  elsif sim.simulated and sim.fail_next = 'after' then
    update public.bill_sim set fail_next = null, updated_at = now();
    result := public.purchase_refund(p.id);
  else
    result := public.purchase_deliver(p.id);
  end if;
  return query select result, ref, (select a.balance from public.ledger_accounts a where a.id = wallet);
end;
$$;

-- BIL 1.07 Continue, after 1.08: done | late | refunded | unavailable |
-- duplicate | not_approved | not_found | not_verified | below_minimum |
-- wrong_amount | insufficient | <money_may_move reason>, with the reference.
create function public.bill_pay(
  session_token_hash bytea, which text, account text, package text, how_much bigint, key text,
  approval uuid, second_approval uuid
)
returns table (outcome text, reference text, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  r public.bill_rules;
  b public.billers%rowtype;
  digits text := regexp_replace(coalesce(account, ''), '\D', '', 'g');
  answer record;
  pkg public.biller_packages%rowtype;
  done public.purchases%rowtype;
  amount bigint := how_much;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select x.id into session_row from public.sessions x where x.token_hash = session_token_hash and x.ended_at is null;
  if key is null or char_length(key) not between 8 and 100 or how_much is null or how_much <= 0
     or how_much > 100000000000 then
    raise exception 'A bill needs an amount and a key.' using errcode = '22023';
  end if;
  select * into done from public.purchases p where p.idem_key = key;
  if done.id is not null then
    if done.owner is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference,
                        (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id));
    return;
  end if;
  if (select l.tier from public.limits_for(s.user_id) l) < 1 then
    return query select 'not_verified'::text, null::text, null::bigint;
    return;
  end if;
  r := public.bill_rules_for(s.user_id);
  select * into b from public.billers x where x.code = which;
  if b.code is null or not (char_length(digits) = any(b.account_digits)) then
    return query select 'not_found'::text, null::text, null::bigint;
    return;
  end if;
  select * into answer from public.bill_lookup(s.user_id, which, digits);
  if not answer.found then
    return query select 'not_found'::text, null::text, null::bigint;
    return;
  end if;
  if b.kind = 'package' then
    -- The catalogue's price, never the phone's (rule).
    select * into pkg from public.biller_packages x where x.biller = which and x.code = package;
    if pkg.code is null then
      return query select 'not_found'::text, null::text, null::bigint;
      return;
    end if;
    if pkg.price <> how_much then
      return query select 'wrong_amount'::text, null::text, null::bigint;
      return;
    end if;
  elsif how_much < r.bill_min then
    return query select 'below_minimum'::text, null::text, null::bigint;
    return;
  end if;
  return query
    select * from public.purchase_make(
      s.user_id, session_row, s.device_id, 'bill', b.code, b.name, b.status, digits, answer.account_name,
      answer.meter_type, pkg.code,
      case when pkg.code is not null then b.name || ' ' || pkg.name
           when b.kind = 'meter' then 'Meter ' || digits else b.name end,
      amount, r.bill_fee, key, approval, second_approval, 'bill', amount >= r.second_check_from,
      r.bill_wait_minutes);
  -- Pay again: kept up to date for a saved biller.
  update public.saved_billers sb set last_item = pkg.code, last_amount = amount, last_paid_at = now(),
         account_name = answer.account_name
   where sb.owner = s.user_id and sb.biller = which and sb.account = digits
     and exists (select 1 from public.purchases p where p.idem_key = key);
end;
$$;

-- The network a number is on, by its first digits (ATD 1.03 "We detected").
create function public.network_for(person uuid, phone text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select n.code from public.networks n
    join public.profiles p on p.id = person and p.country_code = n.country_code
   where exists (select 1 from unnest(n.prefixes) x where substr(phone, 5, char_length(x)) = x)
   order by n.position limit 1
$$;

-- ATD 1.05 Continue, after 1.06: the same outcomes as a bill.
create function public.airtime_buy(
  session_token_hash bytea, which text, phone text, bundle text, how_much bigint, key text, approval uuid
)
returns table (outcome text, reference text, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  r public.bill_rules;
  n public.networks%rowtype;
  d public.data_bundles%rowtype;
  done public.purchases%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select x.id into session_row from public.sessions x where x.token_hash = session_token_hash and x.ended_at is null;
  if key is null or char_length(key) not between 8 and 100 or how_much is null or how_much <= 0 then
    raise exception 'A top-up needs an amount and a key.' using errcode = '22023';
  end if;
  select * into done from public.purchases p where p.idem_key = key;
  if done.id is not null then
    if done.owner is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference,
                        (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id));
    return;
  end if;
  if (select l.tier from public.limits_for(s.user_id) l) < 1 then
    return query select 'not_verified'::text, null::text, null::bigint;
    return;
  end if;
  r := public.bill_rules_for(s.user_id);
  if phone is null or phone !~ r.mobile_pattern then
    return query select 'invalid'::text, null::text, null::bigint;
    return;
  end if;
  select * into n from public.networks x
   where x.code = which and x.country_code = (select p.country_code from public.profiles p where p.id = s.user_id);
  if n.code is null then
    return query select 'not_found'::text, null::text, null::bigint;
    return;
  end if;
  if bundle is not null then
    select * into d from public.data_bundles x where x.network = which and x.code = bundle;
    if d.code is null then
      return query select 'not_found'::text, null::text, null::bigint;
      return;
    end if;
    if d.price <> how_much then
      return query select 'wrong_amount'::text, null::text, null::bigint;
      return;
    end if;
  elsif how_much < r.airtime_min or how_much > r.airtime_max then
    return query select 'below_minimum'::text, null::text, null::bigint;
    return;
  end if;
  return query
    select * from public.purchase_make(
      s.user_id, session_row, s.device_id, case when d.code is null then 'airtime' else 'data' end,
      n.code, n.name, n.status, phone, null, null, d.code,
      case when d.code is null then 'Airtime' else d.size || ' · ' || d.days || case when d.days = 1 then ' day' else ' days' end end,
      how_much, r.airtime_fee, key, approval, null, 'airtime', false, r.airtime_wait_minutes);
end;
$$;

-- BIL 1.09–1.09f, ATD 1.08–1.08d: one purchase.
create function public.purchase_state(session_token_hash bytea, ref text)
returns table (
  status text, reference text, kind text, provider text, provider_name text, account text,
  account_name text, meter_type text, item_name text, amount bigint, fee bigint, token text,
  back_by timestamptz, created_at timestamptz, done_at timestamptz, saved_label text, saved boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  perform public.purchases_settle_due(20);
  return query
    select p.status, p.reference, p.kind, p.provider, p.provider_name, p.account, p.account_name,
           p.meter_type, p.item_name, p.amount, p.fee, p.token, p.back_by, p.created_at, p.done_at,
           coalesce(sb.label, sn.label), (sb.id is not null or sn.id is not null)
      from public.purchases p
      left join public.saved_billers sb on p.kind = 'bill' and sb.owner = p.owner and sb.biller = p.provider
                                       and sb.account = p.account
      left join public.saved_numbers sn on p.kind <> 'bill' and sn.owner = p.owner and sn.phone = p.account
     where p.reference = upper(btrim(ref)) and p.owner = s.user_id;
end;
$$;

-- BIL 1.09c, and ATD's own "Save as": saved | invalid | not_found.
create function public.purchase_save(session_token_hash bytea, ref text, name text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  p public.purchases%rowtype;
  clean text := btrim(coalesce(name, ''));
begin
  select * into s from public.session_unlocked(session_token_hash);
  if char_length(clean) not between 1 and 30 then
    return 'invalid';
  end if;
  select * into p from public.purchases x where x.reference = upper(btrim(ref)) and x.owner = s.user_id;
  if p.id is null then
    return 'not_found';
  end if;
  if p.kind = 'bill' then
    insert into public.saved_billers (owner, biller, account, account_name, label, last_item, last_amount, last_paid_at)
    values (s.user_id, p.provider, p.account, p.account_name, clean, p.item, p.amount, p.created_at)
    on conflict (owner, biller, account) do update set label = excluded.label;
  else
    if (select count(*) from public.saved_numbers x where x.owner = s.user_id) >= 20
       and not exists (select 1 from public.saved_numbers x where x.owner = s.user_id and x.phone = p.account) then
      return 'invalid';
    end if;
    insert into public.saved_numbers (owner, phone, label, network)
    values (s.user_id, p.account, clean, p.provider)
    on conflict (owner, phone) do update set label = excluded.label, network = excluded.network;
  end if;
  return 'saved';
end;
$$;

-- BIL 1.01's Pay again.
create function public.saved_billers_mine(session_token_hash bytea)
returns table (
  biller text, name text, short text, category text, account text, account_name text, label text,
  last_item text, last_amount bigint, last_paid_at timestamptz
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
    select x.biller, b.name, b.short, b.category, x.account, x.account_name, x.label, x.last_item,
           x.last_amount, x.last_paid_at
      from public.saved_billers x join public.billers b on b.code = x.biller
     where x.owner = s.user_id
     order by x.last_paid_at desc nulls last;
end;
$$;

-- ATD 1.01–1.02: saved numbers, recent ones, and the last purchase (Buy again).
create function public.airtime_people(session_token_hash bytea)
returns table (
  phone text, label text, network text, saved boolean, last_kind text, last_item text, last_item_name text,
  last_amount bigint, last_at timestamptz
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
    with recent as (
      select distinct on (p.account) p.account, p.provider, p.kind, p.item, p.item_name, p.amount, p.created_at
        from public.purchases p
       where p.owner = s.user_id and p.kind in ('airtime', 'data') and p.status <> 'refunded'
       order by p.account, p.created_at desc
    )
    select coalesce(n.phone, r.account), n.label, coalesce(n.network, r.provider), n.id is not null,
           r.kind, r.item, r.item_name, r.amount, r.created_at
      from public.saved_numbers n
      full join recent r on r.account = n.phone and n.owner = s.user_id
     where (n.id is null or n.owner = s.user_id)
     order by r.created_at desc nulls last, n.created_at desc
     limit 20;
end;
$$;

-- ATD 1.01 "Your number": the person's own, as they signed up with it.
create function public.airtime_my_number(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select '+' || u.phone from auth.users u where u.id = s.user_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- The team page (decision 1)
-- ---------------------------------------------------------------------------

create function public.staff_bill_sim(session_token_hash bytea)
returns table (simulated boolean, fail_next text, late integer, slow text[], down text[])
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select b.simulated, b.fail_next,
           (select count(*)::integer from public.purchases p where p.status = 'late'),
           array(select x.code from public.billers x where x.status = 'slow'
                 union all select n.code from public.networks n where n.status = 'slow'),
           array(select x.code from public.billers x where x.status = 'down'
                 union all select n.code from public.networks n where n.status = 'down')
      from public.bill_sim b;
end;
$$;

-- The next purchase (before | after | late | null), a biller's or a
-- network's state (ok | slow | down), and delivering the late ones now.
-- Returns how many late ones were delivered.
create function public.staff_bill_sim_set(
  session_token_hash bytea, fail text, provider text, provider_status text, deliver_late boolean
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  due uuid;
  delivered integer := 0;
begin
  if not (select b.simulated from public.bill_sim b) then
    raise exception 'Only while the provider is simulated.' using errcode = '42501';
  end if;
  if fail is not null and fail not in ('before', 'after', 'late') then
    raise exception 'before, after, late or nothing.' using errcode = '22023';
  end if;
  update public.bill_sim set fail_next = fail, updated_at = now();
  if provider is not null then
    if provider_status not in ('ok', 'slow', 'down') then
      raise exception 'ok, slow or down.' using errcode = '22023';
    end if;
    update public.billers set status = provider_status where code = provider;
    update public.networks set status = provider_status where code = provider;
  end if;
  if coalesce(deliver_late, false) then
    for due in select p.id from public.purchases p where p.status = 'late' order by p.created_at loop
      if public.purchase_deliver(due) = 'done' then
        delivered := delivered + 1;
      end if;
    end loop;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, staff, 'staff.bill_sim',
          jsonb_build_object('fail_next', fail, 'provider', provider, 'status', provider_status,
                             'delivered', delivered));
  return delivered;
end;
$$;

-- ---------------------------------------------------------------------------
-- History (M14), Home (M4), alerts (M5)
-- ---------------------------------------------------------------------------

-- kind: … | bill | airtime (data included); for_kind: … | bill | airtime | data
create or replace function public.history_rows(person uuid)
returns table (
  key text, kind text, status text, amount bigint, fee bigint, memo text, at timestamptz,
  done_at timestamptz, other uuid, for_kind text, for_ref text
)
language sql
stable
security definer
set search_path = ''
as $$
  select s.reference, 'sent', s.status, s.amount, s.fee, s.note, s.created_at, s.done_at, s.payee,
         case when x.id is not null then 'safe'
              when r.id is not null and r.split_id is not null then 'split'
              when r.id is not null then 'request'
              when c.id is not null then 'code'
              when o.id is not null then 'return'
              when sp.id is not null then 'split_paid' end,
         coalesce(x.reference, r.reference, c.reference, o.reference)
    from public.sends s
    left join public.safe_sales x on x.send_id = s.id
    left join public.money_requests r on r.id = s.request_id
    left join public.pay_codes c on c.id = s.code_id
    left join public.sends o on o.id = s.return_of
    left join public.splits sp on sp.send_id = s.id
   where s.payer = person
  union all
  select s.reference, 'received', s.status, s.amount, 0, s.note, s.created_at, s.done_at, s.payer,
         case when x.id is not null then 'safe'
              when r.id is not null and r.split_id is not null then 'split'
              when r.id is not null then 'request'
              when c.id is not null then 'code'
              when o.id is not null then 'return' end,
         coalesce(x.reference, r.reference, c.reference, o.reference)
    from public.sends s
    left join public.safe_sales x on x.send_id = s.id
    left join public.money_requests r on r.id = s.request_id
    left join public.pay_codes c on c.id = s.code_id
    left join public.sends o on o.id = s.return_of
   where s.payee = person
     and (s.status in ('held', 'sent', 'protected') or (s.status = 'refused' and x.id is not null))
  union all
  select 'E' || e.id, e.kind, 'done', mine.amount, 0, e.memo, e.created_at, e.created_at, oa.owner,
         null, null
    from public.ledger_lines mine
    join public.ledger_entries e on e.id = mine.entry_id and e.kind in ('test_money', 'transfer', 'code_fee')
    left join public.ledger_lines other
      on e.kind = 'transfer' and other.entry_id = e.id and other.account_id <> mine.account_id
    left join public.ledger_accounts oa on oa.id = other.account_id and oa.kind = 'wallet'
   where mine.account_id = public.wallet_of(person)
  union all
  select t.reference, 'added', case when t.status = 'credited' then 'done' else 'returned' end, t.amount, 0,
         'Bank transfer', t.created_at, t.created_at, null, 'bank', null
    from public.transfers_in t where t.owner = person
  union all
  select t.reference, 'added', 'done', t.amount, t.fee, initcap(t.brand) || ' •••• ' || t.last4,
         t.created_at, t.done_at, null, 'card', null
    from public.card_topups t where t.owner = person and t.status = 'added'
  union all
  select w.reference, 'withdrawn', w.status, w.amount, w.fee, w.bank_name || ' •••• ' || w.last4,
         w.created_at, w.done_at, null, 'withdraw', null
    from public.withdrawals w where w.owner = person
  union all
  select p.reference, case when p.kind = 'bill' then 'bill' else 'airtime' end, p.status, p.amount, p.fee,
         p.provider_name || ' · ' || coalesce(p.item_name, p.account), p.created_at, p.done_at, null, p.kind, null
    from public.purchases p where p.owner = person
$$;

create or replace function public.history_matches(
  h_kind text, h_amount bigint, h_fee bigint, h_memo text, h_key text, h_for_kind text, h_for_ref text,
  other_name text, other_alias text, direction text, kinds text[], q text
)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  money_in boolean := h_kind in ('received', 'test_money', 'added') or (h_kind = 'transfer' and h_amount > 0);
  wanted text := lower(btrim(coalesce(q, '')));
  digits text := regexp_replace(wanted, '[^0-9.]', '', 'g');
  minor bigint;
begin
  if direction = 'in' and not money_in then
    return false;
  end if;
  if direction = 'out' and money_in then
    return false;
  end if;
  if coalesce(cardinality(kinds), 0) > 0 and not (
       (h_kind = 'sent' and 'sent' = any(kinds))
    or (h_kind = 'received' and 'received' = any(kinds))
    or (h_for_kind in ('request', 'split') and 'obligations' = any(kinds))
    or (h_kind = 'added' and 'added' = any(kinds))
    or (h_kind = 'withdrawn' and 'withdrawn' = any(kinds))
    or (h_kind = 'bill' and 'bills' = any(kinds))
    or (h_kind = 'airtime' and 'airtime' = any(kinds))
    or (h_kind in ('test_money', 'transfer', 'code_fee') and 'other' = any(kinds))) then
    return false;
  end if;
  if wanted = '' then
    return true;
  end if;
  if position(wanted in lower(coalesce(other_name, ''))) > 0
     or position(ltrim(wanted, '@') in lower(coalesce(other_alias, ''))) > 0
     or position(wanted in lower(coalesce(h_memo, ''))) > 0
     or position(wanted in lower(h_key)) > 0
     or position(wanted in lower(coalesce(h_for_ref, ''))) > 0
     or (h_kind = 'test_money' and position(wanted in 'test money') > 0)
     or (h_kind = 'withdrawn' and position(wanted in 'withdrawal') > 0)
     or (h_kind = 'added' and position(wanted in 'add money') > 0)
     or (h_kind = 'bill' and position(wanted in 'bill') > 0)
     or (h_kind = 'airtime' and (position(wanted in 'airtime') > 0 or position(wanted in 'data') > 0)) then
    return true;
  end if;
  if digits ~ '^[0-9]+(\.[0-9]{1,2})?$' and wanted ~ '^[^a-z]*$' then
    minor := round(digits::numeric * 100)::bigint;
    return abs(h_amount) = minor or abs(h_amount) + h_fee = minor;
  end if;
  return false;
end;
$$;

create or replace function public.history_totals(
  session_token_hash bytea, direction text, kinds text[], from_at timestamptz, until_at timestamptz, q text
)
returns table (how_many integer, money_in bigint, money_out bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  shown bigint;
begin
  if coalesce(direction, 'all') not in ('all', 'in', 'out') or char_length(coalesce(q, '')) > 60 then
    raise exception 'A known direction and a short search.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  shown := public.duress_spendable(s.user_id);
  return query
    select count(*)::int,
           coalesce(sum(case when h.kind = 'received' and h.status = 'sent' then h.amount
                             when h.kind in ('test_money', 'transfer') and h.amount > 0 then h.amount
                             when h.kind = 'added' and h.status = 'done' then h.amount
                             else 0 end), 0)::bigint,
           coalesce(sum(case when h.kind = 'sent' and h.status in ('held', 'sent', 'protected') then h.amount + h.fee
                             when h.kind in ('transfer', 'code_fee') and h.amount < 0 then -h.amount
                             when h.kind = 'withdrawn' and h.status in ('sent', 'queued') then h.amount + h.fee
                             when h.kind in ('bill', 'airtime') and h.status in ('done', 'late') then h.amount + h.fee
                             else 0 end), 0)::bigint
      from public.history_rows(s.user_id) h
      left join public.profiles p on p.id = h.other
     where (from_at is null or h.at >= from_at)
       and (until_at is null or h.at < until_at)
       and (shown is null or abs(h.amount) + h.fee <= shown)
       and public.history_matches(h.kind, h.amount, h.fee, h.memo, h.key, h.for_kind, h.for_ref, p.display_name, p.alias, coalesce(direction, 'all'), kinds, q);
end;
$$;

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
           case when e.kind in ('transfer', 'send', 'send_release', 'code_fee', 'bank_in', 'card_in', 'withdraw', 'bill')
                  then e.memo
                when e.kind = 'withdraw_back' then wb.bank_name || ' •••• ' || wb.last4
                when e.kind = 'bill_back' then pb.provider_name || ' · ' || coalesce(pb.item_name, pb.account) end,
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
      left join public.withdrawals wb on e.kind = 'withdraw_back' and wb.done_entry = e.id
      left join public.purchases pb on e.kind = 'bill_back' and pb.done_entry = e.id
     where mine.account_id = wallet
       and e.kind <> 'send_undo'
       and not (e.kind = 'send' and sh.status in ('undone', 'refused', 'declined'))
       and (shown is null or abs(mine.amount) <= shown)
     order by mine.id desc
     limit how_many;
end;
$$;

-- A token is never put in an alert's words (lock screens are public): the
-- alert says it's ready, the app shows it.
create function public.notify_from_bill_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  d jsonb := new.details;
  owner uuid := new.subject_id;
  facts jsonb;
begin
  if owner is null then
    return null;
  end if;
  facts := jsonb_build_object('amount', d -> 'amount', 'fee', d -> 'fee', 'reference', d ->> 'reference',
                              'kind', d ->> 'kind', 'provider', d ->> 'provider', 'item', d ->> 'item',
                              'account', d ->> 'account');
  case new.action
    when 'bill.done' then
      perform public.notify(owner, 'money_out',
                            case when d ->> 'kind' = 'bill' then
                                   case when (d ->> 'token')::boolean then 'bill_token' else 'bill_paid' end
                                 else 'airtime_delivered' end,
                            facts);
    when 'bill.refunded' then
      perform public.notify(owner, 'money_in', 'purchase_refunded', facts);
    else
      null;
  end case;
  return null;
end;
$$;

create trigger audit_log_notify_bill after insert on public.audit_log
  for each row when (new.action in ('bill.done', 'bill.refunded')) execute function public.notify_from_bill_audit();

-- The duress PIN approves a bill or airtime as it does a payment (M4).
create or replace function public.send_approval_duress_begin(session_token_hash bytea, request uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
begin
  if a.kind not in ('send', 'send_second', 'withdraw', 'withdraw_second', 'card_topup', 'bill', 'bill_second',
                    'airtime') then
    raise exception 'Not a payment.' using errcode = '42501';
  end if;
  return (select d.pin_hash from public.duress_pins d where d.user_id = a.user_id);
end;
$$;

create or replace function public.send_approval_duress_result(session_token_hash bytea, request uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
  s record;
begin
  if a.kind not in ('send', 'send_second', 'withdraw', 'withdraw_second', 'card_topup', 'bill', 'bill_second',
                    'airtime')
     or not exists (select 1 from public.duress_pins d where d.user_id = a.user_id) then
    raise exception 'Not a payment.' using errcode = '42501';
  end if;
  select * into s from public.approval_session(session_token_hash);
  update public.payment_pins set failures = 0 where user_id = a.user_id;
  update public.approvals set status = 'approved', method = 'pin', decided_at = now() where id = a.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (a.user_id, a.user_id, 'approval.approved',
          jsonb_build_object('approval', a.id, 'kind', a.kind, 'method', 'pin'), s.device_id);
  insert into public.duress_alerts (user_id, device_id) values (a.user_id, s.device_id);
  insert into public.duress_modes (user_id, device_id) values (a.user_id, s.device_id)
  on conflict (user_id) do nothing;
  insert into public.duress_sessions (session_id, user_id) values (s.session_id, a.user_id)
  on conflict (session_id) do nothing;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.bill_rules_for(uuid),
  public.bill_catalogue(bytea),
  public.bill_packages(bytea, text),
  public.network_catalogue(bytea),
  public.data_bundle_list(bytea, text),
  public.bill_lookup(uuid, text, text),
  public.bill_account_check(bytea, text, text),
  public.ledger_sent_today(uuid),
  public.bill_new_token(),
  public.purchase_deliver(uuid),
  public.purchase_refund(uuid),
  public.purchases_settle_due(integer),
  public.purchase_new_reference(text, text),
  public.purchase_make(uuid, uuid, uuid, text, text, text, text, text, text, text, text, text, bigint, bigint, text,
                       uuid, uuid, text, boolean, integer),
  public.bill_pay(bytea, text, text, text, bigint, text, uuid, uuid),
  public.network_for(uuid, text),
  public.airtime_buy(bytea, text, text, text, bigint, text, uuid),
  public.purchase_state(bytea, text),
  public.purchase_save(bytea, text, text),
  public.saved_billers_mine(bytea),
  public.airtime_people(bytea),
  public.airtime_my_number(bytea),
  public.staff_bill_sim(bytea),
  public.staff_bill_sim_set(bytea, text, text, text, boolean),
  public.history_rows(uuid),
  public.history_matches(text, bigint, bigint, text, text, text, text, text, text, text, text[], text),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.wallet_activity(bytea, integer),
  public.notify_from_bill_audit(),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid)
  from public, anon, authenticated, service_role;

grant execute on function
  public.bill_catalogue(bytea),
  public.bill_packages(bytea, text),
  public.network_catalogue(bytea),
  public.data_bundle_list(bytea, text),
  public.bill_account_check(bytea, text, text),
  public.purchases_settle_due(integer),
  public.bill_pay(bytea, text, text, text, bigint, text, uuid, uuid),
  public.airtime_buy(bytea, text, text, text, bigint, text, uuid),
  public.purchase_state(bytea, text),
  public.purchase_save(bytea, text, text),
  public.saved_billers_mine(bytea),
  public.airtime_people(bytea),
  public.airtime_my_number(bytea),
  public.staff_bill_sim(bytea),
  public.staff_bill_sim_set(bytea, text, text, text, boolean),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.wallet_activity(bytea, integer),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid)
  to service_role;
