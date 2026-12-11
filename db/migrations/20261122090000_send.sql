-- ===========================================================================
-- M6 Send, part 1: paying someone (SND 1, 2, 4; PRF 5)
--
-- Ayora's decisions (20 Nov):
--   1. Money goes straight into the payee's balance (M7 adds Settlements).
--   2. 30 seconds to undo (SND 1.08): approving takes the amount and the fee
--      from the payer's wallet into a holding account at once, so nothing
--      else can spend it; after 30 seconds (or "Send now") it goes to the
--      payee and the fee to Cyber X; "Undo" puts it all back (1.08c).
--   3. The CBN fee bands (country pack): free under ₦5,000, ₦10 from ₦5,000
--      to ₦50,000, ₦50 above. No stamp duty until the lawyer says so.
--
--   Entries     send          payer's wallet -(amount + fee), holding +
--               send_release  holding -, payee's wallet +amount, fees +fee
--               send_undo     holding -, payer's wallet + (undo, or the
--                             payee couldn't receive it after all)
--   Limits      counted from the moment of approving (the sends table),
--               the amount only, never the fee; an undone payment no longer
--               counts.
--   Approving   every payment with Face ID or the Payment PIN (M2's
--               approvals, kind 'send', for this payee and amount); large
--               ones also with a second, different check (kind
--               'send_second': a text code, or Face ID after the PIN).
--   The payee   found by alias or Cyber X ID, never a phone or account
--               number; the card's facts (SND 1.02, 2.02) come from here.
--   Reports     SND 2.03: one per person about someone per 90 days; they
--               count on the card for a year, and three in 90 days warns.
-- ===========================================================================

alter table public.ledger_entries drop constraint ledger_entries_kind_check;
alter table public.ledger_entries add constraint ledger_entries_kind_check
  check (kind in ('test_money', 'transfer', 'send', 'send_release', 'send_undo'));

insert into public.ledger_accounts (kind, code, currency)
values ('system', 'send_holding', 'NGN'), ('system', 'fees', 'NGN');

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers, and a unit
-- test checks they agree)
-- ---------------------------------------------------------------------------

create table public.send_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  undo_seconds integer not null check (undo_seconds between 0 and 300),
  -- Minor units: the scam check (1.05) and the second check (1.07b) from these.
  scam_check_from bigint not null check (scam_check_from > 0),
  second_check_from bigint not null check (second_check_from > 0),
  -- 2.02c: this many people reporting someone in this many days warns.
  report_warn_count integer not null check (report_warn_count > 0),
  report_warn_days integer not null check (report_warn_days > 0),
  -- The card's "Reports": made in this many days.
  reports_shown_days integer not null check (reports_shown_days > 0)
);
insert into public.send_rules values ('NG', 30, 5000000, 10000000, 3, 90, 365);

-- Each band starts at from_amount (minor units, inclusive).
create table public.send_fee_bands (
  country_code text not null check (country_code ~ '^[A-Z]{2}$'),
  from_amount bigint not null check (from_amount >= 0),
  fee bigint not null check (fee >= 0),
  primary key (country_code, from_amount)
);
insert into public.send_fee_bands values ('NG', 0, 0), ('NG', 500000, 1000), ('NG', 5000001, 5000);

alter table public.send_rules enable row level security;
alter table public.send_fee_bands enable row level security;
revoke all on public.send_rules, public.send_fee_bands from public, anon, authenticated;

create function public.send_rules_for(person uuid)
returns public.send_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.send_rules r join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

create function public.send_fee(person uuid, how_much bigint)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select b.fee from public.send_fee_bands b join public.profiles p on p.country_code = b.country_code
   where p.id = person and b.from_amount <= how_much
   order by b.from_amount desc
   limit 1
$$;

-- ---------------------------------------------------------------------------
-- Payments
-- ---------------------------------------------------------------------------

