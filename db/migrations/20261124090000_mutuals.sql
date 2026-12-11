-- ===========================================================================
-- M8 Mutuals and split (PRF 4, SND 1.04, 1.06b, 5.01, RCV 5.05, 6.01b, 6.03)
--
-- Ayora's decisions (22 Nov):
--   1. A request from someone who became your mutual less than 7 days ago
--      warns (RCV 6.01b).
--   2. Share onward (RCV 5.05) now: a mutual can pay a request you owe, for
--      you.
--   3. Recovery contacts wait for their own step (PRF 2.07 keeps its door).
--
--   Mutuals    two people who saved each other: one makes a connection
--              code (PRF 4.02, once, for 24 hours), the other enters it with
--              their alias (4.05), the first accepts (4.04). It lasts 1, 3
--              or 12 months from accepting, or has no end; either can end
--              it (4.07). Requests and split invites go only between
--              mutuals; requests already sent stay open when it ends.
--   Splits     the payer pays the whole amount; when the payment goes, each
--              mutual chosen gets a request for an equal share (the payer
--              keeps any odd kobo), "Shared payment" (RCV 6.03).
--   Paying for a mutual (5.05): the person asked shares the request with a
--              mutual, who can then pay it to the requester for them.
-- ===========================================================================

create table public.mutual_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- A connection code works once, for this long (PRF 4.02).
  code_hours integer not null check (code_hours between 1 and 168),
  -- The lengths a connection can have, in months (and "No end").
  lengths integer[] not null,
  -- RCV 6.01b: a mutual this new is new.
  new_days integer not null check (new_days between 0 and 365),
  -- The most people one payment can be split with.
  split_most integer not null check (split_most between 1 and 20),
  -- Wrong codes one person can try in a day before it stops them.
  wrong_codes_per_day integer not null check (wrong_codes_per_day > 0)
);
insert into public.mutual_rules values ('NG', 24, '{1,3,12}', 7, 9, 10);
alter table public.mutual_rules enable row level security;
revoke all on public.mutual_rules from public, anon, authenticated;

create function public.mutual_rules_for(person uuid)
returns public.mutual_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.mutual_rules r
    join public.profiles p on p.country_code = r.country_code
   where p.id = person
$$;

-- ---------------------------------------------------------------------------
-- Connection codes and connections (PRF 4)
-- ---------------------------------------------------------------------------

create table public.mutual_codes (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  -- "M4K7-Q2PX" (PRF 4.03).
  code text not null check (code ~ '^[0-9A-Z]{4}-[0-9A-Z]{4}$'),
  -- How long the connection lasts once accepted; null: no end.
  lasts_months integer check (lasts_months is null or lasts_months between 1 and 120),
  make_key text not null unique check (char_length(make_key) between 8 and 100),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_at timestamptz,
  used_by uuid references public.profiles (id) on delete set null
);
create unique index mutual_codes_unused on public.mutual_codes (code) where used_at is null;
create index mutual_codes_owner on public.mutual_codes (owner, created_at desc);

create table public.mutual_links (
  id uuid primary key default gen_random_uuid(),
  -- The code's owner, who accepts or declines (PRF 4.04).
  owner uuid not null references public.profiles (id) on delete cascade,
  -- Who entered the code (PRF 4.05).
  asker uuid not null references public.profiles (id) on delete cascade,
  code_id uuid references public.mutual_codes (id) on delete set null,
  lasts_months integer check (lasts_months is null or lasts_months between 1 and 120),
  status text not null default 'pending' check (status in ('pending', 'active', 'declined', 'ended')),
  asked_at timestamptz not null default now(),
  answered_at timestamptz,
  -- Null while it has no end.
  ends_at timestamptz,
  ended_at timestamptz,
  ended_by uuid references public.profiles (id) on delete set null,
  check (owner <> asker),
  check ((status = 'pending') = (answered_at is null))
);
-- One connection, asked or made, between any two people at a time.
create unique index mutual_links_pair on public.mutual_links
  (least(owner, asker), greatest(owner, asker)) where status in ('pending', 'active');
