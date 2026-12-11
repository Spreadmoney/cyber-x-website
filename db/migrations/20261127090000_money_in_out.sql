-- ===========================================================================
-- M10 · Money in and out (FND 1–2, 4, 6; WDR 1–2).
--
--   Money comes in by a bank transfer to your own Cyber X account numbers
--   (FND 2) or a card top-up (FND 4), and goes out by a withdrawal to a bank
--   account in your own name (WDR). Rule 9: account numbers only for your
--   own money.
--
--   The partner bank is simulated (decision 1): Cyber X gives each verified
--   person two test account numbers, a transfer in is simulated (the team
--   page, or the phone in test mode), and withdrawals are sent at once,
--   queued while the "network" is down, or fail on cue. The real bank later
--   replaces the simulated parts named below; the ledger stays as it is.
--
--   Ledger   bank_in        partner_bank -a, wallet +a
--            card_in        card_partner -(a+f), wallet +a, fees +f
--            withdraw       wallet -(a+f), withdraw_holding +(a+f)
--            withdraw_sent  withdraw_holding -(a+f), partner_bank +a, fees +f
--            withdraw_back  withdraw_holding -(a+f), wallet +(a+f)
--   Cards    the phone turns a test card into a token (decision 2); this
--            database never sees a card number. The token says how the
--            simulated partner answers: ok, bank (the bank's own code
--            first) or decline.
--   Decisions (Ayora, 24 Nov 2026): the bank simulated in-house; test cards
--            only, no scanning yet; fees as drawn (card 0.21%, 3 free
--            withdrawals a month then ₦10 / ₦25 / ₦50); cash at an agent
--            not available yet; test cues on the phone and the team page; a
--            text code from ₦100,000.
-- ===========================================================================

alter table public.ledger_entries drop constraint ledger_entries_kind_check;
alter table public.ledger_entries add constraint ledger_entries_kind_check
  check (kind in ('test_money', 'transfer', 'send', 'send_release', 'send_undo', 'code_fee',
                  'bank_in', 'card_in', 'withdraw', 'withdraw_sent', 'withdraw_back'));

-- The partner's side of every movement (simulated until a bank is signed).
insert into public.ledger_accounts (kind, code, currency)
values ('system', 'partner_bank', 'NGN'), ('system', 'card_partner', 'NGN'), ('system', 'withdraw_holding', 'NGN');

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers, and a unit
-- test checks they agree)
-- ---------------------------------------------------------------------------

create table public.bank_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- A card top-up's fee, in hundredths of a percent (21 = 0.21%).
  card_fee_bp integer not null check (card_fee_bp between 0 and 1000),
  -- Free withdrawals each calendar month, where the person lives.
  free_withdrawals integer not null check (free_withdrawals between 0 and 100),
  -- After those: the fee for an amount from each band's start.
  withdraw_fee_from bigint[] not null,
  withdraw_fee bigint[] not null check (cardinality(withdraw_fee) = cardinality(withdraw_fee_from)),
  withdraw_min bigint not null check (withdraw_min > 0),
  -- A text code as well as Face ID or the PIN, from this amount (decision 6).
  second_check_from bigint not null check (second_check_from > 0),
  -- "We haven't received your transfer" after this long (FND 2.05b).
  wait_hours integer not null check (wait_hours between 1 and 168),
  -- The two account numbers' banks, as drawn until a bank is signed (rule 10).
  funding_banks text[] not null check (cardinality(funding_banks) between 1 and 4)
);
insert into public.bank_rules values (
  'NG', 21, 3, '{0,500001,5000001}', '{1000,2500,5000}', 10000, 10000000, 24,
  '{"Partner bank 1","Partner bank 2"}');
alter table public.bank_rules enable row level security;
revoke all on public.bank_rules from public, anon, authenticated;

create function public.bank_rules_for(person uuid)
returns public.bank_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.bank_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

-- The simulated bank's switches (decision 5). One row. "simulated" is the
-- only thing a real bank turns off; everything below it then refuses.
create table public.bank_sim (
  id boolean primary key default true check (id),
  simulated boolean not null default true,
  network_down boolean not null default false,
  -- The next withdrawal fails: before anything moves, or after (returned).
  fail_next text check (fail_next is null or fail_next in ('before', 'after')),
  updated_at timestamptz not null default now()
);
insert into public.bank_sim default values;
alter table public.bank_sim enable row level security;
revoke all on public.bank_sim from public, anon, authenticated;

-- CX-8K2M91 (transfers in, card top-ups); WX-8K2M-4471 (withdrawals).
create function public.bank_new_reference(prefix text, last4 text)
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
    for i in 1..(case when last4 is null then 6 else 4 end) loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    if last4 is not null then
      made := made || '-' || last4;
    end if;
    exit when not exists (select 1 from public.bank_references r where r.reference = made);
  end loop;
  insert into public.bank_references (reference) values (made);
  return made;
end;
$$;

create table public.bank_references (
  reference text primary key,
  made_at timestamptz not null default now()
);
alter table public.bank_references enable row level security;
revoke all on public.bank_references from public, anon, authenticated;

-- What a withdrawal costs: free while some are left this month.
create function public.withdraw_fee_for(person uuid, how_much bigint, free_left integer)
returns bigint
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  r public.bank_rules := public.bank_rules_for(person);
  charge bigint := 0;
begin
  if free_left > 0 then
    return 0;
  end if;
  for i in 1..cardinality(r.withdraw_fee_from) loop
    if how_much >= r.withdraw_fee_from[i] then
      charge := r.withdraw_fee[i];
    end if;
  end loop;
  return charge;
end;
$$;

-- What a card top-up costs (0.21%, to the kobo, halves up).
create function public.card_fee(person uuid, how_much bigint)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select round(how_much::numeric * (public.bank_rules_for(person)).card_fee_bp / 10000)::bigint
$$;

-- The start of this calendar month, where the person lives.
create function public.bank_month_starts(person uuid)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select date_trunc('month', now() at time zone r.time_zone) at time zone r.time_zone
    from public.app_state_rules_for(person) r
$$;

-- ---------------------------------------------------------------------------
-- Your account numbers (FND 2.01): yours alone, for your own money
-- ---------------------------------------------------------------------------

create table public.funding_accounts (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  slot smallint not null check (slot between 1 and 4),
  bank_name text not null check (char_length(bank_name) between 2 and 60),
  account_number text not null unique check (account_number ~ '^[0-9]{10}$'),
  opened_at timestamptz not null default now(),
  unique (owner, slot)
);
alter table public.funding_accounts enable row level security;
revoke all on public.funding_accounts from public, anon, authenticated;

