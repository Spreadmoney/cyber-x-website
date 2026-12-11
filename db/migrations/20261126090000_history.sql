-- ===========================================================================
-- M14 · History and search (TXN, SRC).
--
--   Every payment appears once, the same on both phones: the payer sees it
--   from the moment it's approved, the payee from the moment it starts
--   arriving (a payment declined or taken back before then never reached
--   them, so they never see it). Test money, M4's transfers and code fees
--   are there too.
--
--   Transactions   All (TXN 1.01), filtered (1.03), searched (1.02)
--   Obligations    requests, to you or from you (1.01b)
--   Shared         split payments (1.01c)
--   Details        one payment (2.01), its receipt (2.02), a statement (2.03)
--   Receipts       anyone can check a receipt's reference (decision 2): real
--                  or not, the amount, the date and initials only
--   Search         people you've dealt with (SRC 1.02)
--
--   Under the duress PIN (M4) nothing larger than the small balance shows,
--   as on Home and Wallet.
--
--   Decisions (Ayora, 25 Nov 2026): statements as PDF and CSV; the receipt
--   check shows no names; recent searches stay on the phone; "Report an
--   issue" opens Support until disputes (M16).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- One list for one person
-- ---------------------------------------------------------------------------

-- kind: sent | received | test_money | transfer | code_fee
-- for_kind: request | split | code | return | safe | split_paid (a payment I split) | null
create function public.history_rows(person uuid)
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
$$;

-- Does a row match a filter? direction: all | in | out. kinds: any of sent,
-- received, obligations, other (test money, transfers, fees); empty: all.
create function public.history_matches(
  h_kind text, h_amount bigint, h_fee bigint, h_memo text, h_key text, h_for_kind text, h_for_ref text,
  other_name text, other_alias text, direction text, kinds text[], q text
)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  money_in boolean := h_kind = 'received' or h_kind = 'test_money' or (h_kind = 'transfer' and h_amount > 0);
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
     or (h_kind = 'test_money' and position(wanted in 'test money') > 0) then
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

-- TXN 1.01–1.03: newest first, a page at a time (before: the last row's
-- time and key).
create function public.history_list(
  session_token_hash bytea, direction text, kinds text[], from_at timestamptz, until_at timestamptz,
  q text, before_at timestamptz, before_key text, how_many integer
)
returns table (
  key text, kind text, status text, amount bigint, fee bigint, memo text, at timestamptz,
  done_at timestamptz, for_kind text, for_ref text, other_cxid text, other_name text, other_alias text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  shown bigint;
begin
  if how_many is null or how_many not between 1 and 200
     or coalesce(direction, 'all') not in ('all', 'in', 'out')
     or char_length(coalesce(q, '')) > 60 then
    raise exception 'Ask for 1 to 200, with a known direction and a short search.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  shown := public.duress_spendable(s.user_id);
  return query
    select h.key, h.kind, h.status, h.amount, h.fee, h.memo, h.at, h.done_at, h.for_kind, h.for_ref,
           p.cyberx_id, p.display_name, p.alias
      from public.history_rows(s.user_id) h
      left join public.profiles p on p.id = h.other
     where (from_at is null or h.at >= from_at)
       and (until_at is null or h.at < until_at)
       and (before_at is null or (h.at, h.key) < (before_at, before_key))
       and (shown is null or abs(h.amount) + h.fee <= shown)
       and public.history_matches(h.kind, h.amount, h.fee, h.memo, h.key, h.for_kind, h.for_ref, p.display_name, p.alias, coalesce(direction, 'all'), kinds, q)
     order by h.at desc, h.key desc
     limit how_many;
end;
$$;

-- TXN 1.03's "2 transactions · ₦30,050.00 out": what's gone or arrived.
create function public.history_totals(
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
                             else 0 end), 0)::bigint,
           coalesce(sum(case when h.kind = 'sent' and h.status in ('held', 'sent', 'protected') then h.amount + h.fee
                             when h.kind in ('transfer', 'code_fee') and h.amount < 0 then -h.amount
                             else 0 end), 0)::bigint
      from public.history_rows(s.user_id) h
      left join public.profiles p on p.id = h.other
     where (from_at is null or h.at >= from_at)
       and (until_at is null or h.at < until_at)
       and (shown is null or abs(h.amount) + h.fee <= shown)
       and public.history_matches(h.kind, h.amount, h.fee, h.memo, h.key, h.for_kind, h.for_ref, p.display_name, p.alias, coalesce(direction, 'all'), kinds, q);
end;
$$;