create index mutual_links_asker on public.mutual_links (asker, asked_at desc);
create index mutual_links_owner on public.mutual_links (owner, asked_at desc);

-- Wrong codes tried (a brake on guessing).
create table public.mutual_code_tries (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  tried_at timestamptz not null default now()
);
create index mutual_code_tries_user on public.mutual_code_tries (user_id, tried_at desc);

alter table public.mutual_codes enable row level security;
alter table public.mutual_links enable row level security;
alter table public.mutual_code_tries enable row level security;
revoke all on public.mutual_codes, public.mutual_links, public.mutual_code_tries
  from public, anon, authenticated;
comment on table public.mutual_links is 'Mutual connections (PRF 4). Server only.';

-- Are these two mutuals now? Internal.
create function public.mutual_active(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.mutual_links l
     where l.status = 'active'
       and least(l.owner, l.asker) = least(a, b) and greatest(l.owner, l.asker) = greatest(a, b)
       and (l.ends_at is null or l.ends_at > now())
  )
$$;

-- Since when (null when they aren't). Internal.
create function public.mutual_since(a uuid, b uuid)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select l.answered_at from public.mutual_links l
   where l.status = 'active'
     and least(l.owner, l.asker) = least(a, b) and greatest(l.owner, l.asker) = greatest(a, b)
     and (l.ends_at is null or l.ends_at > now())
   limit 1
$$;

create function public.mutual_new_code()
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
    for i in 1..8 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
      if i = 4 then
        made := made || '-';
      end if;
    end loop;
    exit when not exists (select 1 from public.mutual_codes c where c.code = made and c.used_at is null);
  end loop;
  return made;
end;
$$;

-- PRF 4.02's "Create code": made | duplicate | not_verified | bad_length.
create function public.mutual_code_make(session_token_hash bytea, lasts integer, key text)
returns table (outcome text, code text, expires_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  rules public.mutual_rules;
  done public.mutual_codes%rowtype;
  made text;
  ends timestamptz;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if key is null or char_length(key) not between 8 and 100 then
    raise exception 'A code needs a key.' using errcode = '22023';
  end if;
  select * into done from public.mutual_codes x where x.make_key = key;
  if done.id is not null then
    if done.owner <> s.user_id then
      raise exception 'Not yours.' using errcode = '42501';
    end if;
    return query select 'duplicate'::text, done.code, done.expires_at;
    return;
  end if;
  if coalesce((select l.tier from public.limits_for(s.user_id) l), 0) < 1 then
    return query select 'not_verified'::text, null::text, null::timestamptz;
    return;
  end if;
  rules := public.mutual_rules_for(s.user_id);
  if lasts is not null and not (lasts = any(rules.lengths)) then
    return query select 'bad_length'::text, null::text, null::timestamptz;
    return;
  end if;
  made := public.mutual_new_code();
  ends := now() + make_interval(hours => rules.code_hours);
  insert into public.mutual_codes (owner, code, lasts_months, make_key, expires_at)
  values (s.user_id, made, lasts, key, ends);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'mutual.code_made', jsonb_build_object('lasts', lasts), s.device_id);
  return query select 'made'::text, made, ends;
end;
$$;

-- PRF 4.05: an alias or Cyber X ID and their code. Checks only (4.05b,
-- 4.05c); asking is mutual_ask. ok | not_found | self | not_verified |
-- wrong_code | ran_out | already | too_many, with who it is and how long.
create function public.mutual_code_check(session_token_hash bytea, candidate text, typed_code text)
returns table (
  outcome text, cyberx_id text, alias text, display_name text, lasts_months integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  owner_id uuid;
  rules public.mutual_rules;
  c public.mutual_codes%rowtype;
  tidy text := upper(regexp_replace(coalesce(typed_code, ''), '\s', '', 'g'));
begin
  select * into s from public.session_unlocked(session_token_hash);
  if coalesce((select l.tier from public.limits_for(s.user_id) l), 0) < 1 then
    return query select 'not_verified'::text, null::text, null::text, null::text, null::int;
    return;
  end if;
  owner_id := public.alias_resolve(candidate);
  if owner_id is null then
    return query select 'not_found'::text, null::text, null::text, null::text, null::int;
    return;
  end if;
  if owner_id = s.user_id then
    return query select 'self'::text, null::text, null::text, null::text, null::int;
    return;
  end if;
  rules := public.mutual_rules_for(s.user_id);
  if (select count(*) from public.mutual_code_tries t
       where t.user_id = s.user_id and t.tried_at > now() - interval '1 day') >= rules.wrong_codes_per_day then
    return query select 'too_many'::text, p.cyberx_id, p.alias, p.display_name, null::int
      from public.profiles p where p.id = owner_id;
    return;
  end if;
  if tidy !~ '^[0-9A-Z]{4}-?[0-9A-Z]{4}$' then
    return query select 'wrong_code'::text, p.cyberx_id, p.alias, p.display_name, null::int
      from public.profiles p where p.id = owner_id;
    return;
  end if;
  if tidy !~ '-' then
    tidy := substr(tidy, 1, 4) || '-' || substr(tidy, 5, 4);
  end if;
  select * into c from public.mutual_codes x
   where x.owner = owner_id and x.code = tidy order by x.created_at desc limit 1;
  if c.id is null then
    insert into public.mutual_code_tries (user_id) values (s.user_id);
    return query select 'wrong_code'::text, p.cyberx_id, p.alias, p.display_name, null::int
      from public.profiles p where p.id = owner_id;
    return;
  end if;
  if exists (select 1 from public.mutual_links l
              where l.status in ('pending', 'active')
                and least(l.owner, l.asker) = least(owner_id, s.user_id)
                and greatest(l.owner, l.asker) = greatest(owner_id, s.user_id)
                and (l.status = 'pending' or l.ends_at is null or l.ends_at > now())) then
    return query select 'already'::text, p.cyberx_id, p.alias, p.display_name, c.lasts_months
      from public.profiles p where p.id = owner_id;
    return;
  end if;
  return query
    select case when c.used_at is not null or c.expires_at <= now() then 'ran_out' else 'ok' end,
           p.cyberx_id, p.alias, p.display_name, c.lasts_months
      from public.profiles p where p.id = owner_id;
end;
$$;

-- PRF 4.05's "Send request": asked, or why not (as mutual_code_check). The
-- code is used up, whatever happens next (it works once).
create function public.mutual_ask(session_token_hash bytea, candidate text, typed_code text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  checked record;
  owner_id uuid;
  c public.mutual_codes%rowtype;
  tidy text := upper(regexp_replace(coalesce(typed_code, ''), '\s', '', 'g'));
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into checked from public.mutual_code_check(session_token_hash, candidate, typed_code);
  if checked.outcome <> 'ok' then
    return checked.outcome;
  end if;
  owner_id := public.alias_resolve(candidate);
  if tidy !~ '-' then
    tidy := substr(tidy, 1, 4) || '-' || substr(tidy, 5, 4);
  end if;
  select * into c from public.mutual_codes x
   where x.owner = owner_id and x.code = tidy and x.used_at is null and x.expires_at > now()
   for update;
  if c.id is null then
    return 'ran_out';
  end if;
  -- An old connection that ran out or ended makes room for the new one.
  update public.mutual_links l set status = 'ended', ended_at = coalesce(l.ended_at, now())
   where l.status = 'active' and l.ends_at is not null and l.ends_at <= now()
     and least(l.owner, l.asker) = least(owner_id, s.user_id)
     and greatest(l.owner, l.asker) = greatest(owner_id, s.user_id);
  update public.mutual_codes set used_at = now(), used_by = s.user_id where id = c.id;
  insert into public.mutual_links (owner, asker, code_id, lasts_months)
  values (owner_id, s.user_id, c.id, c.lasts_months);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, owner_id, 'mutual.asked', jsonb_build_object('by', s.user_id), s.device_id);
  return 'asked';
end;
$$;

-- PRF 4.04: Accept or Decline. accepted | declined | not_found.
create function public.mutual_answer(session_token_hash bytea, link uuid, accept boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  l public.mutual_links%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into l from public.mutual_links x
   where x.id = link and x.owner = s.user_id and x.status = 'pending' for update;
  if l.id is null then
    return 'not_found';
  end if;
  if accept then
    update public.mutual_links
       set status = 'active', answered_at = now(),
           ends_at = case when lasts_months is null then null else now() + make_interval(months => lasts_months) end
     where id = l.id;
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (s.user_id, l.asker, 'mutual.accepted', jsonb_build_object('by', s.user_id), s.device_id);
    return 'accepted';
  end if;
  update public.mutual_links set status = 'declined', answered_at = now() where id = l.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'mutual.declined', jsonb_build_object('asker', l.asker), s.device_id);
  return 'declined';
end;
$$;

-- PRF 4.07: End connection. ended | not_found. The other person is told.
create function public.mutual_end(session_token_hash bytea, other_cxid text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  other_id uuid;
  l public.mutual_links%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  other_id := (select p.id from public.profiles p where p.cyberx_id = upper(btrim(coalesce(other_cxid, ''))));
  if other_id is null then
    return 'not_found';
  end if;
  select * into l from public.mutual_links x
   where x.status = 'active'
     and least(x.owner, x.asker) = least(other_id, s.user_id)
     and greatest(x.owner, x.asker) = greatest(other_id, s.user_id)
     for update;
  if l.id is null then
    return 'not_found';
  end if;
  update public.mutual_links set status = 'ended', ended_at = now(), ended_by = s.user_id where id = l.id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, other_id, 'mutual.ended', jsonb_build_object('by', s.user_id), s.device_id);
  return 'ended';
end;
$$;

-- PRF 4.01: mutuals (mutual), people asking to connect (asking: 4.01b)
-- and people asked, waiting (waiting: 4.01d).
create function public.mutuals_list(session_token_hash bytea)
returns table (
  kind text, link uuid, cyberx_id text, alias text, display_name text, lasts_months integer,
  asked_at timestamptz, since timestamptz, ends_at timestamptz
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
    select case when l.status = 'active' then 'mutual'
                when l.owner = s.user_id then 'asking'
                else 'waiting' end,
           l.id, p.cyberx_id, p.alias, p.display_name, l.lasts_months, l.asked_at, l.answered_at, l.ends_at
      from public.mutual_links l
      join public.profiles p on p.id = case when l.owner = s.user_id then l.asker else l.owner end
     where s.user_id in (l.owner, l.asker)
       and (l.status = 'pending' or (l.status = 'active' and (l.ends_at is null or l.ends_at > now())))
       and p.status <> 'closed'
     order by case when l.status = 'pending' and l.owner = s.user_id then 0 else 1 end,
              l.answered_at desc nulls last, l.asked_at desc;
end;
$$;

-- ---------------------------------------------------------------------------
-- Splits (SND 1.04, 1.06b, 5.01; RCV 6.03) and paying for a mutual (5.05)
-- ---------------------------------------------------------------------------

create table public.splits (
  id uuid primary key default gen_random_uuid(),
  send_id uuid not null unique references public.sends (id),
  payer uuid references public.profiles (id) on delete set null,
  total bigint not null check (total > 0),
  created_at timestamptz not null default now()
);
create table public.split_people (
  split_id uuid not null references public.splits (id) on delete cascade,
  person uuid references public.profiles (id) on delete set null,
  share bigint not null check (share > 0),
  position integer not null,
  primary key (split_id, position)
);
create table public.request_helpers (
  request_id uuid not null references public.money_requests (id) on delete cascade,
  helper uuid not null references public.profiles (id) on delete cascade,
  added_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (request_id, helper)
);
alter table public.money_requests add column split_id uuid references public.splits (id);
alter table public.splits enable row level security;
alter table public.split_people enable row level security;
alter table public.request_helpers enable row level security;
revoke all on public.splits, public.split_people, public.request_helpers from public, anon, authenticated;

-- Can this person see (and pay) this request? The two in it, or a mutual it
-- was shared with. Internal.
create function public.request_visible(person uuid, r public.money_requests)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select person in (r.requester, r.payer)
      or exists (select 1 from public.request_helpers h where h.request_id = r.id and h.helper = person)
$$;

-- The equal shares of a split: everyone the same, the payer keeps any odd
-- kobo (SND 5.01: You ₦8,333.34, John ₦8,333.33, Chidi ₦8,333.33).
create function public.split_share(total bigint, people integer)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select total / (people + 1)
$$;

-- The split's requests, made when the payment goes. Internal.
create function public.split_issue(send_row uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  sp public.splits%rowtype;
  p public.sends%rowtype;
  person record;
  rules public.receive_rules;
  ref text;
  words text;
begin
  select * into sp from public.splits x where x.send_id = send_row;
  if sp.id is null then
    return;
  end if;
  select * into p from public.sends x where x.id = send_row;
  rules := public.receive_rules_for(p.payer);
  words := left(coalesce(nullif(btrim(p.note), ''), 'Shared payment'), 60);
  for person in select x.person, x.share from public.split_people x
                 where x.split_id = sp.id and x.person is not null order by x.position loop
    ref := public.receive_new_reference();
    insert into public.money_requests (reference, requester, payer, amount, purpose, purpose_text,
                                       make_key, expires_at, split_id)
    values (ref, p.payer, person.person, person.share, 'shared_bill', words,
            'split:' || sp.id || ':' || person.person, now() + make_interval(days => rules.request_days), sp.id);
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (p.payer, person.person, 'request.made',
            jsonb_build_object('reference', ref, 'amount', person.share, 'from', p.payer,
                               'purpose', 'shared_bill', 'words', words, 'split', true,
                               'total', p.amount));
  end loop;
end;
$$;

-- The rest of a split's story for its people (RCV 6.03): the whole
-- payment, who it paid, and who's paying what.
create function public.split_view(session_token_hash bytea, ref text)
returns table (
  total bigint, note text, paying_name text, paying_alias text, payer_name text,
  person_name text, person_alias text, share bigint, paid boolean, is_me boolean, is_payer boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  r public.money_requests%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into r from public.money_requests x where x.reference = upper(btrim(coalesce(ref, '')));
  if r.id is null or r.split_id is null or not public.request_visible(s.user_id, r) then
    return;
  end if;
  return query
    with sp as (
      select x.*, y.amount as send_amount, y.note as send_note, y.payee as send_payee
        from public.splits x join public.sends y on y.id = x.send_id where x.id = r.split_id
    )
    -- The payer first: their own share, paid with the payment.
    select sp.send_amount, sp.send_note, pp.display_name, pp.alias, pa.display_name,
           pa.display_name, pa.alias,
           (sp.send_amount - coalesce((select sum(z.share) from public.split_people z where z.split_id = sp.id), 0))::bigint,
           true, pa.id = s.user_id, true
      from sp
      left join public.profiles pp on pp.id = sp.send_payee
      left join public.profiles pa on pa.id = sp.payer
    union all
    select sp.send_amount, sp.send_note, pp.display_name, pp.alias, pa.display_name,
           pr.display_name, pr.alias, z.share,
           coalesce((select q.status = 'paid' from public.money_requests q
                      where q.split_id = sp.id and q.payer = z.person limit 1), false),
           z.person = s.user_id, false
      from sp
      join public.split_people z on z.split_id = sp.id
      left join public.profiles pr on pr.id = z.person
      left join public.profiles pp on pp.id = sp.send_payee
      left join public.profiles pa on pa.id = sp.payer;
end;
$$;

-- RCV 6.01b's facts about a request beyond request_state: since when the
-- viewer and the requester have been mutuals, and whose request it is
-- when a mutual shared it with the viewer (5.05).
create function public.request_context(session_token_hash bytea, ref text)
returns table (mutual_since timestamptz, mutuals boolean, for_name text, for_alias text, split boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  r public.money_requests%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into r from public.money_requests x where x.reference = upper(btrim(coalesce(ref, '')));
  if r.id is null or not public.request_visible(s.user_id, r) then
    return;
  end if;
  return query
    select public.mutual_since(s.user_id, case when r.requester = s.user_id then r.payer else r.requester end),
           public.mutual_active(s.user_id, case when r.requester = s.user_id then r.payer else r.requester end),
           case when s.user_id not in (r.requester, r.payer) then p.display_name end,
           case when s.user_id not in (r.requester, r.payer) then p.alias end,
           r.split_id is not null
      from public.profiles p where p.id = r.payer;
end;
$$;

-- RCV 5.05's "Share": a request you owe, passed to a mutual to pay for you.
-- shared | already | not_mutual | not_found | self | closed.
create function public.request_share(session_token_hash bytea, ref text, helper_candidate text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  r public.money_requests%rowtype;
  helper_id uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into r from public.money_requests x
   where x.reference = upper(btrim(coalesce(ref, ''))) and x.payer = s.user_id;
  if r.id is null then
    return 'not_found';
  end if;
  if public.request_status(r) <> 'open' then
    return 'closed';
  end if;
  helper_id := public.alias_resolve(helper_candidate);
  if helper_id is null then
    return 'not_found';
  end if;
  if helper_id in (s.user_id, r.requester) then
    return 'self';
  end if;
  if not public.mutual_active(s.user_id, helper_id) then
    return 'not_mutual';
  end if;
  insert into public.request_helpers (request_id, helper, added_by) values (r.id, helper_id, s.user_id)
  on conflict do nothing;
  if not found then
    return 'already';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, helper_id, 'request.shared',
          jsonb_build_object('reference', r.reference, 'amount', public.request_outstanding(r.id),
                             'by', s.user_id), s.device_id);
  return 'shared';
end;
$$;
-- ---------------------------------------------------------------------------
-- Requests go only between mutuals; a mutual a request was shared with sees
-- it too (5.05)
-- ---------------------------------------------------------------------------

-- made | duplicate | not_verified | not_found | self | payer_unverified |
-- not_mutual | too_many, with the reference.
create or replace function public.request_make(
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
  -- Only mutuals can ask each other (M8; a stranger can't drop a request on you).
  if not public.mutual_active(s.user_id, payer_id) then
    return query select 'not_mutual'::text, null::text;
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

create or replace function public.request_state(session_token_hash bytea, ref text)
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
       and public.request_visible(s.user_id, r);
end;
$$;

create or replace function public.request_payments(session_token_hash bytea, ref text)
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
     where r.reference = upper(btrim(ref)) and public.request_visible(s.user_id, r)
     order by x.done_at desc;
end;
$$;

create or replace function public.settlements(session_token_hash bytea)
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
           greatest(public.request_outstanding(r.id), 0), r.purpose, r.purpose_text,
           -- Shared by a mutual (5.05): whose it is.
           case when r.payer <> s.user_id then 'For ' || coalesce(o.display_name, '@' || o.alias, 'a mutual') end,
           r.created_at
      from public.money_requests r
      left join public.profiles p on p.id = r.requester
      left join public.profiles o on o.id = r.payer
     where (r.payer = s.user_id
            or exists (select 1 from public.request_helpers h where h.request_id = r.id and h.helper = s.user_id))
       and public.request_status(r) = 'open'
    union all
    (select 'recalled'::text, x.reference, p.display_name, p.alias, x.amount,
            null::text, null::text, x.note, x.done_at
       from public.sends x
       left join public.profiles p on p.id = x.payer
      where x.payee = s.user_id and x.status = 'undone' and x.done_at > now() - interval '1 day'
      order by x.done_at desc limit 1);
end;
$$;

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
             and public.request_status(r) = 'open');
end;
$$;

-- ---------------------------------------------------------------------------
-- Paying with a split, or a request shared with you: M6/M7's send_hold,
-- told who it's split with (split_with: aliases or Cyber X IDs)
-- ---------------------------------------------------------------------------

drop function public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text);

-- held | duplicate | not_approved | missing_reason | not_found | self |
-- for_not_found | request_closed | code_closed | wrong_amount |
-- over_outstanding | split_bad | split_not_mutual | insufficient |
-- <money_may_move reason> | payee_<reason>, with the reference, when it
-- goes, and the balance after.
create function public.send_hold(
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
  if array_length(people, 1) > 0 then
    insert into public.splits (send_id, payer, total)
    select x.id, s.user_id, how_much from public.sends x where x.pay_key = key
    returning id into made_split;
    insert into public.split_people (split_id, person, share, position)
    select made_split, people[i], share, i from generate_subscripts(people, 1) i;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'money.send_approved',
          jsonb_build_object('reference', ref, 'amount', how_much, 'fee', may.fee, 'to', payee_id,
                             'method', first_method, 'second', second_method, 'for', pays), s.device_id);
  return query select 'held'::text, ref, goes,
                      (select a.balance from public.ledger_accounts a where a.id = from_wallet);
end;
$$;

-- Finishes one held payment; a split's requests go out as it does.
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
      -- A split's people get their requests as it goes (SND 1.06b).
      perform public.split_issue(p.id);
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

-- Alerts (M5): connections, split invites and requests shared with you.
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
      perform public.notify(owner, 'requests',
        case when (d ->> 'split')::boolean then 'split_invite' else 'request_received' end, jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
        'reference', d ->> 'reference', 'purpose', d ->> 'purpose', 'words', d ->> 'words'));
    when 'request.shared' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'by')::uuid;
      perform public.notify(owner, 'requests', 'request_shared', jsonb_build_object(
        'amount', d -> 'amount', 'name', other.display_name, 'alias', other.alias,
        'reference', d ->> 'reference'));
    when 'mutual.asked' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'by')::uuid;
      perform public.notify(owner, 'mutuals', 'mutual_request',
        jsonb_build_object('name', other.display_name, 'alias', other.alias));
    when 'mutual.accepted' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'by')::uuid;
      perform public.notify(owner, 'mutuals', 'mutual_accepted',
        jsonb_build_object('name', other.display_name, 'alias', other.alias));
    when 'mutual.ended' then
      select p.display_name, p.alias into other from public.profiles p where p.id = (d ->> 'by')::uuid;
      perform public.notify(owner, 'mutuals', 'mutual_ended',
        jsonb_build_object('name', other.display_name, 'alias', other.alias));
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
  public.mutual_rules_for(uuid),
  public.mutual_active(uuid, uuid),
  public.mutual_since(uuid, uuid),
  public.mutual_new_code(),
  public.mutual_code_make(bytea, integer, text),
  public.mutual_code_check(bytea, text, text),
  public.mutual_ask(bytea, text, text),
  public.mutual_answer(bytea, uuid, boolean),
  public.mutual_end(bytea, text),
  public.mutuals_list(bytea),
  public.request_visible(uuid, public.money_requests),
  public.split_share(bigint, integer),
  public.split_issue(uuid),
  public.split_view(bytea, text),
  public.request_context(bytea, text),
  public.request_share(bytea, text, text),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text, text[])
  from public, anon, authenticated, service_role;

grant execute on function
  public.mutual_code_make(bytea, integer, text),
  public.mutual_code_check(bytea, text, text),
  public.mutual_ask(bytea, text, text),
  public.mutual_answer(bytea, uuid, boolean),
  public.mutual_end(bytea, text),
  public.mutuals_list(bytea),
  public.split_view(bytea, text),
  public.request_context(bytea, text),
  public.request_share(bytea, text, text),
  public.send_hold(bytea, text, bigint, text, text, text, text, uuid, uuid, text, text[])
  to service_role;
