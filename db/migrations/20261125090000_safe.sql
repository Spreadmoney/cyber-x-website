-- ===========================================================================
-- M9 · Pay me safely (RCV 3): a protected purchase.
--
--   A seller makes a link for one thing they're selling (3.02, 3.03): what
--   it is, the price and how many days they'll take to send it. A buyer
--   opens it (3.04), and pays it through M6's own checks (3.05, Face ID or
--   the PIN; no scam question). The money leaves the buyer and is held in
--   Cyber X (3.06, 3.07): the seller can see it's real, but can't spend it.
--
--   Then one of these, whichever comes first:
--     * The seller marks it sent with proof (3.08). The buyer has 4 days to
--       say it arrived (3.09, 3.10) or that something's wrong (3.09c). No
--       reply in time: the money goes to the seller (3.09b).
--     * The seller doesn't mark it sent by the send-by date: the money goes
--       back to the buyer (3.10b).
--     * Something's wrong: the money stays held and the team decides
--       (decision 2): to the seller, or back to the buyer.
--
--   Rule 8: this is never insurance. The money is always the buyer's own,
--   held until delivery; nobody is paid out of anyone else's money.
--
--   Ledger   the hold is M6's 'send' entry (buyer's wallet -price, the
--            holding account +price; no fee, decision 2), with the payment
--            in status 'protected' so M6's 30 seconds never release it.
--            Released: 'send_release' (holding -price, seller +price).
--            Returned: 'send_undo' (holding -price, buyer +price).
--   Decisions (Ayora, 24 Nov 2026): app only (no card buyers yet); the
--            team settles problems until disputes (M16); send within 1, 2,
--            3, 5 or 7 days, 4 days to confirm; photos later; free; Tier 1
--            and up can sell; a missed send-by date returns the money; one
--            sale per link.
-- ===========================================================================

alter table public.sends drop constraint sends_status_check;
alter table public.sends add constraint sends_status_check
  check (status in ('held', 'sent', 'undone', 'refused', 'declined', 'protected'));
-- A protected payment is still waiting, like a held one.
alter table public.sends drop constraint sends_check;
alter table public.sends drop constraint sends_check1;
alter table public.sends add constraint sends_done_when_finished
  check ((status in ('held', 'protected')) = (done_at is null));
alter table public.sends add constraint sends_entry_when_finished
  check ((status in ('held', 'protected')) = (done_entry is null));

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers, and a unit
-- test checks they agree)
-- ---------------------------------------------------------------------------

create table public.safe_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- "You'll send it within" (3.02): the choices, in days.
  send_days integer[] not null check (cardinality(send_days) between 1 and 10),
  -- After it's marked sent, the buyer has this long to confirm or report (3.08).
  confirm_days integer not null check (confirm_days between 1 and 30),
  -- An unpaid link stops taking payments after this many days.
  link_days integer not null check (link_days between 1 and 365),
  -- New links a day, per seller.
  links_per_day integer not null check (links_per_day between 1 and 1000)
);
insert into public.safe_rules values ('NG', '{1,2,3,5,7}', 4, 30, 20);
alter table public.safe_rules enable row level security;
revoke all on public.safe_rules from public, anon, authenticated;

create function public.safe_rules_for(person uuid)
returns public.safe_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.safe_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

-- ---------------------------------------------------------------------------
-- Sales: one link, one sale (decision 7)
-- ---------------------------------------------------------------------------