-- TXN 2.03: a statement, oldest first (at most 5,000 rows).
create function public.history_statement(session_token_hash bytea, from_at timestamptz, until_at timestamptz)
returns table (
  key text, kind text, status text, amount bigint, fee bigint, memo text, at timestamptz,
  for_kind text, for_ref text, other_cxid text, other_name text, other_alias text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  shown bigint;
begin
  if from_at is null or until_at is null or until_at <= from_at or until_at - from_at > interval '370 days' then
    raise exception 'A statement covers up to a year.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  shown := public.duress_spendable(s.user_id);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'history.statement',
          jsonb_build_object('from', from_at, 'until', until_at), s.device_id);
  return query
    select h.key, h.kind, h.status, h.amount, h.fee, h.memo, h.at, h.for_kind, h.for_ref,
           p.cyberx_id, p.display_name, p.alias
      from public.history_rows(s.user_id) h
      left join public.profiles p on p.id = h.other
     where h.at >= from_at and h.at < until_at
       and (shown is null or abs(h.amount) + h.fee <= shown)
     order by h.at, h.key
     limit 5000;
end;
$$;

-- ---------------------------------------------------------------------------
-- One payment (TXN 2.01) and its receipt (2.02)
-- ---------------------------------------------------------------------------

create function public.history_payment(session_token_hash bytea, ref text)
returns table (
  reference text, role text, status text, refused_reason text, amount bigint, fee bigint, note text,
  created_at timestamptz, release_at timestamptz, done_at timestamptz, for_kind text, for_ref text,
  returned bigint, other_cxid text, other_name text, other_alias text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  shown bigint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  shown := public.duress_spendable(s.user_id);
  return query
    select h.key, case when h.kind = 'sent' then 'payer' else 'payee' end, h.status, x.refused_reason,
           h.amount, h.fee, h.memo, x.created_at, x.release_at, h.done_at, h.for_kind, h.for_ref,
           (select coalesce(sum(b.amount), 0)::bigint from public.sends b
             where b.return_of = x.id and b.status in ('held', 'sent')),
           p.cyberx_id, p.display_name, p.alias
      from public.history_rows(s.user_id) h
      join public.sends x on x.reference = h.key
      left join public.profiles p on p.id = h.other
     where h.key = upper(btrim(coalesce(ref, '')))
       and h.kind in ('sent', 'received')
       and (shown is null or h.amount + h.fee <= shown);
end;
$$;

-- "A. O.": what the receipt check shows of a name.
create function public.name_initials(full_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(string_agg(upper(left(w, 1)) || '.', ' ' order by n), '')
    from (select w, n from regexp_split_to_table(btrim(coalesce(full_name, '')), '\s+') with ordinality t(w, n)
           where w <> '' order by n limit 2) words
$$;

-- "Verify this receipt at cyberx.ng/r/DX-9920-4471" (decision 2): anyone,
-- signed in or not. Real or not, the amount, when, and initials only.
create function public.receipt_check(ref text)
returns table (outcome text, amount bigint, done_at timestamptz, from_initials text, to_initials text)
language sql
stable
security definer
set search_path = ''
as $$
  select 'real'::text, x.amount, x.done_at, public.name_initials(a.display_name), public.name_initials(b.display_name)
    from public.sends x
    left join public.profiles a on a.id = x.payer
    left join public.profiles b on b.id = x.payee
   where x.reference = upper(btrim(coalesce(ref, ''))) and x.status = 'sent'
  union all
  select 'not_found', null, null, null, null
   where not exists (select 1 from public.sends x where x.reference = upper(btrim(coalesce(ref, ''))) and x.status = 'sent')
$$;

-- ---------------------------------------------------------------------------
-- Obligations (TXN 1.01b) and shared payments (1.01c)
-- ---------------------------------------------------------------------------

create function public.history_obligations(session_token_hash bytea, how_many integer)
returns table (
  reference text, mine boolean, status text, amount bigint, paid bigint, purpose text, purpose_text text,
  created_at timestamptz, closed_at timestamptz, split boolean, other_name text, other_alias text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  shown bigint;
begin
  if how_many is null or how_many not between 1 and 200 then
    raise exception 'Ask for 1 to 200.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  shown := public.duress_spendable(s.user_id);
  return query
    select r.reference, r.requester = s.user_id, public.request_status(r), r.amount, r.paid, r.purpose,
           r.purpose_text, r.created_at, r.closed_at, r.split_id is not null, p.display_name, p.alias
      from public.money_requests r
      left join public.profiles p on p.id = case when r.requester = s.user_id then r.payer else r.requester end
     where (r.requester = s.user_id or r.payer = s.user_id
            or exists (select 1 from public.request_helpers h where h.request_id = r.id and h.helper = s.user_id))
       and (shown is null or r.amount <= shown)
     order by r.created_at desc
     limit how_many;
end;
$$;

create function public.history_shared(session_token_hash bytea, how_many integer)
returns table (
  payment text, payer_mine boolean, payer_name text, payer_alias text, note text, created_at timestamptz,
  total bigint, people integer, paid integer, my_share bigint, my_paid boolean, my_request text,
  names text[]
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  shown bigint;
begin
  if how_many is null or how_many not between 1 and 200 then
    raise exception 'Ask for 1 to 200.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  shown := public.duress_spendable(s.user_id);
  return query
    select x.reference, sp.payer = s.user_id, pp.display_name, pp.alias, x.note, sp.created_at, sp.total,
           (select count(*)::int + 1 from public.split_people q where q.split_id = sp.id),
           1 + (select count(*)::int from public.money_requests r
                 where r.split_id = sp.id and public.request_status(r) = 'paid'),
           (case when sp.payer = s.user_id
                 then sp.total - (select coalesce(sum(q.share), 0) from public.split_people q where q.split_id = sp.id)
                 else (select q.share from public.split_people q where q.split_id = sp.id and q.person = s.user_id limit 1) end)::bigint,
           sp.payer = s.user_id
             or exists (select 1 from public.money_requests r
                         where r.split_id = sp.id and r.payer = s.user_id and public.request_status(r) = 'paid'),
           (select r.reference from public.money_requests r where r.split_id = sp.id and r.payer = s.user_id limit 1),
           array(select coalesce(pr.display_name, '@' || pr.alias, 'Cyber X')
                   from (select sp.payer as who, 0 as n
                         union all select q.person, q.position from public.split_people q where q.split_id = sp.id) everyone
                   left join public.profiles pr on pr.id = everyone.who
                  order by everyone.n limit 3)
      from public.splits sp
      join public.sends x on x.id = sp.send_id and x.status = 'sent'
      left join public.profiles pp on pp.id = sp.payer
     where (sp.payer = s.user_id or exists (select 1 from public.split_people q where q.split_id = sp.id and q.person = s.user_id))
       and (shown is null or sp.total <= shown)
     order by sp.created_at desc
     limit how_many;
end;
$$;

-- ---------------------------------------------------------------------------
-- Search (SRC 1.02): people you've dealt with
-- ---------------------------------------------------------------------------

create function public.search_people(session_token_hash bytea, q text)
returns table (cyberx_id text, display_name text, alias text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wanted text := lower(ltrim(btrim(coalesce(q, '')), '@'));
begin
  if char_length(wanted) not between 1 and 60 then
    return;
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select p.cyberx_id, p.display_name, p.alias
      from public.profiles p
     where p.id in (
             select x.payee from public.sends x where x.payer = s.user_id and x.status = 'sent'
             union select x.payer from public.sends x where x.payee = s.user_id and x.status = 'sent'
             union select b.payee from public.beneficiaries b where b.user_id = s.user_id
             union select case when l.owner = s.user_id then l.asker else l.owner end
                     from public.mutual_links l
                    where l.status = 'active' and s.user_id in (l.owner, l.asker))
       and p.id <> s.user_id
       and (position(wanted in lower(coalesce(p.display_name, ''))) > 0
            or position(wanted in lower(coalesce(p.alias, ''))) > 0
            or lower(p.cyberx_id) = wanted)
     order by p.display_name nulls last
     limit 5;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.history_rows(uuid),
  public.history_matches(text, bigint, bigint, text, text, text, text, text, text, text, text[], text),
  public.history_list(bytea, text, text[], timestamptz, timestamptz, text, timestamptz, text, integer),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.history_statement(bytea, timestamptz, timestamptz),
  public.history_payment(bytea, text),
  public.name_initials(text),
  public.receipt_check(text),
  public.history_obligations(bytea, integer),
  public.history_shared(bytea, integer),
  public.search_people(bytea, text)
  from public, anon, authenticated, service_role;

grant execute on function
  public.history_list(bytea, text, text[], timestamptz, timestamptz, text, timestamptz, text, integer),
  public.history_totals(bytea, text, text[], timestamptz, timestamptz, text),
  public.history_statement(bytea, timestamptz, timestamptz),
  public.history_payment(bytea, text),
  public.receipt_check(text),
  public.history_obligations(bytea, integer),
  public.history_shared(bytea, integer),
  public.search_people(bytea, text)
  to service_role;