-- Opens the numbers for a verified person (simulated: made up here; the real
-- bank issues them). Internal.
create function public.funding_open(person uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.bank_rules := public.bank_rules_for(person);
  number text;
begin
  for i in 1..cardinality(r.funding_banks) loop
    continue when exists (select 1 from public.funding_accounts f where f.owner = person and f.slot = i);
    loop
      number := case when i = 1 then '99' else lpad((i - 2)::text, 2, '0') end
                || lpad(floor(random() * 100000000)::bigint::text, 8, '0');
      exit when not exists (select 1 from public.funding_accounts f where f.account_number = number);
    end loop;
    insert into public.funding_accounts (owner, slot, bank_name, account_number)
    values (person, i, r.funding_banks[i], number)
    on conflict do nothing;
  end loop;
end;
$$;

-- The name an account number is in: "Cyber X / Ayora Okafor".
create function public.bank_holder_name(person uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(nullif(btrim(c.legal_name), ''), p.display_name, 'Cyber X customer')
    from public.profiles p
    left join public.identity_checks c on c.user_id = p.id
   where p.id = person
$$;

-- FND 1, 2.01, 6.01, WDR 1.01: what the money screens need.
create function public.bank_overview(session_token_hash bytea)
returns table (
  tier smallint, verified boolean, balance bigint, max_balance bigint, daily_limit bigint,
  sent_today bigint, free_left integer, cards_saved integer, payout_accounts integer,
  holder_name text, simulated boolean, network_down boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  l record;
  r public.bank_rules;
  used integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into l from public.limits_for(s.user_id);
  r := public.bank_rules_for(s.user_id);
  select count(*) into used from public.withdrawals w
   where w.owner = s.user_id and w.free and w.status <> 'returned'
     and w.created_at >= public.bank_month_starts(s.user_id);
  if l.tier >= 1 then
    perform public.funding_open(s.user_id);
  end if;
  return query
    select l.tier, l.tier >= 1,
           coalesce(public.duress_spendable(s.user_id),
                    (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id))),
           l.max_balance, l.daily_limit, public.ledger_sent_today(s.user_id),
           greatest(r.free_withdrawals - used, 0),
           (select count(*)::integer from public.cards c where c.owner = s.user_id and c.saved and c.removed_at is null),
           (select count(*)::integer from public.payout_accounts x where x.owner = s.user_id and x.removed_at is null),
           public.bank_holder_name(s.user_id),
           (select b.simulated from public.bank_sim b),
           -- WDR 1.04c: the bank transfer network is down (simulated: the team's switch).
           (select b.simulated and b.network_down from public.bank_sim b);
end;
$$;

create function public.funding_accounts_mine(session_token_hash bytea)
returns table (slot smallint, bank_name text, account_number text, holder_name text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if (select l.tier from public.limits_for(s.user_id) l) >= 1 then
    perform public.funding_open(s.user_id);
  end if;
  return query
    select f.slot, f.bank_name, f.account_number, public.bank_holder_name(s.user_id)
      from public.funding_accounts f where f.owner = s.user_id order by f.slot;
end;
$$;

-- ---------------------------------------------------------------------------
-- Transfers in (FND 2.02–2.05c)
-- ---------------------------------------------------------------------------

create table public.transfers_in (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  -- Records are kept (five years, CBN) after the person's details are gone.
  owner uuid references public.profiles (id) on delete set null,
  account_number text not null check (account_number ~ '^[0-9]{10}$'),
  bank_name text not null,
  amount bigint not null check (amount > 0),
  sender text check (sender is null or char_length(sender) <= 80),
  status text not null check (status in ('credited', 'returned')),
  -- Why it went back: balance_limit, not_verified, unavailable.
  reason text,
  entry_id bigint references public.ledger_entries (id),
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  simulated boolean not null,
  created_at timestamptz not null default now(),
  check ((status = 'credited') = (entry_id is not null))
);
create index transfers_in_owner on public.transfers_in (owner, created_at desc);
alter table public.transfers_in enable row level security;
revoke all on public.transfers_in from public, anon, authenticated;

-- "Done — I've sent it" (2.02): what 2.04 waits for.
create table public.transfer_waits (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  owner uuid not null references public.profiles (id) on delete cascade,
  account_number text not null,
  bank_name text not null,
  amount bigint not null check (amount > 0),
  arrival uuid references public.transfers_in (id) on delete set null,
  created_at timestamptz not null default now()
);
create index transfer_waits_owner on public.transfer_waits (owner, created_at desc);
alter table public.transfer_waits enable row level security;
revoke all on public.transfer_waits from public, anon, authenticated;

-- A transfer arrives at an account number: credited whole, or sent back
-- whole (2.05c). Internal: the simulated bank calls it now, the real
-- bank's notice later. credited | returned | not_found | duplicate.
create function public.bank_transfer_in(number text, how_much bigint, sender_name text, key text)
returns table (outcome text, reference text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  f public.funding_accounts%rowtype;
  done public.transfers_in%rowtype;
  wallet uuid;
  partner uuid := public.ledger_system_account('partner_bank');
  ok record;
  wait public.transfer_waits%rowtype;
  ref text;
  made bigint;
begin
  if how_much is null or how_much <= 0 or how_much > 100000000000 then
    raise exception 'A transfer needs an amount.' using errcode = '22023';
  end if;
  select * into done from public.transfers_in t where t.idem_key = key;
  if done.id is not null then
    return query select 'duplicate'::text, done.reference;
    return;
  end if;
  select * into f from public.funding_accounts x where x.account_number = btrim(number);
  if f.id is null then
    return query select 'not_found'::text, null::text;
    return;
  end if;
  wallet := public.wallet_of(f.owner);
  perform 1 from public.ledger_accounts a where a.id in (wallet, partner) order by a.id for update;
  select * into ok from public.ledger_may_move(f.owner, 'in', how_much, wallet);
  -- The oldest "I've sent it" for this amount takes this arrival's reference.
  select * into wait from public.transfer_waits w
   where w.owner = f.owner and w.amount = how_much and w.arrival is null
     and w.created_at > now() - interval '30 days'
   order by w.created_at limit 1 for update;
  ref := coalesce(wait.reference, public.bank_new_reference('CX', null));
  if ok.allowed then
    made := public.ledger_post_lines('bank_in', key, 'Bank transfer', f.owner,
                                     array[partner, wallet], array[-how_much, how_much]);
  end if;
  insert into public.transfers_in (reference, owner, account_number, bank_name, amount, sender, status,
                                   reason, entry_id, idem_key, simulated)
  values (ref, f.owner, f.account_number, f.bank_name, how_much, nullif(btrim(coalesce(sender_name, '')), ''),
          case when ok.allowed then 'credited' else 'returned' end,
          case when ok.allowed then null else ok.reason end, made, key,
          (select b.simulated from public.bank_sim b))
  returning * into done;
  if wait.id is not null then
    update public.transfer_waits set arrival = done.id where id = wait.id;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (null, f.owner, case when ok.allowed then 'bank.transfer_in' else 'bank.transfer_returned' end,
          jsonb_build_object('reference', ref, 'amount', how_much, 'entry', made, 'reason', ok.reason,
                             'bank', f.bank_name, 'last4', right(f.account_number, 4)));
  return query select done.status, ref;
end;
$$;

-- 2.03 → 2.02 → "Done — I've sent it": a wait for this amount.
create function public.transfer_wait_make(session_token_hash bytea, how_much bigint)
returns table (outcome text, reference text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  f public.funding_accounts%rowtype;
  ref text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if how_much is null or how_much <= 0 or how_much > 100000000000 then
    raise exception 'An amount is needed.' using errcode = '22023';
  end if;
  if (select l.tier from public.limits_for(s.user_id) l) < 1 then
    return query select 'not_verified'::text, null::text;
    return;
  end if;
  if (select count(*) from public.transfer_waits w
       where w.owner = s.user_id and w.created_at > now() - interval '1 day') >= 20 then
    return query select 'too_many'::text, null::text;
    return;
  end if;
  perform public.funding_open(s.user_id);
  select * into f from public.funding_accounts x where x.owner = s.user_id order by x.slot limit 1;
  ref := public.bank_new_reference('CX', null);
  insert into public.transfer_waits (reference, owner, account_number, bank_name, amount)
  values (ref, s.user_id, f.account_number, f.bank_name, how_much);
  return query select 'ok'::text, ref;
end;
$$;

-- 2.04, 2.05, 2.05b, 2.05c. status: waiting | late | credited | returned.
create function public.transfer_wait_state(session_token_hash bytea, ref text)
returns table (
  status text, amount bigint, bank_name text, account_number text, reference text, reason text,
  waited_at timestamptz, arrived_at timestamptz, balance bigint, max_balance bigint, simulated boolean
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
    select case when t.id is not null then t.status
                when w.created_at < now() - make_interval(hours => (public.bank_rules_for(s.user_id)).wait_hours)
                  then 'late' else 'waiting' end,
           w.amount, w.bank_name, w.account_number, w.reference, t.reason, w.created_at, t.created_at,
           (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id)),
           (select l.max_balance from public.limits_for(s.user_id) l),
           (select b.simulated from public.bank_sim b)
      from public.transfer_waits w
      left join public.transfers_in t on t.id = w.arrival
     where w.reference = upper(btrim(ref)) and w.owner = s.user_id;
end;
$$;

-- "Simulate the transfer (test)" on 2.04 (decision 5): only while the bank
-- is simulated.
create function public.transfer_wait_simulate(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  w public.transfer_waits%rowtype;
  result record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if not (select b.simulated from public.bank_sim b) then
    raise exception 'Only while the bank is simulated.' using errcode = '42501';
  end if;
  select * into w from public.transfer_waits x
   where x.reference = upper(btrim(ref)) and x.owner = s.user_id;
  if w.id is null then
    return 'not_found';
  end if;
  if w.arrival is not null then
    return 'done';
  end if;
  select * into result from public.bank_transfer_in(w.account_number, w.amount, 'Test transfer',
                                                    'sim:' || w.reference);
  return result.outcome;
end;
$$;

-- The team page: a transfer in to any account number (decision 5).
create function public.staff_bank_transfer_in(
  session_token_hash bytea, number text, how_much bigint, sender_name text, key text
)
returns table (outcome text, reference text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  owner uuid;
begin
  if not (select b.simulated from public.bank_sim b) then
    raise exception 'Only while the bank is simulated.' using errcode = '42501';
  end if;
  select f.owner into owner from public.funding_accounts f where f.account_number = btrim(number);
  if owner = staff then
    raise exception 'Nobody on the team sends money in to their own account.' using errcode = '42501';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, owner, 'staff.bank_transfer_in',
          jsonb_build_object('amount', how_much, 'last4', right(btrim(coalesce(number, '')), 4)));
  return query select * from public.bank_transfer_in(number, how_much, sender_name, key);
end;
$$;

-- ---------------------------------------------------------------------------
-- Cards (FND 4): tokens only, never a card number (decision 2)
-- ---------------------------------------------------------------------------

create table public.cards (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  -- The partner's token. Test tokens say how the simulated partner answers.
  token text not null unique check (token ~ '^tok_test_(ok|bank|decline)_[a-z0-9]{16}$'),
  brand text not null check (brand in ('visa', 'mastercard', 'verve')),
  last4 text not null check (last4 ~ '^[0-9]{4}$'),
  exp_month smallint not null check (exp_month between 1 and 12),
  exp_year smallint not null check (exp_year between 2000 and 2099),
  saved boolean not null,
  created_at timestamptz not null default now(),
  removed_at timestamptz
);
create index cards_owner on public.cards (owner, created_at desc);
alter table public.cards enable row level security;
revoke all on public.cards from public, anon, authenticated;

create table public.card_topups (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  owner uuid references public.profiles (id) on delete set null,
  card uuid references public.cards (id) on delete set null,
  brand text not null,
  last4 text not null,
  amount bigint not null check (amount > 0),
  fee bigint not null check (fee >= 0),
  -- bank: waiting for the bank's own code (FND 4.01).
  status text not null check (status in ('bank', 'added', 'declined', 'failed')),
  entry_id bigint references public.ledger_entries (id),
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  code_tries integer not null default 0 check (code_tries >= 0),
  device_id uuid,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  check ((status = 'added') = (entry_id is not null))
);
create index card_topups_owner on public.card_topups (owner, created_at desc);
alter table public.card_topups enable row level security;
revoke all on public.card_topups from public, anon, authenticated;

-- 4.03/4.04 "Continue": the card, as its token. saved: "Save this card".
-- ok | expired | too_many, with the card's id.
create function public.card_add(
  session_token_hash bytea, card_token text, card_brand text, card_last4 text,
  card_exp_month integer, card_exp_year integer, keep boolean
)
returns table (outcome text, card uuid)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  made uuid;
  tz text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if card_token is null or card_token !~ '^tok_test_(ok|bank|decline)_[a-z0-9]{16}$' then
    -- A real token can't be taken until a partner is connected, and a card
    -- number is never taken at all.
    raise exception 'Only a test card''s token.' using errcode = '22023';
  end if;
  tz := (public.app_state_rules_for(s.user_id)).time_zone;
  if make_date(card_exp_year, card_exp_month, 1) + interval '1 month' <= (now() at time zone tz)::date then
    return query select 'expired'::text, null::uuid;
    return;
  end if;
  if keep and (select count(*) from public.cards c where c.owner = s.user_id and c.saved and c.removed_at is null) >= 5 then
    return query select 'too_many'::text, null::uuid;
    return;
  end if;
  insert into public.cards (owner, token, brand, last4, exp_month, exp_year, saved)
  values (s.user_id, card_token, card_brand, card_last4, card_exp_month, card_exp_year, coalesce(keep, false))
  returning id into made;
  if keep then
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (s.user_id, s.user_id, 'bank.card_saved',
            jsonb_build_object('brand', card_brand, 'last4', card_last4), s.device_id);
  end if;
  return query select 'ok'::text, made;
end;
$$;

-- 4.08: saved cards. With one not saved (a one-off), by its id.
create function public.cards_mine(session_token_hash bytea, one uuid default null)
returns table (id uuid, brand text, last4 text, exp_month smallint, exp_year smallint, saved boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.id, c.brand, c.last4, c.exp_month, c.exp_year, c.saved from public.cards c
     where c.owner = s.user_id and c.removed_at is null and (c.saved or c.id = one)
     order by c.created_at desc;
end;
$$;

-- 4.08b: removed | not_found.
create function public.card_remove(session_token_hash bytea, which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  c public.cards%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  update public.cards x set removed_at = now()
   where x.id = which and x.owner = s.user_id and x.removed_at is null
  returning * into c;
  if c.id is null then
    return 'not_found';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'bank.card_removed', jsonb_build_object('brand', c.brand, 'last4', c.last4),
          s.device_id);
  return 'removed';
end;
$$;

-- Face ID, the PIN or a code, taken once, for this kind, target and amount.
create function public.bank_take_approval(
  session_id_in uuid, request uuid, wanted_kind text, target text, how_much bigint
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype;
begin
  if request is null then
    return null;
  end if;
  select * into a from public.approvals x
   where x.id = request and x.session_id = session_id_in and x.kind = wanted_kind
     and x.status = 'approved'
     and x.decided_at > now() - (select use_within from public.approval_rules())
     and x.details ->> 'target' = target and (x.details ->> 'amount')::bigint = how_much
     for update;
  if a.id is null then
    return null;
  end if;
  update public.approvals set status = 'used', used_at = now() where id = a.id;
  return a.method;
end;
$$;

-- Credits a card top-up the partner approved. Internal.
create function public.card_topup_credit(topup uuid)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  t public.card_topups%rowtype;
  wallet uuid;
  partner uuid := public.ledger_system_account('card_partner');
  fees uuid := public.ledger_system_account('fees');
  made bigint;
begin
  select * into t from public.card_topups x where x.id = topup for update;
  wallet := public.wallet_of(t.owner);
  perform 1 from public.ledger_accounts a where a.id in (wallet, partner, fees) order by a.id for update;
  made := public.ledger_post_lines('card_in', t.idem_key, initcap(t.brand) || ' •••• ' || t.last4, t.owner,
                                   array[partner, wallet, fees], array[-(t.amount + t.fee), t.amount, t.fee]);
  update public.card_topups set status = 'added', entry_id = made, done_at = now() where id = t.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (t.owner, t.owner, 'bank.card_in',
          jsonb_build_object('reference', t.reference, 'amount', t.amount, 'fee', t.fee, 'entry', made,
                             'brand', t.brand, 'last4', t.last4));
  return made;
end;
$$;

-- 4.06 Confirm, after 4.07: added | bank | declined | duplicate |
-- not_approved | not_found | expired | <money_may_move reason>.
create function public.card_topup(
  session_token_hash bytea, which uuid, how_much bigint, key text, approval uuid
)
returns table (outcome text, reference text, fee bigint, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  c public.cards%rowtype;
  done public.card_topups%rowtype;
  wallet uuid;
  ok record;
  charge bigint;
  answer text;
  ref text;
  tz text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select x.id into session_row from public.sessions x
   where x.token_hash = session_token_hash and x.ended_at is null;
  if how_much is null or how_much <= 0 or how_much > 100000000000
     or key is null or char_length(key) not between 8 and 100 then
    raise exception 'A top-up needs an amount and a key.' using errcode = '22023';
  end if;
  select * into done from public.card_topups x where x.idem_key = key;
  if done.id is not null then
    if done.owner is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference, done.fee,
                        (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id));
    return;
  end if;
  select * into c from public.cards x where x.id = which and x.owner = s.user_id and x.removed_at is null;
  if c.id is null then
    return query select 'not_found'::text, null::text, null::bigint, null::bigint;
    return;
  end if;
  tz := (public.app_state_rules_for(s.user_id)).time_zone;
  if make_date(c.exp_year, c.exp_month, 1) + interval '1 month' <= (now() at time zone tz)::date then
    return query select 'expired'::text, null::text, null::bigint, null::bigint;
    return;
  end if;
  if coalesce(public.bank_take_approval(session_row, approval, 'card_topup', c.id::text, how_much), '')
     not in ('passkey', 'pin') then
    return query select 'not_approved'::text, null::text, null::bigint, null::bigint;
    return;
  end if;
  wallet := public.wallet_of(s.user_id);
  select * into ok from public.ledger_may_move(s.user_id, 'in', how_much, wallet);
  if not ok.allowed then
    return query select ok.reason, null::text, null::bigint,
                        (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  charge := public.card_fee(s.user_id, how_much);
  -- The simulated partner answers by the test card's token.
  answer := substring(c.token from '^tok_test_([a-z]+)_');
  ref := public.bank_new_reference('CX', null);
  insert into public.card_topups (reference, owner, card, brand, last4, amount, fee, status, idem_key, device_id, done_at)
  values (ref, s.user_id, c.id, c.brand, c.last4, how_much, charge,
          case answer when 'decline' then 'declined' else 'bank' end, key, s.device_id,
          case when answer = 'decline' then now() end)
  returning * into done;
  if answer = 'decline' then
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (s.user_id, s.user_id, 'bank.card_declined',
            jsonb_build_object('reference', ref, 'amount', how_much, 'brand', c.brand, 'last4', c.last4), s.device_id);
    return query select 'declined'::text, ref, charge,
                        (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  if answer = 'ok' then
    perform public.card_topup_credit(done.id);
    return query select 'added'::text, ref, charge,
                        (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  return query select 'bank'::text, ref, charge,
                      (select a.balance from public.ledger_accounts a where a.id = wallet);
end;
$$;

-- The bank's own step (FND 4.01; simulated: the code is 123456).
-- added | wrong | failed | done | not_found | <money_may_move reason>.
create function public.card_bank_code(session_token_hash bytea, ref text, code text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  t public.card_topups%rowtype;
  ok record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into t from public.card_topups x
   where x.reference = upper(btrim(ref)) and x.owner = s.user_id for update;
  if t.id is null then
    return 'not_found';
  end if;
  if t.status <> 'bank' then
    return 'done';
  end if;
  if coalesce(code, '') <> '123456' then
    update public.card_topups set code_tries = code_tries + 1,
           status = case when code_tries + 1 >= 3 then 'failed' else status end,
           done_at = case when code_tries + 1 >= 3 then now() end
     where id = t.id;
    return case when t.code_tries + 1 >= 3 then 'failed' else 'wrong' end;
  end if;
  -- The balance may have changed while the bank asked.
  select * into ok from public.ledger_may_move(s.user_id, 'in', t.amount, public.wallet_of(s.user_id));
  if not ok.allowed then
    update public.card_topups set status = 'failed', done_at = now() where id = t.id;
    return ok.reason;
  end if;
  perform public.card_topup_credit(t.id);
  return 'added';
end;
$$;

-- The top-up's result: bank | added | declined | failed.
create function public.card_topup_state(session_token_hash bytea, ref text)
returns table (
  status text, reference text, amount bigint, fee bigint, brand text, last4 text,
  created_at timestamptz, done_at timestamptz, balance bigint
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
    select t.status, t.reference, t.amount, t.fee, t.brand, t.last4, t.created_at, t.done_at,
           coalesce(public.duress_spendable(s.user_id),
                    (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id)))
      from public.card_topups t
     where t.reference = upper(btrim(ref)) and t.owner = s.user_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Withdrawals (WDR 1–2): only to accounts in your own name
-- ---------------------------------------------------------------------------

create table public.payout_accounts (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  bank_code text not null check (bank_code ~ '^[a-z0-9]+(_[a-z0-9]+)*$'),
  bank_name text not null check (char_length(bank_name) between 2 and 60),
  account_number text not null check (account_number ~ '^[0-9]{10}$'),
  account_name text not null check (char_length(account_name) between 2 and 120),
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  removed_at timestamptz
);
create unique index payout_accounts_once on public.payout_accounts (owner, bank_code, account_number)
  where removed_at is null;
alter table public.payout_accounts enable row level security;
revoke all on public.payout_accounts from public, anon, authenticated;

-- The simulated bank: the name an account is in. A number ending 0000 is
-- someone else's; 9999 doesn't exist; 1111 is "temporarily unreachable".
-- Internal. The real bank's name check replaces it.
create function public.bank_name_enquiry(person uuid, number text)
returns table (found boolean, account_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select number !~ '9999$',
         case when number ~ '9999$' then null
              when number ~ '0000$' then 'ADEBAYO JOHNSON'
              else upper(public.bank_holder_name(person)) end
$$;

create function public.bank_unreachable(number text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select number ~ '1111$'
$$;

-- Is the bank's name the person's? Every word the bank gives is in the
-- verified name, and at least two of them.
create function public.bank_names_match(verified text, given text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  with v as (select regexp_split_to_table(upper(regexp_replace(coalesce(verified, ''), '[^A-Za-z ]', ' ', 'g')), '\s+') as w),
       g as (select regexp_split_to_table(upper(regexp_replace(coalesce(given, ''), '[^A-Za-z ]', ' ', 'g')), '\s+') as w)
  select count(*) filter (where g.w <> '') >= 2
         and bool_and(g.w = '' or g.w in (select v.w from v))
    from g
$$;

-- WDR 1.02 (new): the name check, before saving. ok | mismatch | not_found
-- | invalid, with the name the bank gives.
create function public.payout_check(session_token_hash bytea, number text)
returns table (outcome text, account_name text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  e record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if number is null or btrim(number) !~ '^[0-9]{10}$' then
    return query select 'invalid'::text, null::text;
    return;
  end if;
  select * into e from public.bank_name_enquiry(s.user_id, btrim(number));
  if not e.found then
    return query select 'not_found'::text, null::text;
    return;
  end if;
  if not public.bank_names_match(public.bank_holder_name(s.user_id), e.account_name) then
    return query select 'mismatch'::text, e.account_name;
    return;
  end if;
  return query select 'ok'::text, e.account_name;
end;
$$;

-- Saves it, checking the name again (never the phone's word for it).
-- added | already | mismatch | not_found | invalid | too_many | not_verified.
create function public.payout_add(session_token_hash bytea, code text, name text, number text)
returns table (outcome text, account uuid)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  checked record;
  made uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if (select l.tier from public.limits_for(s.user_id) l) < 1 then
    return query select 'not_verified'::text, null::uuid;
    return;
  end if;
  if code is null or code !~ '^[a-z0-9]+(_[a-z0-9]+)*$' or name is null or char_length(btrim(name)) not between 2 and 60 then
    raise exception 'A bank is needed.' using errcode = '22023';
  end if;
  select * into checked from public.payout_check(session_token_hash, number);
  if checked.outcome <> 'ok' then
    return query select checked.outcome, null::uuid;
    return;
  end if;
  select x.id into made from public.payout_accounts x
   where x.owner = s.user_id and x.bank_code = code and x.account_number = btrim(number) and x.removed_at is null;
  if made is not null then
    return query select 'already'::text, made;
    return;
  end if;
  if (select count(*) from public.payout_accounts x where x.owner = s.user_id and x.removed_at is null) >= 10 then
    return query select 'too_many'::text, null::uuid;
    return;
  end if;
  insert into public.payout_accounts (owner, bank_code, bank_name, account_number, account_name)
  values (s.user_id, code, btrim(name), btrim(number), checked.account_name)
  returning id into made;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'bank.payout_added',
          jsonb_build_object('bank', btrim(name), 'last4', right(btrim(number), 4)), s.device_id);
  return query select 'added'::text, made;
end;
$$;

-- WDR 1.02: newest used first. unreachable: 1.02b.
create function public.payout_accounts_mine(session_token_hash bytea)
returns table (
  id uuid, bank_code text, bank_name text, last4 text, account_name text, last_used_at timestamptz,
  unreachable boolean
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
    select x.id, x.bank_code, x.bank_name, right(x.account_number, 4), x.account_name, x.last_used_at,
           (select b.simulated from public.bank_sim b) and public.bank_unreachable(x.account_number)
      from public.payout_accounts x
     where x.owner = s.user_id and x.removed_at is null
     order by x.last_used_at desc nulls last, x.created_at desc;
end;
$$;

create function public.payout_remove(session_token_hash bytea, which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  x public.payout_accounts%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  update public.payout_accounts p set removed_at = now()
   where p.id = which and p.owner = s.user_id and p.removed_at is null
  returning * into x;
  if x.id is null then
    return 'not_found';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'bank.payout_removed',
          jsonb_build_object('bank', x.bank_name, 'last4', right(x.account_number, 4)), s.device_id);
  return 'removed';
end;
$$;

create table public.withdrawals (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique,
  owner uuid references public.profiles (id) on delete set null,
  payout uuid references public.payout_accounts (id) on delete set null,
  bank_name text not null,
  last4 text not null check (last4 ~ '^[0-9]{4}$'),
  account_name text not null,
  amount bigint not null check (amount > 0),
  fee bigint not null check (fee >= 0),
  -- One of this month's free withdrawals (a returned one gives it back).
  free boolean not null,
  status text not null check (status in ('sent', 'queued', 'returned')),
  hold_entry bigint not null references public.ledger_entries (id),
  done_entry bigint references public.ledger_entries (id),
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  device_id uuid,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  check ((status = 'queued') = (done_entry is null))
);
create index withdrawals_owner on public.withdrawals (owner, created_at desc);
create index withdrawals_queued on public.withdrawals (created_at) where status = 'queued';
alter table public.withdrawals enable row level security;
revoke all on public.withdrawals from public, anon, authenticated;

-- What a person has sent today also counts withdrawals (WDR 2.01 "Covers
-- transfers and withdrawals"), unless they came back.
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
  )
$$;

-- WDR 1.03–1.04: what this amount would cost, and whether it can go.
-- outcome: ok | below_minimum | insufficient | <money_may_move reason>.
create function public.withdraw_quote(session_token_hash bytea, how_much bigint)
returns table (outcome text, fee bigint, free boolean, free_left integer, available bigint, room bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  r public.bank_rules;
  o record;
  wallet uuid;
  have bigint;
  left_free integer;
  charge bigint;
  ok record;
  limits record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  r := public.bank_rules_for(s.user_id);
  select * into o from public.bank_overview(session_token_hash);
  left_free := o.free_left;
  have := o.balance;
  charge := public.withdraw_fee_for(s.user_id, coalesce(how_much, 0), left_free);
  select * into limits from public.limits_for(s.user_id);
  wallet := public.wallet_of(s.user_id);
  if how_much is null or how_much < r.withdraw_min then
    return query select 'below_minimum'::text, charge, left_free > 0, left_free, have,
                        greatest(limits.daily_limit - o.sent_today, 0);
    return;
  end if;
  select * into ok from public.ledger_may_move(s.user_id, 'out', how_much, wallet);
  if not ok.allowed then
    return query select ok.reason, charge, left_free > 0, left_free, have,
                        greatest(limits.daily_limit - o.sent_today, 0);
    return;
  end if;
  if have < how_much + charge then
    return query select 'insufficient'::text, charge, left_free > 0, left_free, have,
                        greatest(limits.daily_limit - o.sent_today, 0);
    return;
  end if;
  return query select 'ok'::text, charge, left_free > 0, left_free, have,
                      greatest(limits.daily_limit - o.sent_today, 0);
end;
$$;

-- Sends a held withdrawal on to the bank (sent), or back (returned). Internal.
create function public.withdraw_finish(which uuid, how text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  w public.withdrawals%rowtype;
  holding uuid := public.ledger_system_account('withdraw_holding');
  partner uuid := public.ledger_system_account('partner_bank');
  fees uuid := public.ledger_system_account('fees');
  wallet uuid;
  made bigint;
begin
  select * into w from public.withdrawals x where x.id = which and x.status = 'queued' for update skip locked;
  if w.id is null then
    return 'not_queued';
  end if;
  if how = 'sent' then
    perform 1 from public.ledger_accounts a where a.id in (holding, partner, fees) order by a.id for update;
    made := public.ledger_post_lines('withdraw_sent', w.idem_key || ':sent', null, w.owner,
                                     array[holding, partner, fees], array[-(w.amount + w.fee), w.amount, w.fee]);
    update public.withdrawals set status = 'sent', done_entry = made, done_at = now() where id = w.id;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (w.owner, w.owner, 'bank.withdrawn',
            jsonb_build_object('reference', w.reference, 'amount', w.amount, 'fee', w.fee, 'entry', made,
                               'bank', w.bank_name, 'last4', w.last4));
    return 'sent';
  end if;
  wallet := public.wallet_of(w.owner);
  perform 1 from public.ledger_accounts a where a.id in (holding, wallet) order by a.id for update;
  made := public.ledger_post_lines('withdraw_back', w.idem_key || ':back', null, w.owner,
                                   array[holding, wallet], array[-(w.amount + w.fee), w.amount + w.fee]);
  update public.withdrawals set status = 'returned', done_entry = made, done_at = now() where id = w.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (w.owner, w.owner, 'bank.withdraw_returned',
          jsonb_build_object('reference', w.reference, 'amount', w.amount + w.fee, 'entry', made,
                             'bank', w.bank_name, 'last4', w.last4));
  return 'returned';
end;
$$;

-- WDR 1.04 Slide, after 1.05: sent | queued | returned | unreachable |
-- duplicate | not_approved | not_found | below_minimum | insufficient |
-- <money_may_move reason>, with the reference.
create function public.withdraw_make(
  session_token_hash bytea, which uuid, how_much bigint, key text, approval uuid, second_approval uuid
)
returns table (outcome text, reference text, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  r public.bank_rules;
  x public.payout_accounts%rowtype;
  done public.withdrawals%rowtype;
  sim public.bank_sim%rowtype;
  wallet uuid;
  holding uuid := public.ledger_system_account('withdraw_holding');
  q record;
  first_method text;
  second_method text;
  made bigint;
  ref text;
  result text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select y.id into session_row from public.sessions y
   where y.token_hash = session_token_hash and y.ended_at is null;
  if how_much is null or how_much <= 0 or how_much > 100000000000
     or key is null or char_length(key) not between 8 and 100 then
    raise exception 'A withdrawal needs an amount and a key.' using errcode = '22023';
  end if;
  select * into done from public.withdrawals w where w.idem_key = key;
  if done.id is not null then
    if done.owner is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference,
                        (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id));
    return;
  end if;
  select * into x from public.payout_accounts p where p.id = which and p.owner = s.user_id and p.removed_at is null;
  if x.id is null then
    return query select 'not_found'::text, null::text, null::bigint;
    return;
  end if;
  r := public.bank_rules_for(s.user_id);
  first_method := public.bank_take_approval(session_row, approval, 'withdraw', x.id::text, how_much);
  if first_method is null or first_method not in ('passkey', 'pin') then
    return query select 'not_approved'::text, null::text, null::bigint;
    return;
  end if;
  if how_much >= r.second_check_from then
    second_method := public.bank_take_approval(session_row, second_approval, 'withdraw_second', x.id::text, how_much);
    if second_method is null or second_method = first_method or second_method not in ('code', 'passkey') then
      return query select 'not_approved'::text, null::text, null::bigint;
      return;
    end if;
  end if;
  wallet := public.wallet_of(s.user_id);
  perform 1 from public.ledger_accounts a where a.id in (wallet, holding) order by a.id for update;
  select * into q from public.withdraw_quote(session_token_hash, how_much);
  if q.outcome <> 'ok' then
    if q.outcome = 'insufficient' and public.duress_spendable(s.user_id) is not null then
      -- Held back under the duress PIN: the team is told (M4's decision).
      insert into public.audit_log (actor_id, subject_id, action, details, device_id)
      values (s.user_id, s.user_id, 'duress.payment_held',
              jsonb_build_object('amount', how_much, 'to', 'withdrawal'), s.device_id);
      insert into public.duress_alerts (user_id, device_id) values (s.user_id, s.device_id);
    end if;
    return query select q.outcome, null::text,
                        (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  select * into sim from public.bank_sim for update;
  -- The bank can't be reached: nothing leaves the wallet (1.07d).
  if (sim.simulated and (sim.fail_next = 'before' or public.bank_unreachable(x.account_number))) then
    if sim.fail_next = 'before' then
      update public.bank_sim set fail_next = null, updated_at = now();
    end if;
    return query select 'unreachable'::text, null::text,
                        (select a.balance from public.ledger_accounts a where a.id = wallet);
    return;
  end if;
  made := public.ledger_post_lines('withdraw', key, x.bank_name || ' •••• ' || right(x.account_number, 4),
                                   s.user_id, array[wallet, holding], array[-(how_much + q.fee), how_much + q.fee]);
  ref := public.bank_new_reference('WX', right(x.account_number, 4));
  insert into public.withdrawals (reference, owner, payout, bank_name, last4, account_name, amount, fee, free,
                                  status, hold_entry, idem_key, device_id)
  values (ref, s.user_id, x.id, x.bank_name, right(x.account_number, 4), x.account_name, how_much, q.fee,
          q.free, 'queued', made, key, s.device_id)
  returning * into done;
  update public.payout_accounts set last_used_at = now() where id = x.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'bank.withdraw_approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', q.fee, 'method', first_method,
                             'second', second_method), s.device_id);
  if sim.simulated and sim.network_down then
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (s.user_id, s.user_id, 'bank.withdraw_queued',
            jsonb_build_object('reference', ref, 'amount', how_much, 'bank', x.bank_name,
                               'last4', right(x.account_number, 4)));
    result := 'queued';
  elsif sim.simulated and sim.fail_next = 'after' then
    update public.bank_sim set fail_next = null, updated_at = now();
    result := public.withdraw_finish(done.id, 'returned');
  else
    result := public.withdraw_finish(done.id, 'sent');
  end if;
  return query select result, ref, (select a.balance from public.ledger_accounts a where a.id = wallet);
end;
$$;

-- WDR 1.07–1.07e: one withdrawal.
create function public.withdraw_state(session_token_hash bytea, ref text)
returns table (
  status text, reference text, amount bigint, fee bigint, free boolean, bank_name text, last4 text,
  account_name text, created_at timestamptz, done_at timestamptz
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
    select w.status, w.reference, w.amount, w.fee, w.free, w.bank_name, w.last4, w.account_name,
           w.created_at, w.done_at
      from public.withdrawals w
     where w.reference = upper(btrim(ref)) and w.owner = s.user_id;
end;
$$;

-- Sends the queue once the network is back. Internal.
create function public.withdraw_queue_run(how_many integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  due uuid;
  finished integer := 0;
begin
  if (select b.simulated and b.network_down from public.bank_sim b) then
    return 0;
  end if;
  for due in
    select w.id from public.withdrawals w where w.status = 'queued'
     order by w.created_at limit greatest(1, least(coalesce(how_many, 50), 500))
  loop
    if public.withdraw_finish(due, 'sent') = 'sent' then
      finished := finished + 1;
    end if;
  end loop;
  return finished;
end;
$$;

-- The team page's switches (decision 5).
create function public.staff_bank_sim(session_token_hash bytea)
returns table (simulated boolean, network_down boolean, fail_next text, queued integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select b.simulated, b.network_down, b.fail_next,
           (select count(*)::integer from public.withdrawals w where w.status = 'queued')
      from public.bank_sim b;
end;
$$;

-- Returns how many queued withdrawals were sent (the network coming back).
create function public.staff_bank_sim_set(session_token_hash bytea, down boolean, fail text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  if not (select b.simulated from public.bank_sim b) then
    raise exception 'Only while the bank is simulated.' using errcode = '42501';
  end if;
  if fail is not null and fail not in ('before', 'after') then
    raise exception 'before, after or nothing.' using errcode = '22023';
  end if;
  update public.bank_sim set network_down = coalesce(down, network_down), fail_next = fail, updated_at = now();
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, staff, 'staff.bank_sim', jsonb_build_object('network_down', down, 'fail_next', fail));
  return public.withdraw_queue_run(500);
end;
$$;

-- ---------------------------------------------------------------------------
-- History (M14), Home's recent activity (M4)
-- ---------------------------------------------------------------------------

-- kind: sent | received | test_money | transfer | code_fee | added | withdrawn
-- for_kind: … | bank | card | withdraw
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
$$;

-- kinds: any of sent, received, obligations, added, withdrawn, other.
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
     or (h_kind = 'added' and position(wanted in 'add money') > 0) then
    return true;
  end if;
  -- An amount: "25,000", "25000" or "₦25,000.00".
  if digits ~ '^[0-9]+(\.[0-9]{1,2})?$' and wanted ~ '^[^a-z]*$' then
    minor := round(digits::numeric * 100)::bigint;
    return abs(h_amount) = minor or abs(h_amount) + h_fee = minor;
  end if;
  return false;
end;
$$;

-- The totals count money that came in and went out, the new kinds too.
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
                             else 0 end), 0)::bigint
      from public.history_rows(s.user_id) h
      left join public.profiles p on p.id = h.other
     where (from_at is null or h.at >= from_at)
       and (until_at is null or h.at < until_at)
       and (shown is null or abs(h.amount) + h.fee <= shown)
       and public.history_matches(h.kind, h.amount, h.fee, h.memo, h.key, h.for_kind, h.for_ref, p.display_name, p.alias, coalesce(direction, 'all'), kinds, q);
end;
$$;

-- Home's recent activity: the new kinds, with what they were for.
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
           case when e.kind in ('transfer', 'send', 'send_release', 'code_fee', 'bank_in', 'card_in', 'withdraw')
                  then e.memo
                when e.kind = 'withdraw_back' then wb.bank_name || ' •••• ' || wb.last4 end,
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
     where mine.account_id = wallet
       and e.kind <> 'send_undo'
       and not (e.kind = 'send' and sh.status in ('undone', 'refused', 'declined'))
       and (shown is null or abs(mine.amount) <= shown)
     order by mine.id desc
     limit how_many;
end;
$$;

-- ---------------------------------------------------------------------------
-- Alerts (M5)
-- ---------------------------------------------------------------------------

create function public.notify_from_bank_audit()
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
  facts := jsonb_build_object('amount', d -> 'amount', 'reference', d ->> 'reference',
                              'bank', d ->> 'bank', 'last4', d ->> 'last4');
  case new.action
    when 'bank.transfer_in' then
      perform public.notify(owner, 'money_in', 'bank_in', facts);
    when 'bank.transfer_returned' then
      perform public.notify(owner, 'money_in', 'bank_in_returned', facts || jsonb_build_object('why', d ->> 'reason'));
    when 'bank.card_in' then
      perform public.notify(owner, 'money_in', 'card_in',
                            facts || jsonb_build_object('brand', d ->> 'brand', 'fee', d -> 'fee'));
    when 'bank.withdrawn' then
      perform public.notify(owner, 'money_out', 'withdrawn', facts || jsonb_build_object('fee', d -> 'fee'));
    when 'bank.withdraw_queued' then
      perform public.notify(owner, 'money_out', 'withdraw_queued', facts);
    when 'bank.withdraw_returned' then
      perform public.notify(owner, 'money_in', 'withdraw_returned', facts);
    else
      null;
  end case;
  return null;
end;
$$;

create trigger audit_log_notify_bank after insert on public.audit_log
  for each row when (new.action like 'bank.%') execute function public.notify_from_bank_audit();

-- The duress PIN approves a withdrawal or a top-up as it does a payment
-- (M4): nothing says which PIN it was, and only the small balance can leave.
create or replace function public.send_approval_duress_begin(session_token_hash bytea, request uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
begin
  if a.kind not in ('send', 'send_second', 'withdraw', 'withdraw_second', 'card_topup') then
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
  if a.kind not in ('send', 'send_second', 'withdraw', 'withdraw_second', 'card_topup')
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
  public.bank_rules_for(uuid),
  public.bank_new_reference(text, text),
  public.withdraw_fee_for(uuid, bigint, integer),
  public.card_fee(uuid, bigint),
  public.bank_month_starts(uuid),
  public.funding_open(uuid),
  public.bank_holder_name(uuid),
  public.bank_overview(bytea),
  public.funding_accounts_mine(bytea),
  public.bank_transfer_in(text, bigint, text, text),
  public.transfer_wait_make(bytea, bigint),
  public.transfer_wait_state(bytea, text),
  public.transfer_wait_simulate(bytea, text),
  public.staff_bank_transfer_in(bytea, text, bigint, text, text),
  public.card_add(bytea, text, text, text, integer, integer, boolean),
  public.cards_mine(bytea, uuid),
  public.card_remove(bytea, uuid),
  public.bank_take_approval(uuid, uuid, text, text, bigint),
  public.card_topup_credit(uuid),
  public.card_topup(bytea, uuid, bigint, text, uuid),
  public.card_bank_code(bytea, text, text),
  public.card_topup_state(bytea, text),
  public.bank_name_enquiry(uuid, text),
  public.bank_unreachable(text),
  public.bank_names_match(text, text),
  public.payout_check(bytea, text),
  public.payout_add(bytea, text, text, text),
  public.payout_accounts_mine(bytea),
  public.payout_remove(bytea, uuid),
  public.ledger_sent_today(uuid),
  public.withdraw_quote(bytea, bigint),
  public.withdraw_finish(uuid, text),
  public.withdraw_make(bytea, uuid, bigint, text, uuid, uuid),
  public.withdraw_state(bytea, text),
  public.withdraw_queue_run(integer),
  public.staff_bank_sim(bytea),
  public.staff_bank_sim_set(bytea, boolean, text),
  public.history_rows(uuid),
  public.history_matches(text, bigint, bigint, text, text, text, text, text, text, text, text[], text),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.wallet_activity(bytea, integer),
  public.notify_from_bank_audit(),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid)
  from public, anon, authenticated, service_role;

grant execute on function
  public.bank_overview(bytea),
  public.funding_accounts_mine(bytea),
  public.transfer_wait_make(bytea, bigint),
  public.transfer_wait_state(bytea, text),
  public.transfer_wait_simulate(bytea, text),
  public.staff_bank_transfer_in(bytea, text, bigint, text, text),
  public.card_add(bytea, text, text, text, integer, integer, boolean),
  public.cards_mine(bytea, uuid),
  public.card_remove(bytea, uuid),
  public.card_topup(bytea, uuid, bigint, text, uuid),
  public.card_bank_code(bytea, text, text),
  public.card_topup_state(bytea, text),
  public.payout_check(bytea, text),
  public.payout_add(bytea, text, text, text),
  public.payout_accounts_mine(bytea),
  public.payout_remove(bytea, uuid),
  public.withdraw_quote(bytea, bigint),
  public.withdraw_make(bytea, uuid, bigint, text, uuid, uuid),
  public.withdraw_state(bytea, text),
  public.withdraw_queue_run(integer),
  public.staff_bank_sim(bytea),
  public.staff_bank_sim_set(bytea, boolean, text),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.wallet_activity(bytea, integer),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid)
  to service_role;
