-- ===========================================================================
-- M4 Ledger, wallet and Home, part 1: the ledger
--
-- Double entry. Every movement of money is one entry with lines that add up
-- to zero; nothing is ever changed or deleted (a mistake is put right by
-- another entry). Amounts are whole minor units (kobo).
--
--   Wallets     one per individual and currency, opened with the account.
--               An individual is always the root (Ayora, 18 Nov): every
--               wallet belongs to an individual's Cyber X ID. A business
--               (version 2) will be formed by an individual and its wallet
--               will name that founder; until then only individual wallets
--               can be opened.
--   System      Cyber X's own accounts: test money now; partner banks, fees
--               and holding accounts later. They may go below zero (test
--               money is "issued" from one).
--   Balances    kept on each account in the same transaction as its lines;
--               a wallet never goes below zero.
--   Moving      money_send locks both wallets in one order (no deadlocks),
--               then checks the balance, money_may_move both ways and a
--               duplicate key; two payments at the same instant can't both
--               spend the same money.
--   Adding up   ledger_check proves every entry adds to zero, every balance
--               equals its lines, and the whole ledger adds to zero. A daily
--               job records the answer for the team page.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- Currency per country (rule 7)
-- ---------------------------------------------------------------------------

create table public.ledger_currencies (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  currency text not null check (currency ~ '^[A-Z]{3}$')
);
alter table public.ledger_currencies enable row level security;
revoke all on public.ledger_currencies from public, anon, authenticated;
insert into public.ledger_currencies values ('NG', 'NGN');

-- Ledger switches. Test money is only possible while test_money is on; it
-- is switched off before real money (M10).
create table public.ledger_settings (
  id boolean primary key default true check (id),
  test_money boolean not null default true,
  -- The most test money added at one time (minor units): ₦1,000,000.
  test_money_max bigint not null default 100000000 check (test_money_max > 0)
);
alter table public.ledger_settings enable row level security;
revoke all on public.ledger_settings from public, anon, authenticated;
insert into public.ledger_settings default values;

-- ---------------------------------------------------------------------------
-- Accounts
-- ---------------------------------------------------------------------------

create table public.ledger_accounts (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('wallet', 'system')),
  -- A wallet's individual (their Cyber X ID). Kept for the records' life;
  -- emptied only when the person's records are finally deleted.
  owner uuid references public.profiles (id) on delete set null,
  -- A system account's name, such as 'test_money'.
  code text unique check (code is null or code ~ '^[a-z]+(_[a-z]+)*$'),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  balance bigint not null default 0,
  opened_at timestamptz not null default now(),
  check ((kind = 'system') = (code is not null)),
  check (kind = 'system' or balance >= 0)
);
create unique index ledger_one_wallet on public.ledger_accounts (owner, currency) where kind = 'wallet';
alter table public.ledger_accounts enable row level security;
revoke all on public.ledger_accounts from public, anon, authenticated;
comment on table public.ledger_accounts is
  'Wallets (one per individual and currency) and Cyber X''s own accounts. Server only.';

-- A wallet must trace back to an individual when it is opened.
create function public.ledger_wallet_has_owner()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.kind = 'wallet' and new.owner is null then
    raise exception 'A wallet belongs to an individual.' using errcode = '23502';
  end if;
  return new;
end;
$$;
create trigger ledger_wallet_has_owner before insert on public.ledger_accounts
  for each row execute function public.ledger_wallet_has_owner();

insert into public.ledger_accounts (kind, code, currency) values ('system', 'test_money', 'NGN');

-- ---------------------------------------------------------------------------
-- Entries and lines (append-only)
-- ---------------------------------------------------------------------------

create table public.ledger_entries (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('test_money', 'transfer')),
  -- The same key twice is the same movement (a retried request).
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  memo text check (memo is null or char_length(memo) <= 140),
  -- Who made it happen: the payer, or the staff member for test money. A
  -- record, like the audit log's: no link, so nothing ever rewrites it.
  actor uuid,
  created_at timestamptz not null default now()
);

create table public.ledger_lines (
  id bigint generated always as identity primary key,
  entry_id bigint not null references public.ledger_entries (id),
  account_id uuid not null references public.ledger_accounts (id),
  amount bigint not null check (amount <> 0),
  created_at timestamptz not null default now()
);
create index ledger_lines_account on public.ledger_lines (account_id, id desc);
create index ledger_lines_entry on public.ledger_lines (entry_id);

alter table public.ledger_entries enable row level security;
alter table public.ledger_lines enable row level security;
revoke all on public.ledger_entries, public.ledger_lines from public, anon, authenticated;
comment on table public.ledger_entries is 'One movement of money. Append-only. Server only.';
comment on table public.ledger_lines is 'The sides of each movement; they add up to zero. Append-only. Server only.';

create function public.ledger_is_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'The ledger is never changed: put a mistake right with another entry.'
    using errcode = '42501';
end;
$$;
create trigger ledger_entries_append_only before update or delete on public.ledger_entries
  for each row execute function public.ledger_is_append_only();