create table public.sends (
  id uuid primary key default gen_random_uuid(),
  -- "DX-4K7P-0922" (SND 1.08), for the person and the team.
  reference text not null unique check (reference ~ '^DX-[0-9A-Z]{4}-[0-9]{4}$'),
  -- Payment records are kept for five years (M15): these outlive the
  -- person's other details, like the ledger's.
  payer uuid references public.profiles (id) on delete set null,
  payee uuid references public.profiles (id) on delete set null,
  amount bigint not null check (amount > 0),
  fee bigint not null check (fee >= 0),
  note text check (note is null or char_length(note) between 1 and 140),
  -- The scam check's answer (1.05), when it was asked.
  why text check (why is null or why in ('goods', 'investment', 'urgent', 'job_fee', 'family', 'other')),
  why_other text check (why_other is null or char_length(why_other) between 1 and 80),
  -- The screen's own key: the same key twice is the same payment.
  pay_key text not null unique check (char_length(pay_key) between 8 and 100),
  status text not null default 'held' check (status in ('held', 'sent', 'undone', 'refused')),
  refused_reason text,
  -- The two wallets, fixed when approved: the payment finishes on them even
  -- if a person's details are later deleted.
  from_wallet uuid not null references public.ledger_accounts (id),
  to_wallet uuid not null references public.ledger_accounts (id),
  hold_entry bigint not null references public.ledger_entries (id),
  done_entry bigint references public.ledger_entries (id),
  device_id uuid,
  created_at timestamptz not null default now(),
  release_at timestamptz not null,
  done_at timestamptz,
  check ((status = 'held') = (done_at is null)),
  check ((status = 'held') = (done_entry is null)),
  check ((why = 'other') = (why_other is not null))
);
create index sends_due on public.sends (release_at) where status = 'held';
create index sends_payer on public.sends (payer, created_at desc);
create index sends_payee on public.sends (payee, created_at desc);
alter table public.sends enable row level security;
revoke all on public.sends from public, anon, authenticated;
comment on table public.sends is 'Payments between two people (SND 1). Server only.';

create function public.send_new_reference()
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
    made := 'DX-';
    for i in 1..4 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    made := made || '-' || lpad(floor(random() * 10000)::int::text, 4, '0');
    exit when not exists (select 1 from public.sends s where s.reference = made);
  end loop;
  return made;
end;
$$;