create table public.safe_sales (
  id uuid primary key default gen_random_uuid(),
  -- "CX-9F3R-1509" (3.06): the sale, shared with requests' and codes' references.
  reference text not null unique check (reference ~ '^CX-[0-9A-Z]{4}-[0-9]{4}$'),
  -- "cyberx.ng/p/K7M2" (3.03).
  link text not null unique check (link ~ '^[0-9A-Z]{4}$'),
  seller uuid references public.profiles (id) on delete set null,
  item text not null check (char_length(item) between 2 and 60),
  price bigint not null check (price > 0 and price <= 100000000000),
  send_days integer not null check (send_days between 1 and 30),
  make_key text not null unique check (char_length(make_key) between 8 and 100),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  retired_at timestamptz,
  -- Paid (3.05): the buyer, their payment, and when it must be sent by.
  buyer uuid references public.profiles (id) on delete set null,
  send_id uuid unique references public.sends (id),
  paid_at timestamptz,
  ship_by timestamptz,
  -- Marked as sent (3.08), with proof, and until when the buyer can reply.
  sent_at timestamptz,
  sent_proof text check (sent_proof is null or char_length(sent_proof) between 2 and 60),
  sent_how text check (sent_how is null or char_length(sent_how) between 2 and 60),
  confirm_by timestamptz,
  -- Something's wrong (3.09c).
  problem text check (problem is null or problem in ('not_arrived', 'not_as_ordered', 'damaged', 'part_only', 'other')),
  problem_words text check (problem_words is null or char_length(problem_words) between 1 and 280),
  problem_at timestamptz,
  -- How it ended.
  settled text check (settled is null or settled in
    ('confirmed', 'no_reply', 'not_sent', 'team_released', 'team_returned', 'seller_gone')),
  settled_at timestamptz,
  settled_by uuid references public.profiles (id) on delete set null,
  check ((send_id is null) = (paid_at is null)),
  check ((sent_at is null) = (confirm_by is null)),
  check ((settled is null) = (settled_at is null))
);
create index safe_sales_seller on public.safe_sales (seller, created_at desc);
create index safe_sales_buyer on public.safe_sales (buyer, paid_at desc);
create index safe_sales_problems on public.safe_sales (problem_at) where problem is not null and settled is null;
alter table public.safe_sales enable row level security;
revoke all on public.safe_sales from public, anon, authenticated;

-- open | retired | expired | paid (waiting to be sent) | sent (waiting for
-- the buyer) | problem | released | returned
create function public.safe_status(x public.safe_sales)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when x.settled in ('confirmed', 'no_reply', 'team_released') then 'released'
    when x.settled is not null then 'returned'
    when x.problem is not null then 'problem'
    when x.sent_at is not null then 'sent'
    when x.paid_at is not null then 'paid'
    when x.retired_at is not null then 'retired'
    when x.expires_at <= now() then 'expired'
    else 'open'
  end
$$;

-- Requests, codes and sales share one set of references.
create or replace function public.receive_new_reference()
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
          and not exists (select 1 from public.pay_codes c where c.reference = made)
          and not exists (select 1 from public.safe_sales x where x.reference = made);
  end loop;
  return made;
end;
$$;

create function public.safe_new_link()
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
    exit when not exists (select 1 from public.safe_sales x where x.link = made);
  end loop;
  return made;
end;
$$;

-- ---------------------------------------------------------------------------
-- The seller (3.01–3.03, 3.07, 3.08)
-- ---------------------------------------------------------------------------

-- made | duplicate | not_verified | too_many, with the reference and link.
create function public.safe_make(
  session_token_hash bytea, item_given text, how_much bigint, days integer, key text
)
returns table (outcome text, reference text, link text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  rules public.safe_rules;
  done public.safe_sales%rowtype;
  words text := btrim(regexp_replace(coalesce(item_given, ''), '\s+', ' ', 'g'));
  ref text;
  made_link text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  rules := public.safe_rules_for(s.user_id);
  if how_much is null or how_much <= 0 or how_much > 100000000000
     or key is null or char_length(key) not between 8 and 100
     or char_length(words) not between 2 and 60
     or days is null or not (days = any(rules.send_days)) then
    raise exception 'A payment link needs what it''s for, a price, the days to send it and a key.'
      using errcode = '22023';
  end if;
  select * into done from public.safe_sales x where x.make_key = key;
  if done.id is not null then
    if done.seller is distinct from s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.reference, done.link;
    return;
  end if;
  -- Buyers see "Verified" (decision 6: Tier 1 and up).
  if coalesce((select l.tier from public.limits_for(s.user_id) l), 0) < 1 then
    return query select 'not_verified'::text, null::text, null::text;
    return;
  end if;
  if (select count(*) from public.safe_sales x
       where x.seller = s.user_id and x.created_at > now() - interval '1 day') >= rules.links_per_day then
    return query select 'too_many'::text, null::text, null::text;
    return;
  end if;
  ref := public.receive_new_reference();
  made_link := public.safe_new_link();
  insert into public.safe_sales (reference, link, seller, item, price, send_days, make_key, expires_at)
  values (ref, made_link, s.user_id, words, how_much, days, key,
          now() + make_interval(days => rules.link_days));
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'safe.made',
          jsonb_build_object('reference', ref, 'amount', how_much, 'days', days), s.device_id);
  return query select 'made'::text, ref, made_link;