create trigger ledger_lines_append_only before update or delete on public.ledger_lines
  for each row execute function public.ledger_is_append_only();
create trigger ledger_entries_no_truncate before truncate on public.ledger_entries
  for each statement execute function public.ledger_is_append_only();
create trigger ledger_lines_no_truncate before truncate on public.ledger_lines
  for each statement execute function public.ledger_is_append_only();

-- At the end of every transaction, each entry it touched adds up to zero.
create function public.ledger_entry_balances()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (select coalesce(sum(l.amount), 0) from public.ledger_lines l where l.entry_id = new.entry_id) <> 0 then
    raise exception 'A ledger entry must add up to zero.' using errcode = '23514';
  end if;
  return null;
end;
$$;
create constraint trigger ledger_entry_balances after insert on public.ledger_lines
  deferrable initially deferred
  for each row execute function public.ledger_entry_balances();

-- ---------------------------------------------------------------------------
-- Wallets
-- ---------------------------------------------------------------------------

-- The individual's wallet in their country's currency, opened if need be.
create function public.wallet_of(person uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  found uuid;
  money text;
begin
  select c.currency into money from public.profiles p
    join public.ledger_currencies c on c.country_code = p.country_code
   where p.id = person;
  if money is null then
    raise exception 'There is no such individual.' using errcode = '22023';
  end if;
  select a.id into found from public.ledger_accounts a
   where a.owner = person and a.kind = 'wallet' and a.currency = money;
  if found is null then
    insert into public.ledger_accounts (kind, owner, currency) values ('wallet', person, money)
    on conflict do nothing
    returning id into found;
    if found is null then
      select a.id into found from public.ledger_accounts a
       where a.owner = person and a.kind = 'wallet' and a.currency = money;
    end if;
  end if;
  return found;
end;
$$;

-- Every new individual gets their wallet with their profile.
create function public.ledger_open_wallet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.wallet_of(new.id);
  return new;
end;
$$;
create trigger profiles_open_wallet after insert on public.profiles
  for each row execute function public.ledger_open_wallet();

-- Everyone who already has an account.
do $$
declare
  person uuid;
begin
  for person in select p.id from public.profiles p loop
    perform public.wallet_of(person);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Moving money
-- ---------------------------------------------------------------------------

-- Posts one movement between two accounts that the caller has already
-- locked. Internal: never granted to anyone.
create function public.ledger_post(
  from_account uuid, to_account uuid, how_much bigint, entry_kind text, key text, note text, by_whom uuid
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  entry bigint;
begin
  if how_much is null or how_much <= 0 then
    raise exception 'An amount must be more than zero.' using errcode = '22023';
  end if;
  if from_account = to_account then
    raise exception 'Money can''t move to the same account.' using errcode = '22023';
  end if;
  insert into public.ledger_entries (kind, idem_key, memo, actor)
  values (entry_kind, key, nullif(btrim(coalesce(note, '')), ''), by_whom)
  returning id into entry;
  insert into public.ledger_lines (entry_id, account_id, amount)
  values (entry, from_account, -how_much), (entry, to_account, how_much);
  update public.ledger_accounts set balance = balance - how_much where id = from_account;
  update public.ledger_accounts set balance = balance + how_much where id = to_account;
  return entry;
end;
$$;

-- What a wallet has moved, in and out, since a moment (the first-day cap).
create function public.ledger_moved_since(account uuid, since timestamptz)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(abs(l.amount)), 0)::bigint from public.ledger_lines l
   where l.account_id = account and l.created_at >= since
$$;

-- What a wallet has sent today (the daily limit), where its owner lives.
create function public.ledger_sent_today(person uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(-l.amount), 0)::bigint
    from public.ledger_lines l
    join public.ledger_entries e on e.id = l.entry_id and e.kind = 'transfer'
    join public.ledger_accounts a on a.id = l.account_id and a.kind = 'wallet' and a.owner = person
   where l.amount < 0 and l.created_at >= (select d.starts from public.essentials_day(person) d)
$$;

-- The check money_may_move needs for a wallet, for an amount.
create function public.ledger_may_move(person uuid, direction text, how_much bigint, account uuid)
returns table (allowed boolean, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  l record;
  moved bigint := 0;
  have bigint;
begin
  select a.balance into have from public.ledger_accounts a where a.id = account;
  select * into l from public.limits_for(person);
  if l.cap_until is not null then
    -- The cap runs for its hours up to cap_until.
    moved := public.ledger_moved_since(
      account, l.cap_until - make_interval(hours => (
        select c.hours from public.first_day_caps c
          join public.profiles p on p.country_code = c.country_code where p.id = person)));
  end if;
  return query select * from public.money_may_move(
    person, direction, how_much,
    case when direction = 'out' then public.ledger_sent_today(person) else 0 end,
    have, moved);
end;
$$;

-- Send money from one individual's wallet to another's (M6 puts a screen on
-- it). sent | duplicate | insufficient | same_person | <a money_may_move
-- reason>, with the entry and the payer's balance after.
create function public.money_send(payer uuid, payee uuid, how_much bigint, key text, note text)
returns table (outcome text, entry bigint, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  from_wallet uuid := public.wallet_of(payer);
  to_wallet uuid := public.wallet_of(payee);
  done record;
  check_out record;
  check_in record;
  have bigint;
  made bigint;
begin
  if payer = payee then
    return query select 'same_person'::text, null::bigint, null::bigint;
    return;
  end if;
  if how_much is null or how_much <= 0 or key is null or char_length(key) not between 8 and 120 then
    raise exception 'A payment needs an amount and a key.' using errcode = '22023';
  end if;
  -- Both wallets, always in the same order, so two payments can't deadlock;
  -- from here no other payment can touch either until this one ends.
  perform 1 from public.ledger_accounts a
   where a.id in (from_wallet, to_wallet) order by a.id for update;
  select e.id, e.kind into done from public.ledger_entries e where e.idem_key = key;
  if done.id is not null then
    return query select 'duplicate'::text, done.id,
                        (select a.balance from public.ledger_accounts a where a.id = from_wallet);
    return;
  end if;
  select a.balance into have from public.ledger_accounts a where a.id = from_wallet;
  select * into check_out from public.ledger_may_move(payer, 'out', how_much, from_wallet);
  if not check_out.allowed then
    return query select check_out.reason, null::bigint, have;
    return;
  end if;
  select * into check_in from public.ledger_may_move(payee, 'in', how_much, to_wallet);
  if not check_in.allowed then
    return query select 'payee_' || check_in.reason, null::bigint, have;
    return;
  end if;
  if have < how_much then
    return query select 'insufficient'::text, null::bigint, have;
    return;
  end if;
  made := public.ledger_post(from_wallet, to_wallet, how_much, 'transfer', key, note, payer);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (payer, payer, 'money.sent', jsonb_build_object('entry', made, 'amount', how_much, 'to', payee)),
         (payer, payee, 'money.received', jsonb_build_object('entry', made, 'amount', how_much, 'from', payer));
  return query select 'sent'::text, made, have - how_much;
end;
$$;

-- ---------------------------------------------------------------------------
-- Adding up
-- ---------------------------------------------------------------------------

-- Every way the ledger could fail to add up; empty when it does.
create function public.ledger_check()
returns table (problem text, detail text)
language sql
stable
security definer
set search_path = ''
as $$
  select 'entry_not_zero', e.entry_id::text
    from (select l.entry_id, sum(l.amount) s from public.ledger_lines l group by l.entry_id) e
   where e.s <> 0
  union all
  select 'balance_not_lines', a.id::text
    from public.ledger_accounts a
   where a.balance <> coalesce((select sum(l.amount) from public.ledger_lines l where l.account_id = a.id), 0)
  union all
  select 'ledger_not_zero', s::text
    from (select coalesce(sum(l.amount), 0) s from public.ledger_lines l) t
   where s <> 0
  union all
  select 'wallet_below_zero', a.id::text
    from public.ledger_accounts a where a.kind = 'wallet' and a.balance < 0
$$;

-- The daily job's answers, for the team page.
create table public.ledger_checks (
  id bigint generated always as identity primary key,
  ran_at timestamptz not null default now(),
  problems integer not null check (problems >= 0),
  details jsonb not null default '[]'::jsonb
);
alter table public.ledger_checks enable row level security;
revoke all on public.ledger_checks from public, anon, authenticated;

create function public.ledger_check_run()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  found jsonb;
  n integer;
begin
  select coalesce(jsonb_agg(jsonb_build_object('problem', c.problem, 'detail', c.detail)), '[]'::jsonb), count(*)
    into found, n from public.ledger_check() c;
  insert into public.ledger_checks (problems, details) values (n, found);
  return n;
end;
$$;

-- ---------------------------------------------------------------------------
-- Closing (M15 8.02) is refused while money is in the wallet
-- ---------------------------------------------------------------------------

create or replace function public.account_close_blockers(owner uuid)
returns table (blocker text, detail text)
language sql
stable
security definer
set search_path = ''
as $$
  select 'Money in your balance'::text, 'Move it to another account first.'::text
    from public.ledger_accounts a
   where a.owner = account_close_blockers.owner and a.kind = 'wallet' and a.balance > 0
   limit 1
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.ledger_wallet_has_owner(),
  public.ledger_is_append_only(),
  public.ledger_entry_balances(),
  public.wallet_of(uuid),
  public.ledger_open_wallet(),
  public.ledger_post(uuid, uuid, bigint, text, text, text, uuid),
  public.ledger_moved_since(uuid, timestamptz),
  public.ledger_sent_today(uuid),
  public.ledger_may_move(uuid, text, bigint, uuid),
  public.money_send(uuid, uuid, bigint, text, text),
  public.ledger_check(),
  public.ledger_check_run(),
  public.account_close_blockers(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.ledger_check_run() to service_role;