-- Posts one entry with any number of lines on accounts the caller has
-- already locked. Internal: never granted to anyone.
create function public.ledger_post_lines(
  entry_kind text, key text, memo_text text, by_whom uuid, accounts uuid[], amounts bigint[]
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  entry bigint;
begin
  if array_length(accounts, 1) is distinct from array_length(amounts, 1)
     or array_length(accounts, 1) < 2 then
    raise exception 'An entry needs two or more lines.' using errcode = '22023';
  end if;
  insert into public.ledger_entries (kind, idem_key, memo, actor)
  values (entry_kind, key, nullif(btrim(coalesce(memo_text, '')), ''), by_whom)
  returning id into entry;
  for i in 1..array_length(accounts, 1) loop
    continue when amounts[i] = 0;
    insert into public.ledger_lines (entry_id, account_id, amount) values (entry, accounts[i], amounts[i]);
    update public.ledger_accounts set balance = balance + amounts[i] where id = accounts[i];
  end loop;
  return entry;
end;
$$;

create function public.ledger_system_account(account_code text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select a.id from public.ledger_accounts a where a.kind = 'system' and a.code = account_code
$$;

-- What a person has sent today (the daily limit): M4's transfers, and
-- payments from the moment they're approved, unless undone or refused.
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
     where s.payer = person and s.status in ('held', 'sent')
       and s.created_at >= (select d.starts from public.essentials_day(person) d)
  )
$$;

-- What a wallet has moved since a moment (the first-day cap): every line
-- but a payment's hold and its undoing, which count as the payment's
-- amount while it stands.
create or replace function public.ledger_moved_since(account uuid, since timestamptz)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select (
    select coalesce(sum(abs(l.amount)), 0) from public.ledger_lines l
      join public.ledger_entries e on e.id = l.entry_id and e.kind not in ('send', 'send_undo')
     where l.account_id = account and l.created_at >= since
  ) + (
    select coalesce(sum(s.amount), 0) from public.sends s
      join public.ledger_accounts a on a.id = account and a.kind = 'wallet' and a.owner = s.payer
     where s.status in ('held', 'sent') and s.created_at >= since
  )
$$;

-- Has this person paid that one before (a payment that went, or M4's transfers)?
create function public.paid_before(payer_id uuid, payee_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.sends s where s.payer = payer_id and s.payee = payee_id and s.status = 'sent')
      or exists (
        select 1 from public.ledger_lines mine
          join public.ledger_entries e on e.id = mine.entry_id and e.kind = 'transfer'
          join public.ledger_accounts ma on ma.id = mine.account_id and ma.kind = 'wallet' and ma.owner = payer_id
          join public.ledger_lines other on other.entry_id = e.id and other.amount > 0
          join public.ledger_accounts oa on oa.id = other.account_id and oa.kind = 'wallet' and oa.owner = payee_id
         where mine.amount < 0)
$$;

-- Can this payment leave the payer, and reach the payee? ok | insufficient
-- | <money_may_move reason> | payee_<reason>. Locks nothing: send_hold
-- asks again with the wallets locked.
create function public.send_may(payer_id uuid, payee_id uuid, how_much bigint)
returns table (outcome text, fee bigint, have bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  from_wallet uuid := public.wallet_of(payer_id);
  to_wallet uuid := public.wallet_of(payee_id);
  charge bigint := public.send_fee(payer_id, how_much);
  balance bigint;
  spendable bigint;
  out_ok record;
  out_allowed boolean;
  in_ok record;
  allowance record;
begin
  select a.balance into balance from public.ledger_accounts a where a.id = from_wallet;
  -- Under the duress PIN only the small balance can be spent (M4): more
  -- looks like an ordinary "not enough balance".
  spendable := coalesce(public.duress_spendable(payer_id), balance);
  select * into out_ok from public.ledger_may_move(payer_id, 'out', how_much, from_wallet);
  out_allowed := out_ok.allowed;
  if not out_allowed and out_ok.reason = 'paused' then
    -- Payments out paused (APP 2.06): people paid before, within the allowance.
    select * into allowance from public.essentials_may_spend(
      payer_id, how_much, public.ledger_sent_today(payer_id), 'person', public.paid_before(payer_id, payee_id));
    out_allowed := allowance.allowed;
  end if;
  if not out_allowed then
    return query select out_ok.reason, charge, spendable;
    return;
  end if;
  select * into in_ok from public.ledger_may_move(payee_id, 'in', how_much, to_wallet);
  if not in_ok.allowed then
    return query select 'payee_' || in_ok.reason, charge, spendable;
    return;
  end if;
  if spendable < how_much + charge then
    return query select 'insufficient'::text, charge, spendable;
    return;
  end if;
  return query select 'ok'::text, charge, spendable;
end;
$$;

-- ---------------------------------------------------------------------------
-- The payee (SND 1.01, 1.02, 2.02)
-- ---------------------------------------------------------------------------

create table public.payee_reports (
  id bigint generated always as identity primary key,
  -- A record, like the audit log: who reported is never shown to anyone
  -- but the team. Each counts once per reporter; a report whose reporter's
  -- details were deleted still counts.
  reporter uuid references public.profiles (id) on delete set null,
  subject uuid references public.profiles (id) on delete cascade,
  -- What was typed when it isn't on Cyber X (a handle).
  subject_text text check (subject_text is null or char_length(subject_text) between 2 and 60),
  what text not null check (what in ('not_delivered', 'fake_alert', 'pretended', 'other')),
  happened_on date not null,
  created_at timestamptz not null default now(),
  check ((subject is null) <> (subject_text is null))
);
create index payee_reports_subject on public.payee_reports (subject, created_at desc);
create index payee_reports_text on public.payee_reports (lower(subject_text), created_at desc);

create table public.beneficiaries (
  user_id uuid not null references public.profiles (id) on delete cascade,
  payee uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, payee),
  check (user_id <> payee)
);

-- SND 2.01's "Recent checks".
create table public.payee_checks (
  user_id uuid not null references public.profiles (id) on delete cascade,
  subject uuid not null references public.profiles (id) on delete cascade,
  checked_at timestamptz not null default now(),
  primary key (user_id, subject)
);

alter table public.payee_reports enable row level security;
alter table public.beneficiaries enable row level security;
alter table public.payee_checks enable row level security;
revoke all on public.payee_reports, public.beneficiaries, public.payee_checks
  from public, anon, authenticated;
comment on table public.payee_reports is 'Reports of scammers (SND 2.03). Server only.';
comment on table public.beneficiaries is 'People saved to pay (PRF 5). Server only.';
comment on table public.payee_checks is 'Recent checks before paying (SND 2.01). Server only.';

-- Everything the card says about a payee, as true at this moment. Never a
-- phone number or a balance.
create function public.payee_facts(viewer uuid, payee_id uuid)
returns table (
  cyberx_id text, alias text, display_name text, legal_name text, verified boolean,
  joined_at timestamptz, paid_by integer, reports integer, recent_reports integer, new_to_you boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.cyberx_id, p.alias, p.display_name,
         (select i.legal_name from public.identity_checks i where i.user_id = p.id and i.step = 'done'),
         coalesce((select l.tier from public.limits_for(p.id) l), 0) > 0,
         p.created_at,
         (select count(distinct x.payer)::int from (
            select s.payer from public.sends s where s.payee = p.id and s.status = 'sent'
            union
            select ma.owner from public.ledger_lines theirs
              join public.ledger_entries e on e.id = theirs.entry_id and e.kind = 'transfer'
              join public.ledger_accounts ta on ta.id = theirs.account_id and ta.kind = 'wallet' and ta.owner = p.id
              join public.ledger_lines mine on mine.entry_id = e.id and mine.amount < 0
              join public.ledger_accounts ma on ma.id = mine.account_id and ma.kind = 'wallet'
             where theirs.amount > 0) x where x.payer is not null),
         (select count(distinct coalesce(r.reporter::text, r.id::text))::int from public.payee_reports r
           where r.subject = p.id
             and r.created_at > now() - make_interval(days => (public.send_rules_for(p.id)).reports_shown_days)),
         (select count(distinct coalesce(r.reporter::text, r.id::text))::int from public.payee_reports r
           where r.subject = p.id
             and r.created_at > now() - make_interval(days => (public.send_rules_for(p.id)).report_warn_days)),
         not public.paid_before(viewer, p.id)
    from public.profiles p
   where p.id = payee_id
$$;

-- found | not_found | self, and the card's facts when found.
create function public.send_lookup(session_token_hash bytea, candidate text)
returns table (
  outcome text, cyberx_id text, alias text, display_name text, legal_name text, verified boolean,
  joined_at timestamptz, paid_by integer, reports integer, recent_reports integer, new_to_you boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  found uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if candidate is null or char_length(btrim(candidate)) not between 1 and 60 then
    return query select 'not_found'::text, null::text, null::text, null::text, null::text, null::boolean,
                        null::timestamptz, null::int, null::int, null::int, null::boolean;
    return;
  end if;
  found := public.alias_resolve(candidate);
  if found is null then
    return query select 'not_found'::text, null::text, null::text, null::text, null::text, null::boolean,
                        null::timestamptz, null::int, null::int, null::int, null::boolean;
    return;
  end if;
  if found = s.user_id then
    return query select 'self'::text, null::text, null::text, null::text, null::text, null::boolean,
                        null::timestamptz, null::int, null::int, null::int, null::boolean;
    return;
  end if;
  return query select 'found'::text, f.* from public.payee_facts(s.user_id, found) f;
end;
$$;

-- SND 2.01: the same, remembered under "Recent checks" (the last 10).
create function public.payee_check(session_token_hash bytea, candidate text)
returns table (
  outcome text, cyberx_id text, alias text, display_name text, legal_name text, verified boolean,
  joined_at timestamptz, paid_by integer, reports integer, recent_reports integer, new_to_you boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  found uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  found := public.alias_resolve(candidate);
  if found is null and candidate is not null and char_length(btrim(candidate)) between 1 and 60 then
    -- 2.02c also warns about a handle that isn't on Cyber X but others reported.
    return query select 'not_found'::text, null::text, null::text, null::text, null::text, null::boolean,
                        null::timestamptz, null::int, null::int,
                        (select count(distinct coalesce(r.reporter::text, r.id::text))::int from public.payee_reports r
                          where lower(r.subject_text) = lower(btrim(regexp_replace(candidate, '^\s*@', '')))
                            and r.created_at > now() - make_interval(days => (public.send_rules_for(s.user_id)).report_warn_days)),
                        null::boolean;
    return;
  end if;
  if found is not null and found <> s.user_id then
    insert into public.payee_checks (user_id, subject) values (s.user_id, found)
    on conflict (user_id, subject) do update set checked_at = now();
    delete from public.payee_checks c
     where c.user_id = s.user_id
       and c.subject not in (select k.subject from public.payee_checks k where k.user_id = s.user_id
                              order by k.checked_at desc limit 10);
  end if;
  return query select * from public.send_lookup(session_token_hash, candidate);
end;
$$;

create function public.payee_recent_checks(session_token_hash bytea)
returns table (cyberx_id text, alias text, display_name text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select p.cyberx_id, p.alias, p.display_name from public.payee_checks c
      join public.profiles p on p.id = c.subject and p.status <> 'closed'
     where c.user_id = s.user_id
     order by c.checked_at desc limit 10;
end;
$$;

-- SND 1.01's "Recent": the last people paid, newest first.
create function public.send_recent(session_token_hash bytea, how_many integer)
returns table (cyberx_id text, alias text, display_name text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  if how_many is null or how_many not between 1 and 20 then
    raise exception 'Ask for 1 to 20.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select p.cyberx_id, p.alias, p.display_name
      from (select x.payee, max(x.created_at) as last_at from public.sends x
             where x.payer = s.user_id and x.status in ('held', 'sent') and x.payee is not null
             group by x.payee) r
      join public.profiles p on p.id = r.payee and p.status <> 'closed'
     order by r.last_at desc limit how_many;
end;
$$;

-- ---------------------------------------------------------------------------
-- Before paying (SND 1.03–1.06)
-- ---------------------------------------------------------------------------

-- What the amount screen needs: the fee, the total, and whether it can go.
-- ok | insufficient | not_found | self | <money_may_move reason> | payee_<reason>
create function public.send_quote(session_token_hash bytea, payee_cxid text, how_much bigint)
returns table (
  outcome text, fee bigint, total bigint, balance bigint, short_by bigint,
  scam_check boolean, second_check boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  payee_id uuid;
  may record;
  rules public.send_rules;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if how_much is null or how_much <= 0 or how_much > 100000000000 then
    raise exception 'Give an amount.' using errcode = '22023';
  end if;
  payee_id := public.alias_resolve(payee_cxid);
  if payee_id is null then
    return query select 'not_found'::text, null::bigint, null::bigint, null::bigint, null::bigint, null::boolean, null::boolean;
    return;
  end if;
  if payee_id = s.user_id then
    return query select 'self'::text, null::bigint, null::bigint, null::bigint, null::bigint, null::boolean, null::boolean;
    return;
  end if;
  rules := public.send_rules_for(s.user_id);
  select * into may from public.send_may(s.user_id, payee_id, how_much);
  return query select may.outcome, may.fee, how_much + may.fee, may.have,
                      greatest(how_much + may.fee - may.have, 0),
                      not public.paid_before(s.user_id, payee_id) or how_much >= rules.scam_check_from,
                      how_much >= rules.second_check_from;
end;
$$;

-- ---------------------------------------------------------------------------
-- Paying (SND 1.07, 1.08)
-- ---------------------------------------------------------------------------

-- Takes this session's approval of a kind, for this payee and amount:
-- once, within M2's 5 minutes. Returns the method, or null.
create function public.send_take_approval(
  session_id_in uuid, request uuid, wanted_kind text, payee_cxid text, how_much bigint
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
     and x.details ->> 'payee' = payee_cxid and (x.details ->> 'amount')::bigint = how_much
     for update;
  if a.id is null then
    return null;
  end if;
  update public.approvals set status = 'used', used_at = now() where id = a.id;
  return a.method;
end;
$$;

-- held | duplicate | not_approved | missing_reason | not_found | self |
-- insufficient | <money_may_move reason> | payee_<reason>, with the
-- reference, when it goes, and the balance after.
create function public.send_hold(
  session_token_hash bytea, payee_cxid text, how_much bigint, memo_text text,
  why_given text, why_other_given text, key text, approval uuid, second_approval uuid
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
                            from_wallet, to_wallet, hold_entry, device_id, release_at)
  values (ref, s.user_id, payee_id, how_much, may.fee, memo_clean,
          case when needs_why then why_given end,
          case when needs_why and why_given = 'other' then why_clean end,
          key, from_wallet, public.wallet_of(payee_id), made, s.device_id, goes);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'money.send_approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', may.fee, 'to', payee_id,
                             'method', first_method, 'second', second_method), s.device_id);
  return query select 'held'::text, ref, goes,
                      (select a.balance from public.ledger_accounts a where a.id = from_wallet);
end;
$$;

-- Finishes one held payment: to the payee (sent), or back to the payer
-- when the payee can't receive it after all (refused), or back on Undo
-- (undone). Internal.
create function public.send_finish(send_id uuid, how text)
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
  made bigint;
begin
  select * into p from public.sends x where x.id = send_id and x.status = 'held' for update skip locked;
  if p.id is null then
    return 'not_held';
  end if;
  from_wallet := p.from_wallet;
  to_wallet := p.to_wallet;
  perform 1 from public.ledger_accounts a where a.id in (from_wallet, to_wallet, holding, fees)
   order by a.id for update;
  if how = 'release' then
    if p.payee is null then
      -- The payee's details were deleted meanwhile: it comes back.
      refusal := 'unavailable';
    else
      select * into in_ok from public.ledger_may_move(p.payee, 'in', p.amount, to_wallet);
    end if;
    if p.payee is not null and in_ok.allowed then
      made := public.ledger_post_lines('send_release', p.pay_key || ':sent', p.note, p.payer,
                                       array[holding, to_wallet, fees], array[-(p.amount + p.fee), p.amount, p.fee]);
      update public.sends set status = 'sent', done_entry = made, done_at = now() where id = p.id;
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
  end if;
  made := public.ledger_post_lines('send_undo', p.pay_key || ':back', null, p.payer,
                                   array[holding, from_wallet], array[-(p.amount + p.fee), p.amount + p.fee]);
  update public.sends
     set status = case when how = 'undo' then 'undone' else 'refused' end,
         refused_reason = refusal,
         done_entry = made, done_at = now()
   where id = p.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (p.payer, p.payer, case when how = 'undo' then 'money.send_undone' else 'money.send_refused' end,
          jsonb_build_object('entry', made, 'amount', p.amount, 'to', p.payee, 'reference', p.reference,
                             'reason', refusal));
  return case when how = 'undo' then 'undone' else 'refused' end;
end;
$$;

-- The server sends what's due: after every request that might have left
-- some, and from the daily job. Returns how many it finished.
create function public.send_release_due(how_many integer)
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
    select x.id from public.sends x where x.status = 'held' and x.release_at <= now()
     order by x.release_at limit greatest(1, least(coalesce(how_many, 20), 200))
  loop
    -- One payment that can't finish never holds up the others: it stays
    -- held, is tried again next time, and the error is in the database log.
    begin
      if public.send_finish(due, 'release') <> 'not_held' then
        finished := finished + 1;
      end if;
    exception when others then
      raise warning 'Payment % could not finish: %', due, sqlerrm;
    end;
  end loop;
  return finished;
end;
$$;

-- "Send now" (1.08): sent | refused | done (already finished) | not_found
create function public.send_now(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  p public.sends%rowtype;
  result text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into p from public.sends x where x.reference = upper(btrim(ref)) and x.payer = s.user_id;
  if p.id is null then
    return 'not_found';
  end if;
  result := public.send_finish(p.id, 'release');
  return case when result = 'not_held' then 'done' else result end;
end;
$$;

-- "Undo" (1.08, 1.08c): undone | too_late | not_found
create function public.send_undo(session_token_hash bytea, ref text)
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
  select * into p from public.sends x where x.reference = upper(btrim(ref)) and x.payer = s.user_id;
  if p.id is null then
    return 'not_found';
  end if;
  if p.status <> 'held' or p.release_at <= now() then
    return 'too_late';
  end if;
  if public.send_finish(p.id, 'undo') = 'undone' then
    return 'undone';
  end if;
  return 'too_late';
end;
$$;

-- What 1.08, 1.08b and 1.08c show. The payer's own payments only.
create function public.send_state(session_token_hash bytea, ref text)
returns table (
  reference text, status text, refused_reason text, amount bigint, fee bigint, note text,
  payee_name text, payee_alias text, payee_cxid text, created_at timestamptz, release_at timestamptz,
  done_at timestamptz, balance bigint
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
    select x.reference, x.status, x.refused_reason, x.amount, x.fee, x.note, p.display_name, p.alias,
           p.cyberx_id, x.created_at, x.release_at, x.done_at,
           (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id))
      from public.sends x left join public.profiles p on p.id = x.payee
     where x.reference = upper(btrim(ref)) and x.payer = s.user_id;
end;
$$;

-- The duress PIN typed to approve a payment (1.07c): approved just as the
-- Payment PIN would be, nothing on screen says which it was, and the
-- account goes into duress mode with the team told (M4's decision).
create function public.send_approval_duress_begin(session_token_hash bytea, request uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
begin
  if a.kind not in ('send', 'send_second') then
    raise exception 'Not a payment.' using errcode = '42501';
  end if;
  return (select d.pin_hash from public.duress_pins d where d.user_id = a.user_id);
end;
$$;

create function public.send_approval_duress_result(session_token_hash bytea, request uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.approvals%rowtype := public.approval_pending(session_token_hash, request);
  s record;
begin
  if a.kind not in ('send', 'send_second')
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
-- Beneficiaries (PRF 5.01–5.03)
-- ---------------------------------------------------------------------------

create function public.beneficiary_list(session_token_hash bytea)
returns table (cyberx_id text, alias text, display_name text, added_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select p.cyberx_id, p.alias, p.display_name, b.created_at from public.beneficiaries b
      join public.profiles p on p.id = b.payee and p.status <> 'closed'
     where b.user_id = s.user_id
     order by coalesce(p.display_name, p.alias);
end;
$$;

-- added | already | not_found | self | limit (100)
create function public.beneficiary_add(session_token_hash bytea, candidate text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  found uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  found := public.alias_resolve(candidate);
  if found is null then
    return 'not_found';
  end if;
  if found = s.user_id then
    return 'self';
  end if;
  if exists (select 1 from public.beneficiaries b where b.user_id = s.user_id and b.payee = found) then
    return 'already';
  end if;
  if (select count(*) from public.beneficiaries b where b.user_id = s.user_id) >= 100 then
    return 'limit';
  end if;
  insert into public.beneficiaries (user_id, payee) values (s.user_id, found);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'beneficiary.added', jsonb_build_object('payee', found), s.device_id);
  return 'added';
end;
$$;

create function public.beneficiary_remove(session_token_hash bytea, payee_cxid text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  gone uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  delete from public.beneficiaries b
   using public.profiles p
   where b.user_id = s.user_id and b.payee = p.id and p.cyberx_id = upper(btrim(payee_cxid))
  returning b.payee into gone;
  if gone is null then
    return false;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'beneficiary.removed', jsonb_build_object('payee', gone), s.device_id);
  return true;
end;
$$;

-- ---------------------------------------------------------------------------
-- Reports (SND 2.03)
-- ---------------------------------------------------------------------------

-- reported | already | self | invalid
create function public.report_make(session_token_hash bytea, candidate text, what_given text, happened date)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  found uuid;
  handle text := lower(btrim(regexp_replace(coalesce(candidate, ''), '^\s*@', '')));
begin
  select * into s from public.session_unlocked(session_token_hash);
  if char_length(handle) not between 2 and 60 or what_given is null
     or what_given not in ('not_delivered', 'fake_alert', 'pretended', 'other')
     or happened is null or happened > (now() at time zone (public.app_state_rules_for(s.user_id)).time_zone)::date
     or happened < current_date - 365 then
    return 'invalid';
  end if;
  found := public.alias_resolve(candidate);
  if found = s.user_id then
    return 'self';
  end if;
  if exists (select 1 from public.payee_reports r
              where r.reporter = s.user_id
                and (r.subject = found or (found is null and lower(r.subject_text) = handle))
                and r.created_at > now() - make_interval(days => (public.send_rules_for(s.user_id)).report_warn_days)) then
    return 'already';
  end if;
  insert into public.payee_reports (reporter, subject, subject_text, what, happened_on)
  values (s.user_id, found, case when found is null then handle end, what_given, happened);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'report.made',
          jsonb_build_object('subject', coalesce(found::text, handle), 'what', what_given), s.device_id);
  return 'reported';
end;
$$;

-- SND 2.02c: how many people reported someone in the warning window, when
-- the last report was, and what most of them said. Never who reported.
create function public.report_summary(session_token_hash bytea, candidate text)
returns table (people integer, last_at timestamptz, most text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  found uuid;
  handle text := lower(btrim(regexp_replace(coalesce(candidate, ''), '^\s*@', '')));
  window_days integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  found := public.alias_resolve(candidate);
  window_days := (public.send_rules_for(s.user_id)).report_warn_days;
  return query
    with mine as (
      select r.* from public.payee_reports r
       where (r.subject = found or (found is null and lower(r.subject_text) = handle))
         and r.created_at > now() - make_interval(days => window_days)
    )
    select (select count(distinct coalesce(m.reporter::text, m.id::text))::int from mine m),
           (select max(m.created_at) from mine m),
           (select m.what from mine m group by m.what order by count(*) desc, m.what limit 1);
end;
$$;

-- The team's list (newest first).
create function public.staff_reports(session_token_hash bytea, how_many integer)
returns table (
  id bigint, subject text, subject_name text, what text, happened_on date, created_at timestamptz,
  reports_in_window integer
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select r.id, coalesce('@' || p.alias, p.cyberx_id, '@' || r.subject_text), p.display_name, r.what,
           r.happened_on, r.created_at,
           (select count(distinct coalesce(k.reporter::text, k.id::text))::int from public.payee_reports k
             where (k.subject = r.subject or (r.subject is null and lower(k.subject_text) = lower(r.subject_text)))
               and k.created_at > now() - interval '90 days')
      from public.payee_reports r left join public.profiles p on p.id = r.subject
     order by r.id desc limit greatest(1, least(coalesce(how_many, 50), 200));
end;
$$;

-- ---------------------------------------------------------------------------
-- What Home and Wallet show (M4's view, now with payments)
-- ---------------------------------------------------------------------------

-- A payment shows once: on the payer's side from approving (minus the
-- money and fee), on the payee's when it arrives. An undone or refused one
-- disappears from the payer's list.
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
           case when e.kind in ('transfer', 'send', 'send_release') then e.memo end,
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
       and not (e.kind = 'send' and sh.status in ('undone', 'refused'))
       and (shown is null or abs(mine.amount) <= shown)
     order by mine.id desc
     limit how_many;
end;
$$;

-- ---------------------------------------------------------------------------
-- Delete my data (M15): saved people and checks go; payments and reports
-- are records kept by law.
-- ---------------------------------------------------------------------------

create function public.send_purged()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.beneficiaries where user_id = new.id or payee = new.id;
  delete from public.payee_checks where user_id = new.id or subject = new.id;
  return null;
end;
$$;
create trigger profiles_send_purged after update of purged_at on public.profiles
  for each row when (new.purged_at is not null and old.purged_at is null)
  execute function public.send_purged();

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.send_rules_for(uuid),
  public.send_fee(uuid, bigint),
  public.send_new_reference(),
  public.ledger_post_lines(text, text, text, uuid, uuid[], bigint[]),
  public.ledger_system_account(text),
  public.paid_before(uuid, uuid),
  public.send_may(uuid, uuid, bigint),
  public.payee_facts(uuid, uuid),
  public.send_lookup(bytea, text),
  public.payee_check(bytea, text),
  public.payee_recent_checks(bytea),
  public.send_recent(bytea, integer),
  public.send_quote(bytea, text, bigint),
  public.send_take_approval(uuid, uuid, text, text, bigint),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid),
  public.send_finish(uuid, text),
  public.send_release_due(integer),
  public.send_now(bytea, text),
  public.send_undo(bytea, text),
  public.send_state(bytea, text),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid),
  public.beneficiary_list(bytea),
  public.beneficiary_add(bytea, text),
  public.beneficiary_remove(bytea, text),
  public.report_make(bytea, text, text, date),
  public.report_summary(bytea, text),
  public.staff_reports(bytea, integer),
  public.send_purged()
  from public, anon, authenticated, service_role;

grant execute on function
  public.send_lookup(bytea, text),
  public.payee_check(bytea, text),
  public.payee_recent_checks(bytea),
  public.send_recent(bytea, integer),
  public.send_quote(bytea, text, bigint),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid),
  public.send_release_due(integer),
  public.send_now(bytea, text),
  public.send_undo(bytea, text),
  public.send_state(bytea, text),
  public.send_approval_duress_begin(bytea, uuid),
  public.send_approval_duress_result(bytea, uuid),
  public.beneficiary_list(bytea),
  public.beneficiary_add(bytea, text),
  public.beneficiary_remove(bytea, text),
  public.report_make(bytea, text, text, date),
  public.report_summary(bytea, text),
  public.staff_reports(bytea, integer)
  to service_role;