end;
$$;

-- "Stop selling" on an unpaid link: retired | not_found | paid
create function public.safe_retire(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  x public.safe_sales%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into x from public.safe_sales y where y.reference = upper(btrim(ref)) and y.seller = s.user_id for update;
  if x.id is null then
    return 'not_found';
  end if;
  if x.paid_at is not null then
    return 'paid';
  end if;
  if x.retired_at is null then
    update public.safe_sales set retired_at = now() where id = x.id;
  end if;
  return 'retired';
end;
$$;

-- 3.08 · Mark as sent: marked | not_found | not_paid | too_late | already
create function public.safe_mark_sent(session_token_hash bytea, ref text, proof text, how_sent text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  x public.safe_sales%rowtype;
  rules public.safe_rules;
  proof_clean text := nullif(btrim(coalesce(proof, '')), '');
  how_clean text := nullif(btrim(coalesce(how_sent, '')), '');
  until timestamptz;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if proof_clean is null or char_length(proof_clean) not between 2 and 60
     or how_clean is null or char_length(how_clean) not between 2 and 60 then
    raise exception 'Marking it sent needs proof and how it was sent.' using errcode = '22023';
  end if;
  select * into x from public.safe_sales y where y.reference = upper(btrim(ref)) and y.seller = s.user_id for update;
  if x.id is null then
    return 'not_found';
  end if;
  if public.safe_status(x) <> 'paid' then
    return case when x.paid_at is null then 'not_paid'
                when x.sent_at is not null then 'already'
                else 'too_late' end;
  end if;
  -- After the send-by date it's going back to the buyer (3.10b).
  if x.ship_by <= now() then
    return 'too_late';
  end if;
  rules := public.safe_rules_for(s.user_id);
  until := now() + make_interval(days => rules.confirm_days);
  update public.safe_sales
     set sent_at = now(), sent_proof = proof_clean, sent_how = how_clean, confirm_by = until
   where id = x.id;
  update public.sends set release_at = until where id = x.send_id and status = 'protected';
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, x.buyer, 'safe.sent',
          jsonb_build_object('reference', x.reference, 'amount', x.price, 'by', s.user_id,
                             'item', x.item, 'confirm_by', until), s.device_id);
  return 'marked';
end;
$$;

-- ---------------------------------------------------------------------------
-- Finishing a sale: the money to the seller, or back to the buyer
-- ---------------------------------------------------------------------------

-- released | returned | waiting (the seller can't receive it yet) | not_held
create function public.safe_finish(sale_id uuid, how text, ending text, by_whom uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  x public.safe_sales%rowtype;
  p public.sends%rowtype;
  holding uuid := public.ledger_system_account('send_holding');
  in_ok record;
  made bigint;
begin
  if how not in ('release', 'return') then
    raise exception 'Unknown way to finish a sale.' using errcode = '22023';
  end if;
  select * into x from public.safe_sales y where y.id = sale_id for update;
  select * into p from public.sends y where y.id = x.send_id and y.status = 'protected' for update;
  if x.id is null or p.id is null then
    return 'not_held';
  end if;
  perform 1 from public.ledger_accounts a where a.id in (p.from_wallet, p.to_wallet, holding)
   order by a.id for update;
  if how = 'release' and p.payee is null then
    -- The seller's details were deleted meanwhile: it goes back.
    how := 'return';
    ending := 'seller_gone';
  end if;
  if how = 'release' then
    select * into in_ok from public.ledger_may_move(p.payee, 'in', p.amount, p.to_wallet);
    if not in_ok.allowed then
      -- The seller can't receive it now (a limit, a hold): it stays held,
      -- they're told, and it's tried again tomorrow.
      update public.sends set release_at = now() + interval '1 day' where id = p.id;
      insert into public.audit_log (actor_id, subject_id, action, details)
      values (by_whom, p.payee, 'safe.waiting',
              jsonb_build_object('reference', x.reference, 'amount', p.amount, 'reason', in_ok.reason));
      return 'waiting';
    end if;
    made := public.ledger_post_lines('send_release', p.pay_key || ':sent', p.note, p.payer,
                                     array[holding, p.to_wallet], array[-p.amount, p.amount]);
    update public.sends set status = 'sent', done_entry = made, done_at = now() where id = p.id;
    update public.safe_sales set settled = ending, settled_at = now(), settled_by = by_whom where id = x.id;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (by_whom, p.payee, 'safe.released',
            jsonb_build_object('entry', made, 'reference', x.reference, 'amount', p.amount, 'from', p.payer,
                               'item', x.item, 'why', ending)),
           (by_whom, p.payer, 'safe.paid_out',
            jsonb_build_object('reference', x.reference, 'amount', p.amount, 'to', p.payee,
                               'item', x.item, 'why', ending));
    return 'released';
  end if;
  made := public.ledger_post_lines('send_undo', p.pay_key || ':back', null, p.payer,
                                   array[holding, p.from_wallet], array[-p.amount, p.amount]);
  update public.sends
     set status = 'refused', refused_reason = ending, done_entry = made, done_at = now()
   where id = p.id;
  update public.safe_sales set settled = ending, settled_at = now(), settled_by = by_whom where id = x.id;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (by_whom, p.payer, 'safe.returned',
          jsonb_build_object('entry', made, 'reference', x.reference, 'amount', p.amount, 'to', p.payee,
                             'item', x.item, 'why', ending)),
         (by_whom, p.payee, 'safe.cancelled',
          jsonb_build_object('reference', x.reference, 'amount', p.amount, 'from', p.payer,
                             'item', x.item, 'why', ending));
  return 'returned';
end;
$$;

-- What's due: not sent by the send-by date (back to the buyer), or no
-- reply by the confirm-by date (to the seller). A problem waits for the
-- team. Returns how many it finished.
create function public.safe_settle_due(how_many integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  due record;
  finished integer := 0;
  result text;
begin
  for due in
    select x.id, x.sent_at from public.safe_sales x
      join public.sends p on p.id = x.send_id and p.status = 'protected'
     where p.release_at <= now() and x.problem is null and x.settled is null
     order by p.release_at limit greatest(1, least(coalesce(how_many, 20), 200))
  loop
    begin
      if due.sent_at is null then
        result := public.safe_finish(due.id, 'return', 'not_sent', null);
      else
        result := public.safe_finish(due.id, 'release', 'no_reply', null);
      end if;
      if result in ('released', 'returned') then
        finished := finished + 1;
      end if;
    exception when others then
      raise warning 'Sale % could not finish: %', due.id, sqlerrm;
    end;
  end loop;
  return finished;
end;
$$;

-- M6's release (the app after each payment, and the daily job) settles
-- sales that are due too.
create or replace function public.send_release_due(how_many integer)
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
  return finished + public.safe_settle_due(how_many);
end;
$$;

-- ---------------------------------------------------------------------------
-- The buyer (3.09, 3.09c)
-- ---------------------------------------------------------------------------

-- "It arrived": released | waiting | not_found | not_sent
create function public.safe_confirm(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  x public.safe_sales%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into x from public.safe_sales y where y.reference = upper(btrim(ref)) and y.buyer = s.user_id for update;
  if x.id is null then
    return 'not_found';
  end if;
  if public.safe_status(x) not in ('sent', 'problem') then
    return case when public.safe_status(x) in ('released', 'returned') then 'done' else 'not_sent' end;
  end if;
  return public.safe_finish(x.id, 'release', 'confirmed', s.user_id);
end;
$$;

-- "Something's wrong": reported | not_found | not_sent | already | done
create function public.safe_problem(session_token_hash bytea, ref text, what text, words text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  x public.safe_sales%rowtype;
  words_clean text := nullif(btrim(coalesce(words, '')), '');
begin
  select * into s from public.session_unlocked(session_token_hash);
  if what is null or what not in ('not_arrived', 'not_as_ordered', 'damaged', 'part_only', 'other')
     or (words_clean is not null and char_length(words_clean) > 280)
     or (what = 'other' and words_clean is null) then
    raise exception 'Say what''s wrong.' using errcode = '22023';
  end if;
  select * into x from public.safe_sales y where y.reference = upper(btrim(ref)) and y.buyer = s.user_id for update;
  if x.id is null then
    return 'not_found';
  end if;
  case public.safe_status(x)
    when 'sent' then null;
    when 'problem' then return 'already';
    when 'paid' then return 'not_sent';
    else return 'done';
  end case;
  -- Too late once the money has gone (the due job may not have run yet).
  if x.confirm_by <= now() then
    return 'done';
  end if;
  update public.safe_sales set problem = what, problem_words = words_clean, problem_at = now() where id = x.id;
  -- Held while the team looks into it (decision 2).
  update public.sends set release_at = 'infinity' where id = x.send_id and status = 'protected';
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, x.seller, 'safe.problem',
          jsonb_build_object('reference', x.reference, 'amount', x.price, 'by', s.user_id,
                             'item', x.item, 'what', what), s.device_id);
  return 'reported';
end;
$$;

-- ---------------------------------------------------------------------------
-- What each side sees
-- ---------------------------------------------------------------------------

-- One sale, by its reference or its link. The seller and the buyer see it
-- all; anyone else signed in sees an open link only (3.04), and nothing at
-- all about a sale that isn't theirs.
create function public.safe_view(session_token_hash bytea, ref_or_link text)
returns table (
  reference text, link text, role text, status text, item text, price bigint, send_days integer,
  created_at timestamptz, expires_at timestamptz, paid_at timestamptz, ship_by timestamptz,
  sent_at timestamptz, sent_proof text, sent_how text, confirm_by timestamptz,
  problem text, problem_words text, problem_at timestamptz, settled text, settled_at timestamptz,
  payment text, seller_cxid text, seller_name text, seller_alias text, seller_sales integer,
  buyer_name text, buyer_alias text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wanted text := upper(btrim(coalesce(ref_or_link, '')));
  x public.safe_sales%rowtype;
  who text;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into x from public.safe_sales y where y.reference = wanted or y.link = wanted;
  if x.id is null then
    return;
  end if;
  who := case when x.seller = s.user_id then 'seller' when x.buyer = s.user_id then 'buyer' else 'other' end;
  if who = 'other' and public.safe_status(x) <> 'open' then
    return;
  end if;
  return query
    select x.reference, x.link, who, public.safe_status(x), x.item, x.price, x.send_days,
           x.created_at, x.expires_at, x.paid_at, x.ship_by,
           x.sent_at, x.sent_proof, x.sent_how, x.confirm_by,
           x.problem, x.problem_words, x.problem_at, x.settled, x.settled_at,
           (select p.reference from public.sends p where p.id = x.send_id),
           sp.cyberx_id, sp.display_name, sp.alias,
           (select count(*)::int from public.safe_sales z
             where z.seller = x.seller and z.settled in ('confirmed', 'no_reply', 'team_released')),
           case when who <> 'other' then bp.display_name end,
           case when who <> 'other' then bp.alias end
      from (select 1) one
      left join public.profiles sp on sp.id = x.seller
      left join public.profiles bp on bp.id = x.buyer;
end;
$$;

-- Your sales and purchases, newest first (Receive and Settlements).
create function public.safe_mine(session_token_hash bytea, how_many integer)
returns table (
  reference text, link text, role text, status text, item text, price bigint,
  created_at timestamptz, ship_by timestamptz, confirm_by timestamptz,
  other_name text, other_alias text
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
    select x.reference, x.link,
           case when x.seller = s.user_id then 'seller' else 'buyer' end,
           public.safe_status(x), x.item, x.price, x.created_at, x.ship_by, x.confirm_by,
           o.display_name, o.alias
      from public.safe_sales x
      left join public.profiles o on o.id = case when x.seller = s.user_id then x.buyer else x.seller end
     where x.seller = s.user_id or x.buyer = s.user_id
     order by coalesce(x.paid_at, x.created_at) desc
     limit how_many;
end;
$$;

-- Settlements' red dot: requests to pay, and sales that need you (to send,
-- or to say it arrived).
create or replace function public.settlements_waiting(session_token_hash bytea)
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
           where (r.payer = s.user_id
                  or exists (select 1 from public.request_helpers h where h.request_id = r.id and h.helper = s.user_id))
             and public.request_status(r) = 'open')
       + (select count(*)::int from public.safe_sales x
           where (x.seller = s.user_id and public.safe_status(x) = 'paid')
              or (x.buyer = s.user_id and public.safe_status(x) = 'sent'));
end;
$$;

-- ---------------------------------------------------------------------------
-- The team (decision 2: until disputes, M16)
-- ---------------------------------------------------------------------------

create function public.staff_safe_problems(session_token_hash bytea, how_many integer)
returns table (
  reference text, item text, price bigint, problem text, problem_words text, problem_at timestamptz,
  sent_proof text, sent_how text, sent_at timestamptz,
  seller text, seller_name text, buyer text, buyer_name text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select x.reference, x.item, x.price, x.problem, x.problem_words, x.problem_at,
           x.sent_proof, x.sent_how, x.sent_at,
           coalesce('@' || sp.alias, sp.cyberx_id), sp.display_name,
           coalesce('@' || bp.alias, bp.cyberx_id), bp.display_name
      from public.safe_sales x
      left join public.profiles sp on sp.id = x.seller
      left join public.profiles bp on bp.id = x.buyer
     where x.problem is not null and x.settled is null
     order by x.problem_at
     limit greatest(1, least(coalesce(how_many, 50), 200));
end;
$$;

-- released | returned | waiting | not_found | own (staff never settle their own)
create function public.staff_safe_settle(session_token_hash bytea, ref text, to_seller boolean, note text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  x public.safe_sales%rowtype;
  note_clean text := nullif(btrim(coalesce(note, '')), '');
  result text;
begin
  if to_seller is null or note_clean is null or char_length(note_clean) not between 4 and 280 then
    raise exception 'Settling a sale needs a decision and a note.' using errcode = '22023';
  end if;
  select * into x from public.safe_sales y where y.reference = upper(btrim(ref)) for update;
  if x.id is null or public.safe_status(x) <> 'problem' then
    return 'not_found';
  end if;
  if staff in (x.seller, x.buyer) then
    return 'own';
  end if;
  result := public.safe_finish(x.id, case when to_seller then 'release' else 'return' end,
                               case when to_seller then 'team_released' else 'team_returned' end, staff);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, coalesce(x.buyer, x.seller), 'staff.safe_settled',
          jsonb_build_object('reference', x.reference, 'to_seller', to_seller, 'note', note_clean,
                             'result', result));
  return result;
end;
$$;

-- ---------------------------------------------------------------------------
-- Limits: a protected payment counts from the moment it's paid
-- ---------------------------------------------------------------------------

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
  )
$$;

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
     where s.status in ('held', 'sent', 'protected') and s.created_at >= since
  )
$$;

-- ---------------------------------------------------------------------------
-- Paying a link (3.05): M6's send_hold, with the sale as what it pays for
-- ---------------------------------------------------------------------------

-- held | protected | duplicate | not_approved | missing_reason | not_found |
-- self | for_not_found | request_closed | code_closed | sale_closed |
-- wrong_amount |
-- over_outstanding | split_bad | split_not_mutual | insufficient |
-- <money_may_move reason> | payee_<reason>, with the reference, when it
-- goes, and the balance after.
create or replace function public.send_hold(
  session_token_hash bytea, payee_cxid text, how_much bigint, memo_text text,
  why_given text, why_other_given text, key text, approval uuid, second_approval uuid,
  for_ref text, split_with text[]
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
  mrules public.mutual_rules;
  people uuid[] := '{}';
  one uuid;
  candidate text;
  share bigint;
  made_split uuid;
  sale public.safe_sales%rowtype;
  fee_now bigint;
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
    return query select case when exists (select 1 from public.safe_sales x where x.send_id = done.id)
                             then 'protected' else 'duplicate' end::text, done.reference, done.release_at,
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
       where x.reference = pays and x.requester = payee_id
         and (x.payer = s.user_id
              or exists (select 1 from public.request_helpers h where h.request_id = x.id and h.helper = s.user_id))
         for update;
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
          -- Pay me safely (M9): the seller's link, for its price exactly.
          select * into sale from public.safe_sales x where x.reference = pays and x.seller = payee_id for update;
          if sale.id is null then
            return query select 'for_not_found'::text, null::text, null::timestamptz, null::bigint;
            return;
          end if;
          if public.safe_status(sale) <> 'open' then
            return query select 'sale_closed'::text, null::text, null::timestamptz, null::bigint;
            return;
          end if;
          if how_much <> sale.price then
            return query select 'wrong_amount'::text, null::text, null::timestamptz, null::bigint;
            return;
          end if;
          -- The money is held until delivery: no scam question.
          needs_why := false;
        elsif public.code_status(code) <> 'live'
           or (code.mode = 'once' and exists (select 1 from public.sends x
                                               where x.code_id = code.id and x.status in ('held', 'sent'))) then
          return query select 'code_closed'::text, null::text, null::timestamptz, null::bigint;
          return;
        elsif code.amount is not null and how_much <> code.amount then
          return query select 'wrong_amount'::text, null::text, null::timestamptz, null::bigint;
          return;
        end if;
      end if;
    end if;
  end if;
  -- A split (SND 1.04): mutuals only, each once, never the payee, an
  -- equal share of at least a kobo each. Not with a payment for something.
  if coalesce(array_length(split_with, 1), 0) > 0 then
    mrules := public.mutual_rules_for(s.user_id);
    if pays is not null or array_length(split_with, 1) > mrules.split_most then
      return query select 'split_bad'::text, null::text, null::timestamptz, null::bigint;
      return;
    end if;
    foreach candidate in array split_with loop
      one := public.alias_resolve(candidate);
      if one is null or one in (s.user_id, payee_id) or one = any(people) then
        return query select 'split_bad'::text, null::text, null::timestamptz, null::bigint;
        return;
      end if;
      if not public.mutual_active(s.user_id, one) then
        return query select 'split_not_mutual'::text, null::text, null::timestamptz, null::bigint;
        return;
      end if;
      people := people || one;
    end loop;
    share := public.split_share(how_much, array_length(people, 1));
    if share < 1 then
      return query select 'split_bad'::text, null::text, null::timestamptz, null::bigint;
      return;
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
  fee_now := case when sale.id is not null then 0 else may.fee end;
  -- Pay me safely is free (decision 2): the price alone is enough.
  if may.outcome <> 'ok' and not (sale.id is not null and may.outcome = 'insufficient' and may.have >= how_much) then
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
                                   array[from_wallet, holding], array[-(how_much + fee_now), how_much + fee_now]);
  ref := public.send_new_reference();
  goes := now() + make_interval(secs => rules.undo_seconds);
  if sale.id is not null then
    -- Held until the seller sends it and the buyer confirms; back to the
    -- buyer if it isn't sent by then (RCV 3.05: "Ship by").
    goes := now() + make_interval(days => sale.send_days);
  end if;
  insert into public.sends (reference, payer, payee, amount, fee, note, why, why_other, pay_key,
                            from_wallet, to_wallet, hold_entry, device_id, release_at,
                            request_id, code_id, return_of, status)
  values (ref, s.user_id, payee_id, how_much, fee_now, memo_clean,
          case when needs_why then why_given end,
          case when needs_why and why_given = 'other' then why_clean end,
          key, from_wallet, public.wallet_of(payee_id), made, s.device_id, goes,
          req.id, code.id, orig.id, case when sale.id is not null then 'protected' else 'held' end);
  if array_length(people, 1) > 0 then
    insert into public.splits (send_id, payer, total)
    select x.id, s.user_id, how_much from public.sends x where x.pay_key = key
    returning id into made_split;
    insert into public.split_people (split_id, person, share, position)
    select made_split, people[i], share, i from generate_subscripts(people, 1) i;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'money.send_approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', fee_now, 'to', payee_id,
                             'method', first_method, 'second', second_method, 'for', pays), s.device_id);
  if sale.id is not null then
    update public.safe_sales
       set buyer = s.user_id, send_id = (select x.id from public.sends x where x.pay_key = key),
           paid_at = now(), ship_by = goes
     where id = sale.id;
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (s.user_id, payee_id, 'safe.paid',
            jsonb_build_object('reference', sale.reference, 'amount', how_much, 'from', s.user_id,
                               'item', sale.item, 'ship_by', goes), s.device_id);
  end if;
  return query select case when sale.id is not null then 'protected' else 'held' end::text, ref, goes,
                      (select a.balance from public.ledger_accounts a where a.id = from_wallet);
end;
$$;


-- ---------------------------------------------------------------------------
-- Alerts (M5): each side is told as the sale moves
-- ---------------------------------------------------------------------------

create function public.notify_from_safe_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := new.subject_id;
  d jsonb := new.details;
  other record;
  facts jsonb;
begin
  if owner is null or new.action not like 'safe.%' or new.action = 'safe.made' then
    return null;
  end if;
  select p.display_name, p.alias into other from public.profiles p
   where p.id = coalesce(d ->> 'from', d ->> 'to', d ->> 'by')::uuid;
  facts := jsonb_build_object('amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
                              'reference', d ->> 'reference', 'item', d ->> 'item');
  case new.action
    when 'safe.paid' then
      perform public.notify(owner, 'money_in', 'safe_paid', facts || jsonb_build_object('until', d ->> 'ship_by'));
    when 'safe.sent' then
      perform public.notify(owner, 'money_out', 'safe_sent', facts || jsonb_build_object('until', d ->> 'confirm_by'));
    when 'safe.problem' then
      perform public.notify(owner, 'disputes', 'safe_problem', facts);
    when 'safe.released' then
      perform public.notify(owner, 'money_in', 'safe_released', facts || jsonb_build_object('why', d ->> 'why'));
    when 'safe.paid_out' then
      -- The buyer said it arrived themselves: no need to tell them again.
      if d ->> 'why' <> 'confirmed' then
        perform public.notify(owner, 'money_out', 'safe_paid_out', facts || jsonb_build_object('why', d ->> 'why'));
      end if;
    when 'safe.returned' then
      perform public.notify(owner, 'money_in', 'safe_returned', facts || jsonb_build_object('why', d ->> 'why'));
    when 'safe.cancelled' then
      perform public.notify(owner, 'money_in', 'safe_cancelled', facts || jsonb_build_object('why', d ->> 'why'));
    when 'safe.waiting' then
      perform public.notify(owner, 'account', 'safe_waiting', facts);
    else
      null;
  end case;
  return null;
end;
$$;

create trigger audit_log_notify_safe after insert on public.audit_log
  for each row when (new.action like 'safe.%') execute function public.notify_from_safe_audit();

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.safe_rules_for(uuid),
  public.safe_status(public.safe_sales),
  public.safe_new_link(),
  public.safe_make(bytea, text, bigint, integer, text),
  public.safe_retire(bytea, text),
  public.safe_mark_sent(bytea, text, text, text),
  public.safe_finish(uuid, text, text, uuid),
  public.safe_settle_due(integer),
  public.safe_confirm(bytea, text),
  public.safe_problem(bytea, text, text, text),
  public.safe_view(bytea, text),
  public.safe_mine(bytea, integer),
  public.staff_safe_problems(bytea, integer),
  public.staff_safe_settle(bytea, text, boolean, text),
  public.notify_from_safe_audit(),
  public.receive_new_reference(),
  public.send_release_due(integer),
  public.settlements_waiting(bytea),
  public.ledger_sent_today(uuid),
  public.ledger_moved_since(uuid, timestamptz),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text, text[])
  from public, anon, authenticated, service_role;

grant execute on function
  public.safe_make(bytea, text, bigint, integer, text),
  public.safe_retire(bytea, text),
  public.safe_mark_sent(bytea, text, text, text),
  public.safe_confirm(bytea, text),
  public.safe_problem(bytea, text, text, text),
  public.safe_view(bytea, text),
  public.safe_mine(bytea, integer),
  public.staff_safe_problems(bytea, integer),
  public.staff_safe_settle(bytea, text, boolean, text),
  public.send_release_due(integer),
  public.settlements_waiting(bytea),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text, text[])
  to service_role;
