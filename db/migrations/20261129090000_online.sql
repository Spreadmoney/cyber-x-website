-- ===========================================================================
-- M12 · Online payments (ONL 1, ONL 2).
--
--   A payment number is a card number for one merchant only. One-off: works
--   once, then closes itself (unused, it expires). Recurring: stays open
--   until it's stopped, with an optional monthly spend cap. A renewal that's
--   declined is tried again (days 3, 8 and 15 after the first decline); the
--   fourth decline lapses the number, and Reactivate tries again.
--
--   The card partner is simulated (decision 1): the numbers are Cyber X's
--   test numbers, and merchant charges come from the team page or the
--   phone's "Simulate a charge (test)" link. A real issuer replaces
--   online_number_create's number and online_charge's caller.
--
--   Ledger   online_charge   wallet -a, online_partner +a   (one entry a charge)
--   Decisions (Ayora, 24 Nov 2026): simulated partner; the 50 approved
--   merchants by name, no logos; naira only; free.
-- ===========================================================================

alter table public.ledger_entries drop constraint ledger_entries_kind_check;
alter table public.ledger_entries add constraint ledger_entries_kind_check
  check (kind in ('test_money', 'transfer', 'send', 'send_release', 'send_undo', 'code_fee',
                  'bank_in', 'card_in', 'withdraw', 'withdraw_sent', 'withdraw_back',
                  'bill', 'bill_done', 'bill_back', 'online_charge'));

insert into public.ledger_accounts (kind, code, currency) values ('system', 'online_partner', 'NGN');

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers)
-- ---------------------------------------------------------------------------

create table public.online_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- An unused one-off number expires after this many days (ONL 2.01e).
  one_off_days integer not null check (one_off_days between 1 and 365),
  -- Days between a declined renewal's attempts (ONL 2.01b: 12, 15, 20, 27 Sep).
  retry_gaps integer[] not null,
  -- Numbers a person can have open at once.
  most_numbers integer not null check (most_numbers between 1 and 100)
);
insert into public.online_rules values ('NG', 30, '{3,5,7}', 20);
alter table public.online_rules enable row level security;
revoke all on public.online_rules from public, anon, authenticated;

create function public.online_rules_for(person uuid)
returns public.online_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.online_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

-- Today where the person lives.
create function public.online_today(person uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (now() at time zone r.time_zone)::date from public.app_state_rules_for(person) r
$$;

-- ---------------------------------------------------------------------------
-- The 50 merchants (decision 2; approved 11 Nov 2026)
-- ---------------------------------------------------------------------------

create table public.merchants (
  code text primary key check (code ~ '^[a-z0-9]+(_[a-z0-9]+)*$'),
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  name text not null,
  short text not null check (char_length(short) between 1 and 3),
  category text not null check (category in ('streaming', 'apps', 'shopping', 'travel', 'work', 'ads')),
  -- ONL 1.02's first six.
  featured smallint check (featured between 1 and 6),
  position integer not null
);
alter table public.merchants enable row level security;
revoke all on public.merchants from public, anon, authenticated;

insert into public.merchants (code, country_code, name, short, category, featured, position) values
  ('netflix', 'NG', 'Netflix', 'NF', 'streaming', 1, 1),
  ('spotify', 'NG', 'Spotify', 'SP', 'streaming', 2, 2),
  ('youtube', 'NG', 'YouTube', 'YT', 'streaming', 5, 3),
  ('apple_music', 'NG', 'Apple Music', 'AU', 'streaming', null, 4),
  ('prime_video', 'NG', 'Amazon Prime Video', 'PV', 'streaming', null, 5),
  ('showmax', 'NG', 'Showmax', 'SM', 'streaming', null, 6),
  ('audiomack', 'NG', 'Audiomack', 'AK', 'streaming', null, 7),
  ('boomplay', 'NG', 'Boomplay', 'BP', 'streaming', null, 8),
  ('deezer', 'NG', 'Deezer', 'DZ', 'streaming', null, 9),
  ('apple_tv', 'NG', 'Apple TV+', 'TV', 'streaming', null, 10),
  ('apple', 'NG', 'Apple', 'AP', 'apps', 4, 11),
  ('google', 'NG', 'Google', 'GO', 'apps', null, 12),
  ('microsoft', 'NG', 'Microsoft', 'MS', 'apps', 6, 13),
  ('dropbox', 'NG', 'Dropbox', 'DB', 'apps', null, 14),
  ('canva', 'NG', 'Canva', 'CA', 'apps', null, 15),
  ('notion', 'NG', 'Notion', 'NO', 'apps', null, 16),
  ('grammarly', 'NG', 'Grammarly', 'GR', 'apps', null, 17),
  ('adobe', 'NG', 'Adobe', 'AD', 'apps', null, 18),
  ('chatgpt', 'NG', 'ChatGPT', 'CG', 'apps', null, 19),
  ('claude', 'NG', 'Claude', 'CL', 'apps', null, 20),
  ('zoom', 'NG', 'Zoom', 'ZM', 'apps', null, 21),
  ('amazon', 'NG', 'Amazon', 'AM', 'shopping', 3, 22),
  ('aliexpress', 'NG', 'AliExpress', 'AE', 'shopping', null, 23),
  ('alibaba', 'NG', 'Alibaba', 'AB', 'shopping', null, 24),
  ('temu', 'NG', 'Temu', 'TE', 'shopping', null, 25),
  ('shein', 'NG', 'Shein', 'SH', 'shopping', null, 26),
  ('ebay', 'NG', 'eBay', 'EB', 'shopping', null, 27),
  ('etsy', 'NG', 'Etsy', 'ET', 'shopping', null, 28),
  ('asos', 'NG', 'ASOS', 'AS', 'shopping', null, 29),
  ('jumia', 'NG', 'Jumia', 'JU', 'shopping', null, 30),
  ('konga', 'NG', 'Konga', 'KO', 'shopping', null, 31),
  ('uber', 'NG', 'Uber', 'UB', 'travel', null, 32),
  ('bolt', 'NG', 'Bolt', 'BO', 'travel', null, 33),
  ('airbnb', 'NG', 'Airbnb', 'AI', 'travel', null, 34),
  ('booking', 'NG', 'Booking.com', 'BK', 'travel', null, 35),
  ('air_peace', 'NG', 'Air Peace', 'AR', 'travel', null, 36),
  ('upwork', 'NG', 'Upwork', 'UP', 'work', null, 37),
  ('fiverr', 'NG', 'Fiverr', 'FV', 'work', null, 38),
  ('linkedin', 'NG', 'LinkedIn Premium', 'LI', 'work', null, 39),
  ('coursera', 'NG', 'Coursera', 'CO', 'work', null, 40),
  ('udemy', 'NG', 'Udemy', 'UD', 'work', null, 41),
  ('skillshare', 'NG', 'Skillshare', 'SK', 'work', null, 42),
  ('duolingo', 'NG', 'Duolingo', 'DU', 'work', null, 43),
  ('meta_ads', 'NG', 'Meta ads', 'MA', 'ads', null, 44),
  ('google_ads', 'NG', 'Google Ads', 'GA', 'ads', null, 45),
  ('tiktok_ads', 'NG', 'TikTok ads', 'TT', 'ads', null, 46),
  ('x_premium', 'NG', 'X Premium', 'XP', 'ads', null, 47),
  ('namecheap', 'NG', 'Namecheap', 'NC', 'ads', null, 48),
  ('godaddy', 'NG', 'GoDaddy', 'GD', 'ads', null, 49),
  ('shopify', 'NG', 'Shopify', 'SP', 'ads', null, 50);

-- The simulated partner's switch (decision 1): the next number can't be made.
create table public.online_sim (
  id boolean primary key default true check (id),
  simulated boolean not null default true,
  fail_next_create boolean not null default false,
  updated_at timestamptz not null default now()
);
insert into public.online_sim default values;
alter table public.online_sim enable row level security;
revoke all on public.online_sim from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Payment numbers and their charges
-- ---------------------------------------------------------------------------

create table public.payment_numbers (
  id uuid primary key default gen_random_uuid(),
  owner uuid references public.profiles (id) on delete set null,
  merchant text not null references public.merchants (code),
  kind text not null check (kind in ('one_off', 'recurring')),
  status text not null default 'active'
    check (status in ('active', 'at_risk', 'lapsed', 'used', 'stopped', 'expired')),
  -- Simulated: Cyber X's test number. A real issuer keeps the number and
  -- Cyber X keeps only the last 4.
  number text not null unique check (number ~ '^[0-9]{16}$'),
  last4 text not null check (last4 ~ '^[0-9]{4}$'),
  -- Recurring: the most a month (null: no cap). One-off: the most it can
  -- charge (null: no limit).
  cap bigint check (cap is null or cap > 0),
  -- A cap changed takes effect next month (ONL 2.03).
  next_cap bigint check (next_cap is null or next_cap > 0),
  next_cap_set boolean not null default false,
  next_cap_from date,
  expires_on date,
  -- A declined renewal: what it was, how many tries, and when next.
  failed_charge bigint,
  attempts integer not null default 0 check (attempts between 0 and 10),
  first_failed_on date,
  retry_on date,
  -- The merchant's usual renewal, and when it's due next.
  each_charge bigint,
  next_charge_on date,
  created_session uuid,
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  created_at timestamptz not null default now(),
  last_charged_at timestamptz,
  used_at timestamptz,
  stopped_at timestamptz,
  suspended_at timestamptz,
  check ((kind = 'one_off') = (expires_on is not null)),
  check (not next_cap_set or next_cap_from is not null)
);
create index payment_numbers_owner on public.payment_numbers (owner, created_at desc);
create index payment_numbers_retry on public.payment_numbers (retry_on) where status = 'at_risk';
alter table public.payment_numbers enable row level security;
revoke all on public.payment_numbers from public, anon, authenticated;

create table public.online_charges (
  id uuid primary key default gen_random_uuid(),
  -- CX-ONL-5T2W77
  reference text not null unique,
  number_id uuid not null references public.payment_numbers (id) on delete cascade,
  owner uuid references public.profiles (id) on delete set null,
  amount bigint not null check (amount > 0),
  -- A renewal is tried again if it's declined; a one-time charge isn't.
  renewal boolean not null,
  outcome text not null check (outcome in ('paid', 'declined')),
  -- over_cap | insufficient | stopped | lapsed | used | expired | <money_may_move reason>
  reason text,
  attempt integer not null default 0,
  entry bigint references public.ledger_entries (id),
  idem_key text not null unique check (char_length(idem_key) between 8 and 160),
  created_at timestamptz not null default now(),
  check ((outcome = 'paid') = (entry is not null)),
  check ((outcome = 'declined') = (reason is not null))
);
create index online_charges_number on public.online_charges (number_id, created_at desc);
create index online_charges_owner on public.online_charges (owner, created_at desc);
alter table public.online_charges enable row level security;
revoke all on public.online_charges from public, anon, authenticated;

-- A 16-digit test number on Cyber X's test range (5399 44…), Luhn-valid.
create function public.online_new_number()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  body text;
  total integer;
  digit integer;
  made text;
begin
  loop
    body := '539944' || lpad(floor(random() * 1000000000)::bigint::text, 9, '0');
    total := 0;
    for i in 1..15 loop
      digit := substr(body, 16 - i, 1)::integer;
      if i % 2 = 1 then
        digit := digit * 2;
        if digit > 9 then
          digit := digit - 9;
        end if;
      end if;
      total := total + digit;
    end loop;
    made := body || ((10 - total % 10) % 10)::text;
    exit when not exists (select 1 from public.payment_numbers n where n.number = made);
  end loop;
  return made;
end;
$$;

create function public.online_new_reference()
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
    made := 'CX-ONL-';
    for i in 1..6 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    exit when not exists (select 1 from public.online_charges c where c.reference = made);
  end loop;
  return made;
end;
$$;

-- The cap now: a change waiting for next month starts when its month does;
-- an unused one-off past its day has expired. Internal; call holding the row.
create function public.online_number_settle(which uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  n public.payment_numbers%rowtype;
  today date;
begin
  select * into n from public.payment_numbers x where x.id = which;
  if n.id is null or n.owner is null then
    return;
  end if;
  today := public.online_today(n.owner);
  if n.next_cap_set and today >= n.next_cap_from then
    update public.payment_numbers x
       set cap = x.next_cap, next_cap = null, next_cap_set = false, next_cap_from = null
     where x.id = which;
  end if;
  if n.kind = 'one_off' and n.status = 'active' and today > n.expires_on then
    update public.payment_numbers x set status = 'expired' where x.id = which;
  end if;
end;
$$;

-- What a number's merchant has been charged this month, where the person lives.
create function public.online_spent_this_month(which uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(c.amount), 0)::bigint from public.online_charges c
    join public.payment_numbers n on n.id = c.number_id
   where c.number_id = which and c.outcome = 'paid'
     and c.created_at >= public.bank_month_starts(n.owner)
$$;

-- What a person has sent today counts online charges too.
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
  ) + (
    select coalesce(sum(c.amount), 0) from public.online_charges c
     where c.owner = person and c.outcome = 'paid'
       and c.created_at >= (select d.starts from public.essentials_day(person) d)
  )
$$;

-- A merchant charges a number (simulated: the team page, the phone's test
-- link, or a retry). Internal. paid | declined | duplicate, with the
-- reference and why. `again` lets a lapsed number's Reactivate through.
create function public.online_charge(which uuid, how_much bigint, is_renewal boolean, key text, again boolean)
returns table (outcome text, reference text, reason text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  n public.payment_numbers%rowtype;
  r public.online_rules;
  done public.online_charges%rowtype;
  wallet uuid;
  partner uuid := public.ledger_system_account('online_partner');
  ok record;
  have bigint;
  why text;
  made bigint;
  ref text := public.online_new_reference();
  today date;
  tries integer;
  merchant_name text;
begin
  if how_much is null or how_much <= 0 or how_much > 100000000000 or key is null then
    raise exception 'A charge needs an amount and a key.' using errcode = '22023';
  end if;
  select * into done from public.online_charges c where c.idem_key = key;
  if done.id is not null then
    return query select 'duplicate'::text, done.reference, done.reason;
    return;
  end if;
  perform 1 from public.payment_numbers x where x.id = which for update;
  perform public.online_number_settle(which);
  select * into n from public.payment_numbers x where x.id = which;
  if n.id is null or n.owner is null then
    raise exception 'No such number.' using errcode = '22023';
  end if;
  r := public.online_rules_for(n.owner);
  today := public.online_today(n.owner);
  merchant_name := (select m.name from public.merchants m where m.code = n.merchant);
  wallet := public.wallet_of(n.owner);

  if n.status = 'stopped' then
    why := 'stopped';
  elsif n.status = 'used' then
    why := 'used';
  elsif n.status = 'expired' then
    why := 'expired';
  elsif n.status = 'lapsed' and not coalesce(again, false) then
    why := 'lapsed';
  elsif n.cap is not null and n.kind = 'one_off' and how_much > n.cap then
    why := 'over_cap';
  elsif n.cap is not null and n.kind = 'recurring'
        and public.online_spent_this_month(which) + how_much > n.cap then
    why := 'over_cap';
  else
    perform 1 from public.ledger_accounts a where a.id in (wallet, partner) order by a.id for update;
    select * into ok from public.ledger_may_move(n.owner, 'out', how_much, wallet);
    if not ok.allowed then
      why := ok.reason;
    else
      have := coalesce(public.duress_spendable(n.owner),
                       (select a.balance from public.ledger_accounts a where a.id = wallet));
      if have < how_much then
        why := 'insufficient';
      end if;
    end if;
  end if;

  if why is null then
    made := public.ledger_post_lines('online_charge', key, merchant_name, n.owner, array[wallet, partner],
                                     array[-how_much, how_much]);
    insert into public.online_charges (reference, number_id, owner, amount, renewal, outcome, attempt, entry, idem_key)
    values (ref, which, n.owner, how_much, is_renewal, 'paid', n.attempts, made, key);
    -- A renewal that goes ends any run of declines; a one-time charge
    -- doesn't pay the renewal still owed.
    update public.payment_numbers x
       set last_charged_at = now(),
           status = case when x.kind = 'one_off' then 'used' when is_renewal then 'active' else x.status end,
           used_at = case when x.kind = 'one_off' then now() else x.used_at end,
           each_charge = case when is_renewal then how_much else x.each_charge end,
           next_charge_on = case when is_renewal then (today + interval '1 month')::date else x.next_charge_on end,
           failed_charge = case when is_renewal then null else x.failed_charge end,
           attempts = case when is_renewal then 0 else x.attempts end,
           first_failed_on = case when is_renewal then null else x.first_failed_on end,
           retry_on = case when is_renewal then null else x.retry_on end,
           suspended_at = case when is_renewal then null else x.suspended_at end
     where x.id = which;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (n.owner, n.owner, 'online.paid',
            jsonb_build_object('reference', ref, 'amount', how_much, 'merchant', merchant_name, 'last4', n.last4,
                               'number', which, 'again', is_renewal and n.status in ('at_risk', 'lapsed')));
    return query select 'paid'::text, ref, null::text;
    return;
  end if;

  -- Declined. A renewal on a recurring number is tried again on the
  -- country's days; the fourth decline lapses it.
  tries := n.attempts;
  if is_renewal and n.kind = 'recurring' and n.status in ('active', 'at_risk', 'lapsed')
     and why not in ('stopped', 'used', 'expired') then
    tries := case when n.status = 'lapsed' then n.attempts else n.attempts + 1 end;
    if n.status = 'lapsed' then
      null;
    elsif tries > cardinality(r.retry_gaps) then
      update public.payment_numbers x
         set status = 'lapsed', attempts = tries, retry_on = null, suspended_at = now(),
             failed_charge = how_much, each_charge = coalesce(x.each_charge, how_much)
       where x.id = which;
    else
      update public.payment_numbers x
         set status = 'at_risk', attempts = tries, failed_charge = how_much,
             first_failed_on = coalesce(x.first_failed_on, today),
             retry_on = today + r.retry_gaps[tries],
             each_charge = coalesce(x.each_charge, how_much)
       where x.id = which;
    end if;
  end if;
  insert into public.online_charges (reference, number_id, owner, amount, renewal, outcome, reason, attempt, idem_key)
  values (ref, which, n.owner, how_much, is_renewal, 'declined', why, tries, key);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (n.owner, n.owner,
          case when (select x.status from public.payment_numbers x where x.id = which) = 'lapsed'
                    and n.status <> 'lapsed' then 'online.lapsed' else 'online.declined' end,
          jsonb_build_object('reference', ref, 'amount', how_much, 'merchant', merchant_name, 'last4', n.last4,
                             'number', which, 'reason', why, 'attempt', tries));
  return query select 'declined'::text, ref, why;
end;
$$;

-- ---------------------------------------------------------------------------
-- What the screens read and do
-- ---------------------------------------------------------------------------

-- ONL 1.01: verified, simulated, and how many open.
create function public.online_overview(session_token_hash bytea)
returns table (verified boolean, simulated boolean, open_numbers integer, most_numbers integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select (select l.tier from public.limits_for(s.user_id) l) >= 1,
           (select o.simulated from public.online_sim o),
           (select count(*)::integer from public.payment_numbers n
             where n.owner = s.user_id and n.status in ('active', 'at_risk', 'lapsed')),
           (public.online_rules_for(s.user_id)).most_numbers;
end;
$$;

-- ONL 1.02: the merchants, in their order.
create function public.online_merchants(session_token_hash bytea)
returns table (code text, name text, short text, category text, featured smallint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select m.code, m.name, m.short, m.category, m.featured from public.merchants m
      join public.profiles p on p.id = s.user_id and p.country_code = m.country_code
     order by m.position;
end;
$$;

-- ONL 1.01 and 2.01–2.06: a person's numbers, with what each screen needs.
create function public.online_numbers_mine(session_token_hash bytea, which uuid)
returns table (
  id uuid, merchant text, name text, short text, kind text, status text, last4 text, cap bigint,
  next_cap bigint, next_cap_set boolean, next_cap_from date, spent bigint, expires_on date,
  failed_charge bigint, attempts integer, first_failed_on date, retry_on date, each_charge bigint,
  next_charge_on date, created_at timestamptz, last_charged_at timestamptz, used_at timestamptz,
  stopped_at timestamptz, suspended_at timestamptz, last_paid_at timestamptz, used_amount bigint,
  declined_amount bigint, declined_reason text, declined_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  one uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  for one in select n.id from public.payment_numbers n
              where n.owner = s.user_id and (which is null or n.id = which) loop
    perform public.online_number_settle(one);
  end loop;
  return query
    select n.id, n.merchant, m.name, m.short, n.kind, n.status, n.last4, n.cap, n.next_cap,
           n.next_cap_set, n.next_cap_from, public.online_spent_this_month(n.id), n.expires_on,
           n.failed_charge, n.attempts, n.first_failed_on, n.retry_on, n.each_charge, n.next_charge_on,
           n.created_at, n.last_charged_at, n.used_at, n.stopped_at, n.suspended_at,
           (select max(c.created_at) from public.online_charges c where c.number_id = n.id and c.outcome = 'paid'),
           (select c.amount from public.online_charges c where c.number_id = n.id and c.outcome = 'paid'
             order by c.created_at desc limit 1),
           d.amount, d.reason, d.created_at
      from public.payment_numbers n
      join public.merchants m on m.code = n.merchant
      left join lateral (
        select c.amount, c.reason, c.created_at from public.online_charges c
         where c.number_id = n.id and c.outcome = 'declined'
           and c.created_at > coalesce(n.last_charged_at, '-infinity'::timestamptz)
         order by c.created_at desc limit 1
      ) d on true
     where n.owner = s.user_id and (which is null or n.id = which)
     order by case n.status when 'at_risk' then 0 when 'active' then 1 when 'lapsed' then 2
                            when 'used' then 3 when 'expired' then 4 else 5 end,
              n.created_at desc;
end;
$$;

-- ONL 2.01's Payment history.
create function public.online_charges_mine(session_token_hash bytea, which uuid)
returns table (reference text, amount bigint, outcome text, reason text, attempt integer, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.reference, c.amount, c.outcome, c.reason, c.attempt, c.created_at
      from public.online_charges c
      join public.payment_numbers n on n.id = c.number_id and n.owner = s.user_id
     where c.number_id = which
     order by c.created_at desc
     limit 100;
end;
$$;

-- ONL 2.05b, 2.06, 2.06c: one charge.
create function public.online_charge_state(session_token_hash bytea, ref text)
returns table (
  reference text, number_id uuid, name text, last4 text, amount bigint, outcome text, reason text,
  attempt integer, created_at timestamptz, cap bigint, retry_on date, next_charge_on date, over_by bigint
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
    select c.reference, n.id, m.name, n.last4, c.amount, c.outcome, c.reason, c.attempt, c.created_at,
           n.cap, n.retry_on, n.next_charge_on,
           -- How far over the cap it was: with what had gone that month, for a recurring number.
           case when c.reason = 'over_cap' and n.cap is not null then greatest(c.amount - n.cap + case
             when n.kind = 'recurring' then coalesce((
               select sum(p.amount) from public.online_charges p
                where p.number_id = c.number_id and p.outcome = 'paid' and p.created_at <= c.created_at
                  and p.created_at >= date_trunc('month', c.created_at at time zone r.time_zone) at time zone r.time_zone), 0)
             else 0 end, 0)::bigint end
      from public.online_charges c
      cross join public.app_state_rules_for(s.user_id) r
      join public.payment_numbers n on n.id = c.number_id and n.owner = s.user_id
      join public.merchants m on m.code = n.merchant
     where c.reference = upper(btrim(ref));
end;
$$;

-- ONL 1.04 Continue: created | duplicate | not_approved | not_verified |
-- not_found | too_many | unavailable | invalid, with the number, shown once.
create function public.online_number_create(
  session_token_hash bytea, which text, how text, most bigint, key text, approval uuid
)
returns table (outcome text, number_id uuid, number text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  r public.online_rules;
  m public.merchants%rowtype;
  done public.payment_numbers%rowtype;
  method text;
  sim public.online_sim%rowtype;
  made public.payment_numbers%rowtype;
  digits text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select x.id into session_row from public.sessions x where x.token_hash = session_token_hash and x.ended_at is null;
  if key is null or char_length(key) not between 8 and 100 or how not in ('one_off', 'recurring')
     or (most is not null and (most <= 0 or most > 100000000000)) then
    return query select 'invalid'::text, null::uuid, null::text;
    return;
  end if;
  select * into done from public.payment_numbers x where x.idem_key = key;
  if done.id is not null then
    if done.owner is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.id, null::text;
    return;
  end if;
  if (select l.tier from public.limits_for(s.user_id) l) < 1 then
    return query select 'not_verified'::text, null::uuid, null::text;
    return;
  end if;
  select * into m from public.merchants x
   where x.code = which and x.country_code = (select p.country_code from public.profiles p where p.id = s.user_id);
  if m.code is null then
    return query select 'not_found'::text, null::uuid, null::text;
    return;
  end if;
  r := public.online_rules_for(s.user_id);
  if (select count(*) from public.payment_numbers n
       where n.owner = s.user_id and n.status in ('active', 'at_risk', 'lapsed')) >= r.most_numbers then
    return query select 'too_many'::text, null::uuid, null::text;
    return;
  end if;
  method := public.bank_take_approval(session_row, approval, 'online_create', which || ':' || how,
                                      coalesce(most, 0));
  if method is null or method not in ('passkey', 'pin') then
    return query select 'not_approved'::text, null::uuid, null::text;
    return;
  end if;
  select * into sim from public.online_sim for update;
  if sim.simulated and sim.fail_next_create then
    -- ONL 1.05c: the partner didn't answer; nothing was made.
    update public.online_sim set fail_next_create = false, updated_at = now();
    return query select 'unavailable'::text, null::uuid, null::text;
    return;
  end if;
  digits := public.online_new_number();
  insert into public.payment_numbers (owner, merchant, kind, number, last4, cap, expires_on, created_session, idem_key)
  values (s.user_id, m.code, how, digits, right(digits, 4), most,
          case when how = 'one_off' then public.online_today(s.user_id) + r.one_off_days end, session_row, key)
  returning * into made;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'online.created',
          jsonb_build_object('number', made.id, 'merchant', m.name, 'kind', how, 'cap', most, 'method', method,
                             'last4', made.last4), s.device_id);
  return query select 'created'::text, made.id, made.number;
end;
$$;

-- ONL 1.05 and 2.02b: the whole number. Only with an approval for it
-- (Face ID or the PIN, used once), or on 1.05 within 10 minutes of making it
-- on this session.
create function public.online_number_reveal(session_token_hash bytea, which uuid, approval uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  session_row uuid;
  n public.payment_numbers%rowtype;
  method text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select x.id into session_row from public.sessions x where x.token_hash = session_token_hash and x.ended_at is null;
  select * into n from public.payment_numbers x where x.id = which and x.owner = s.user_id;
  if n.id is null or n.status in ('used', 'stopped', 'expired') then
    return null;
  end if;
  if approval is null then
    if n.created_session = session_row and n.created_at > now() - interval '10 minutes' then
      return n.number;
    end if;
    return null;
  end if;
  method := public.bank_take_approval(session_row, approval, 'online_show', which::text, 0);
  if method is null then
    return null;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'online.shown', jsonb_build_object('number', which, 'method', method), s.device_id);
  return n.number;
end;
$$;

-- ONL 2.03: a recurring number's cap. Raised (or none): now, so a declined
-- renewal can go on its next try. Lowered: from next month, as drawn ("You
-- can set this below what's already been charged. It takes effect next
-- month."). now | next_month | not_found.
create function public.online_cap_set(session_token_hash bytea, which uuid, most bigint)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  n public.payment_numbers%rowtype;
  starts date;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if most is not null and (most <= 0 or most > 100000000000) then
    raise exception 'A cap above nothing, or none.' using errcode = '22023';
  end if;
  select * into n from public.payment_numbers x
   where x.id = which and x.owner = s.user_id and x.kind = 'recurring' and x.status <> 'stopped'
     for update;
  if n.id is null then
    return 'not_found';
  end if;
  if most is null or (n.cap is not null and most >= n.cap) then
    update public.payment_numbers x
       set cap = most, next_cap = null, next_cap_set = false, next_cap_from = null
     where x.id = which;
    starts := public.online_today(s.user_id);
  else
    starts := (date_trunc('month', public.online_today(s.user_id)) + interval '1 month')::date;
    update public.payment_numbers x
       set next_cap = most, next_cap_set = true, next_cap_from = starts
     where x.id = which;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'online.cap_set',
          jsonb_build_object('number', which, 'cap', most, 'from', starts), s.device_id);
  return case when starts = public.online_today(s.user_id) then 'now' else 'next_month' end;
end;
$$;

-- ONL 2.04: stop it. stopped | already | not_found.
create function public.online_number_stop(session_token_hash bytea, which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  n public.payment_numbers%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into n from public.payment_numbers x where x.id = which and x.owner = s.user_id for update;
  if n.id is null then
    return 'not_found';
  end if;
  if n.status in ('stopped', 'used', 'expired') then
    return 'already';
  end if;
  update public.payment_numbers x
     set status = 'stopped', stopped_at = now(), retry_on = null
   where x.id = which;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'online.stopped',
          jsonb_build_object('number', which, 'last4', n.last4,
                             'merchant', (select m.name from public.merchants m where m.code = n.merchant)),
          s.device_id);
  return 'stopped';
end;
$$;

-- ONL 2.01b "Retry now" and 2.05 "Reactivate": the declined renewal again,
-- at once. paid | declined | not_found, with the reference and why.
create function public.online_try_again(session_token_hash bytea, which uuid)
returns table (outcome text, reference text, reason text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  n public.payment_numbers%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into n from public.payment_numbers x
   where x.id = which and x.owner = s.user_id and x.status in ('at_risk', 'lapsed');
  if n.id is null or coalesce(n.failed_charge, n.each_charge) is null then
    return query select 'not_found'::text, null::text, null::text;
    return;
  end if;
  return query
    select * from public.online_charge(which, coalesce(n.failed_charge, n.each_charge), true,
                                       'again:' || which || ':' || gen_random_uuid(), n.status = 'lapsed');
end;
$$;

-- "Simulate a charge (test)" on the person's own number (decision 1).
create function public.online_simulate_charge(
  session_token_hash bytea, which uuid, how_much bigint, is_renewal boolean, key text
)
returns table (outcome text, reference text, reason text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if not (select o.simulated from public.online_sim o) then
    raise exception 'Only while the partner is simulated.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.payment_numbers x where x.id = which and x.owner = s.user_id) then
    raise exception 'Not yours.' using errcode = '42501';
  end if;
  if key is null or char_length(key) not between 8 and 100 then
    raise exception 'A key.' using errcode = '22023';
  end if;
  return query select * from public.online_charge(which, how_much, coalesce(is_renewal, false), 'sim:' || key, false);
end;
$$;

-- Declined renewals whose day has come are tried again (the daily job).
create function public.online_retries_run(how_many integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  due record;
  tried integer := 0;
begin
  for due in
    select n.id, n.failed_charge, n.attempts from public.payment_numbers n
     where n.status = 'at_risk' and n.retry_on <= public.online_today(n.owner)
     order by n.retry_on limit greatest(1, least(coalesce(how_many, 50), 500))
  loop
    perform public.online_charge(due.id, due.failed_charge, true, 'retry:' || due.id || ':' || due.attempts, false);
    tried := tried + 1;
  end loop;
  return tried;
end;
$$;

-- ---------------------------------------------------------------------------
-- The team page (decision 1)
-- ---------------------------------------------------------------------------

create function public.staff_online_sim(session_token_hash bytea)
returns table (simulated boolean, fail_next_create boolean, at_risk integer)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select o.simulated, o.fail_next_create,
           (select count(*)::integer from public.payment_numbers n where n.status = 'at_risk')
      from public.online_sim o;
end;
$$;

create function public.staff_online_sim_set(session_token_hash bytea, fail_create boolean, run_retries boolean)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  tried integer := 0;
begin
  if not (select o.simulated from public.online_sim o) then
    raise exception 'Only while the partner is simulated.' using errcode = '42501';
  end if;
  update public.online_sim set fail_next_create = coalesce(fail_create, false), updated_at = now();
  if coalesce(run_retries, false) then
    -- Every declined renewal tried again now, whatever its day.
    update public.payment_numbers set retry_on = public.online_today(owner) where status = 'at_risk';
    tried := public.online_retries_run(500);
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, staff, 'staff.online_sim', jsonb_build_object('fail_create', fail_create, 'retried', tried));
  return tried;
end;
$$;

-- A merchant's charge to any number, as the partner would send it.
create function public.staff_online_charge(
  session_token_hash bytea, card text, how_much bigint, is_renewal boolean, key text
)
returns table (outcome text, reference text, reason text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  which uuid;
begin
  if not (select o.simulated from public.online_sim o) then
    raise exception 'Only while the partner is simulated.' using errcode = '42501';
  end if;
  select n.id into which from public.payment_numbers n where n.number = regexp_replace(coalesce(card, ''), '\D', '', 'g');
  if which is null then
    return query select 'not_found'::text, null::text, null::text;
    return;
  end if;
  if key is null or char_length(key) not between 8 and 100 then
    raise exception 'A key.' using errcode = '22023';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, staff, 'staff.online_charge', jsonb_build_object('number', which, 'amount', how_much));
  return query select * from public.online_charge(which, how_much, coalesce(is_renewal, false), 'staff:' || key, false);
end;
$$;

-- ---------------------------------------------------------------------------
-- History (M14), Home (M4), alerts (M5), the duress PIN (M4)
-- ---------------------------------------------------------------------------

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
  union all
  select c.reference, 'online', 'done', c.amount, 0, m.name || ' · •••• ' || n.last4, c.created_at, c.created_at,
         null, 'online', n.id::text
    from public.online_charges c
    join public.payment_numbers n on n.id = c.number_id
    join public.merchants m on m.code = n.merchant
   where c.owner = person and c.outcome = 'paid'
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
    or (h_kind = 'online' and 'online' = any(kinds))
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
     or (h_kind = 'airtime' and (position(wanted in 'airtime') > 0 or position(wanted in 'data') > 0))
     or (h_kind = 'online' and position(wanted in 'online payment') > 0) then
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
                             when h.kind = 'online' then h.amount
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
           case when e.kind in ('transfer', 'send', 'send_release', 'code_fee', 'bank_in', 'card_in', 'withdraw', 'bill',
                                'online_charge')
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

-- Charged, declined, lapsed: the person hears about each (money out).
create function public.notify_from_online_audit()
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
  facts := jsonb_build_object('amount', d -> 'amount', 'reference', d ->> 'reference', 'merchant', d ->> 'merchant',
                              'last4', d ->> 'last4', 'number', d ->> 'number', 'reason', d ->> 'reason',
                              'attempt', d -> 'attempt');
  case new.action
    when 'online.paid' then
      perform public.notify(owner, 'money_out', 'online_charged', facts);
    when 'online.declined' then
      perform public.notify(owner, 'money_out', 'online_declined', facts);
    when 'online.lapsed' then
      perform public.notify(owner, 'money_out', 'online_lapsed', facts);
    else
      null;
  end case;
  return null;
end;
$$;

create trigger audit_log_notify_online after insert on public.audit_log
  for each row when (new.action in ('online.paid', 'online.declined', 'online.lapsed'))
  execute function public.notify_from_online_audit();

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
                    'airtime', 'online_create', 'online_show') then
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
                    'airtime', 'online_create', 'online_show')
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
  public.online_rules_for(uuid),
  public.online_today(uuid),
  public.online_new_number(),
  public.online_new_reference(),
  public.online_number_settle(uuid),
  public.online_spent_this_month(uuid),
  public.ledger_sent_today(uuid),
  public.online_charge(uuid, bigint, boolean, text, boolean),
  public.online_overview(bytea),
  public.online_merchants(bytea),
  public.online_numbers_mine(bytea, uuid),
  public.online_charges_mine(bytea, uuid),
  public.online_charge_state(bytea, text),
  public.online_number_create(bytea, text, text, bigint, text, uuid),
  public.online_number_reveal(bytea, uuid, uuid),
  public.online_cap_set(bytea, uuid, bigint),
  public.online_number_stop(bytea, uuid),
  public.online_try_again(bytea, uuid),
  public.online_simulate_charge(bytea, uuid, bigint, boolean, text),
  public.online_retries_run(integer),
  public.staff_online_sim(bytea),
  public.staff_online_sim_set(bytea, boolean, boolean),
  public.staff_online_charge(bytea, text, bigint, boolean, text),
  public.history_rows(uuid),
  public.history_matches(text, bigint, bigint, text, text, text, text, text, text, text, text[], text),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.wallet_activity(bytea, integer),
  public.notify_from_online_audit(),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid)
  from public, anon, authenticated, service_role;

grant execute on function
  public.online_overview(bytea),
  public.online_merchants(bytea),
  public.online_numbers_mine(bytea, uuid),
  public.online_charges_mine(bytea, uuid),
  public.online_charge_state(bytea, text),
  public.online_number_create(bytea, text, text, bigint, text, uuid),
  public.online_number_reveal(bytea, uuid, uuid),
  public.online_cap_set(bytea, uuid, bigint),
  public.online_number_stop(bytea, uuid),
  public.online_try_again(bytea, uuid),
  public.online_simulate_charge(bytea, uuid, bigint, boolean, text),
  public.online_retries_run(integer),
  public.staff_online_sim(bytea),
  public.staff_online_sim_set(bytea, boolean, boolean),
  public.staff_online_charge(bytea, text, bigint, boolean, text),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.wallet_activity(bytea, integer),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid)
  to service_role;
