-- ===========================================================================
-- M13 · Ask X (AGX 1–4).
--
--   X reads; it never moves money. Its tools (src/lib/askx/tools.ts) use the
--   functions here and M4's, M10's and M14's, each taking only the session,
--   so X can never reach another person's data. This adds what X keeps:
--
--   askx_messages   the conversation, kept 30 days (Profile › Privacy clears it)
--   support_chats   "Talk to a person" (AGX 3.02): the chat passed on in full,
--                   for the team page until disputes (M16) can reply
--   goals           what you're keeping money for (AGX 4.03–4.04d); a payment
--                   that would leave you short is pointed out, never blocked
--   reminders       "Remind me on the day" (AGX 4.02)
--
--   Decisions (Ayora, 24 Nov 2026): an AI model (Claude) now, with Cyber X's
--   rules engine until the key is set; voice where the phone allows; the
--   team page receives "Talk to a person"; the money coach as drawn.
-- ===========================================================================

create table public.askx_messages (
  id bigint generated always as identity primary key,
  owner uuid not null references public.profiles (id) on delete cascade,
  role text not null check (role in ('you', 'x')),
  body text not null check (char_length(body) between 1 and 4000),
  cards jsonb not null default '[]'::jsonb check (jsonb_typeof(cards) = 'array'),
  voice boolean not null default false,
  created_at timestamptz not null default now()
);
create index askx_messages_owner on public.askx_messages (owner, id desc);
alter table public.askx_messages enable row level security;
revoke all on public.askx_messages from public, anon, authenticated;

-- How many questions a person can ask in a day (Lagos time): the model costs
-- money per question, and a loop shouldn't run up a bill.
create function public.askx_questions_a_day()
returns integer
language sql
immutable
set search_path = ''
as $$ select 60 $$;

-- AGX 1.02c: the conversation, oldest first (the last how_many).
create function public.askx_history(session_token_hash bytea, how_many integer)
returns table (id bigint, role text, body text, cards jsonb, voice boolean, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  if how_many is null or how_many not between 1 and 100 then
    raise exception 'Ask for 1 to 100.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select m.id, m.role, m.body, m.cards, m.voice, m.created_at from (
      select x.* from public.askx_messages x
       where x.owner = s.user_id and x.created_at > now() - interval '30 days'
       order by x.id desc limit how_many
    ) m order by m.id;
end;
$$;

-- A question and X's answer, kept together. ok | too_many (the day's cap).
create function public.askx_record(
  session_token_hash bytea, question text, answer text, answer_cards jsonb, by_voice boolean
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  asked integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if char_length(coalesce(question, '')) not between 1 and 4000
     or char_length(coalesce(answer, '')) not between 1 and 4000
     or jsonb_typeof(coalesce(answer_cards, '[]'::jsonb)) <> 'array' then
    raise exception 'A question and an answer.' using errcode = '22023';
  end if;
  select count(*) into asked from public.askx_messages m
   where m.owner = s.user_id and m.role = 'you'
     and m.created_at >= (select d.starts from public.essentials_day(s.user_id) d);
  if asked >= public.askx_questions_a_day() then
    return 'too_many';
  end if;
  insert into public.askx_messages (owner, role, body, voice) values (s.user_id, 'you', question, coalesce(by_voice, false));
  insert into public.askx_messages (owner, role, body, cards) values (s.user_id, 'x', answer, coalesce(answer_cards, '[]'::jsonb));
  return 'ok';
end;
$$;

-- How many questions are left today (asked before calling the model).
create function public.askx_questions_left(session_token_hash bytea)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return greatest(public.askx_questions_a_day() - (
    select count(*)::integer from public.askx_messages m
     where m.owner = s.user_id and m.role = 'you'
       and m.created_at >= (select d.starts from public.essentials_day(s.user_id) d)), 0);
end;
$$;

-- Profile › Privacy "Clear your Ask X conversation". Returns how many went.
create function public.askx_clear(session_token_hash bytea)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  gone integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  delete from public.askx_messages m where m.owner = s.user_id;
  get diagnostics gone = row_count;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'askx.cleared', jsonb_build_object('messages', gone), s.device_id);
  return gone;
end;
$$;

-- The daily job: anything older than 30 days goes.
create function public.askx_forget_old()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  gone integer;
begin
  delete from public.askx_messages m where m.created_at <= now() - interval '30 days';
  get diagnostics gone = row_count;
  return gone;
end;
$$;

-- AGX 2.01c: what went on bills, by category, between two moments.
create function public.askx_bill_spending(session_token_hash bytea, from_at timestamptz, until_at timestamptz)
returns table (category text, amount bigint, how_many integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select b.category, sum(p.amount + p.fee)::bigint, count(*)::integer
      from public.purchases p
      join public.billers b on b.code = p.provider
     where p.owner = s.user_id and p.kind = 'bill' and p.status in ('done', 'late')
       and p.created_at >= from_at and p.created_at < until_at
       and (public.duress_spendable(s.user_id) is null or p.amount + p.fee <= public.duress_spendable(s.user_id))
     group by b.category
     order by 2 desc;
end;
$$;

-- ---------------------------------------------------------------------------
-- AGX 3.02 · Talk to a person
-- ---------------------------------------------------------------------------

create table public.support_chats (
  id uuid primary key default gen_random_uuid(),
  -- SUP-6120
  reference text not null unique check (reference ~ '^SUP-[0-9]{4,8}$'),
  owner uuid references public.profiles (id) on delete set null,
  -- The chat, in full: [{role, body, at}], oldest first.
  transcript jsonb not null check (jsonb_typeof(transcript) = 'array'),
  status text not null default 'waiting' check (status in ('waiting', 'read')),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  read_by uuid references public.profiles (id) on delete set null
);
create index support_chats_waiting on public.support_chats (created_at) where status = 'waiting';
alter table public.support_chats enable row level security;
revoke all on public.support_chats from public, anon, authenticated;

-- AGX 3.02: the chat passed on, with a reference. One waiting at a time: a
-- second ask adds the newer messages to it.
create function public.askx_talk_to_person(session_token_hash bytea)
returns table (reference text, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  chat jsonb;
  open_one public.support_chats%rowtype;
  ref text;
  tries integer := 0;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'body', m.body, 'at', m.created_at) order by m.id), '[]'::jsonb)
    into chat
    from public.askx_messages m
   where m.owner = s.user_id and m.created_at > now() - interval '30 days';
  select * into open_one from public.support_chats c where c.owner = s.user_id and c.status = 'waiting'
   order by c.created_at desc limit 1 for update;
  if open_one.id is not null then
    update public.support_chats c set transcript = chat where c.id = open_one.id;
    return query select open_one.reference, open_one.created_at;
    return;
  end if;
  loop
    tries := tries + 1;
    ref := 'SUP-' || lpad(floor(random() * power(10, 4 + tries / 5))::bigint::text, 4 + tries / 5, '0');
    exit when not exists (select 1 from public.support_chats c where c.reference = ref);
  end loop;
  insert into public.support_chats (reference, owner, transcript) values (ref, s.user_id, chat)
  returning * into open_one;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'askx.person', jsonb_build_object('reference', ref), s.device_id);
  return query select open_one.reference, open_one.created_at;
end;
$$;

-- The team page: chats waiting, with who and the chat in full.
create function public.staff_support_chats(session_token_hash bytea)
returns table (reference text, cyberx_id text, display_name text, transcript jsonb, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.staff_session(session_token_hash);
  return query
    select c.reference, p.cyberx_id, p.display_name, c.transcript, c.created_at
      from public.support_chats c
      left join public.profiles p on p.id = c.owner
     where c.status = 'waiting'
     order by c.created_at
     limit 50;
end;
$$;

-- The team has read it (replying waits for M16). read | not_found.
create function public.staff_support_chat_read(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  update public.support_chats c set status = 'read', read_at = now(), read_by = staff
   where c.reference = ref and c.status = 'waiting';
  if not found then
    return 'not_found';
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, staff, 'staff.support_read', jsonb_build_object('reference', ref));
  return 'read';
end;
$$;

-- ---------------------------------------------------------------------------
-- AGX 4.03–4.04d · Goals (rule 8: they only remind)
-- ---------------------------------------------------------------------------

create table public.goals (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  label text not null check (char_length(btrim(label)) between 1 and 40),
  amount bigint not null check (amount > 0 and amount <= 100000000000),
  by_date date not null,
  created_at timestamptz not null default now()
);
create index goals_owner on public.goals (owner, by_date);
alter table public.goals enable row level security;
revoke all on public.goals from public, anon, authenticated;

-- AGX 4.04: the goals still ahead, and what you have now.
create function public.goals_mine(session_token_hash bytea)
returns table (id uuid, label text, amount bigint, by_date date, balance bigint, keep_total bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  today date;
  have bigint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  today := (select (now() at time zone r.time_zone)::date from public.app_state_rules_for(s.user_id) r);
  have := coalesce(public.duress_spendable(s.user_id),
                   (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id)));
  return query
    select g.id, g.label, g.amount, g.by_date, have,
           (select coalesce(sum(x.amount), 0)::bigint from public.goals x
             where x.owner = s.user_id and x.by_date >= today)
      from public.goals g
     where g.owner = s.user_id and g.by_date >= today
     order by g.by_date, g.created_at;
end;
$$;

-- AGX 4.03 Save goal and 4.04b Save changes. saved | too_many | invalid, with the id.
create function public.goal_save(session_token_hash bytea, which uuid, what text, how_much bigint, by_when date)
returns table (outcome text, goal uuid)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  today date;
  made uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  today := (select (now() at time zone r.time_zone)::date from public.app_state_rules_for(s.user_id) r);
  if char_length(btrim(coalesce(what, ''))) not between 1 and 40 or how_much is null or how_much <= 0
     or how_much > 100000000000 or by_when is null or by_when < today or by_when > today + 3660 then
    return query select 'invalid'::text, null::uuid;
    return;
  end if;
  if which is null then
    if (select count(*) from public.goals g where g.owner = s.user_id and g.by_date >= today) >= 10 then
      return query select 'too_many'::text, null::uuid;
      return;
    end if;
    insert into public.goals (owner, label, amount, by_date) values (s.user_id, btrim(what), how_much, by_when)
    returning id into made;
  else
    update public.goals g set label = btrim(what), amount = how_much, by_date = by_when
     where g.id = which and g.owner = s.user_id
    returning g.id into made;
    if made is null then
      return query select 'invalid'::text, null::uuid;
      return;
    end if;
  end if;
  return query select 'saved'::text, made;
end;
$$;

-- AGX 4.04c. removed | not_found.
create function public.goal_remove(session_token_hash bytea, which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  delete from public.goals g where g.id = which and g.owner = s.user_id;
  return case when found then 'removed' else 'not_found' end;
end;
$$;

-- Would a payment of this much leave you short of your goals? How short,
-- and of which (the soonest first). Nothing when it wouldn't.
create function public.goal_shortfall(session_token_hash bytea, how_much bigint)
returns table (short_by bigint, labels text[])
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  today date;
  have bigint;
  keep bigint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  today := (select (now() at time zone r.time_zone)::date from public.app_state_rules_for(s.user_id) r);
  have := coalesce(public.duress_spendable(s.user_id),
                   (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id)));
  select coalesce(sum(g.amount), 0) into keep from public.goals g where g.owner = s.user_id and g.by_date >= today;
  if keep = 0 or have - coalesce(how_much, 0) >= keep then
    return;
  end if;
  return query
    select (keep - (have - coalesce(how_much, 0)))::bigint,
           array(select g.label from public.goals g where g.owner = s.user_id and g.by_date >= today
                  order by g.by_date, g.created_at);
end;
$$;

-- ---------------------------------------------------------------------------
-- AGX 4.02 · Heads-ups and reminders
-- ---------------------------------------------------------------------------

create table public.reminders (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  payee uuid not null references public.profiles (id) on delete cascade,
  amount bigint not null check (amount > 0),
  note text,
  remind_on date not null,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  unique (owner, payee, remind_on)
);
alter table public.reminders enable row level security;
revoke all on public.reminders from public, anon, authenticated;

-- A payment last month to someone, on a day that's coming up in the next 5
-- days, not yet sent to them this month: "Rent is due in 5 days."
create function public.askx_headsups(session_token_hash bytea)
returns table (
  cyberx_id text, display_name text, alias text, amount bigint, note text, paid_on date, due_on date,
  balance bigint, reminded boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  zone text;
  today date;
  have bigint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  zone := (select r.time_zone from public.app_state_rules_for(s.user_id) r);
  today := (now() at time zone zone)::date;
  have := coalesce(public.duress_spendable(s.user_id),
                   (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(s.user_id)));
  return query
    with last_month as (
      select distinct on (x.payee) x.payee, x.amount, x.note, (x.created_at at time zone zone)::date as paid_on
        from public.sends x
       where x.payer = s.user_id and x.status = 'sent' and x.request_id is null and x.code_id is null
         and (x.created_at at time zone zone)::date >= (date_trunc('month', today) - interval '1 month')::date
         and (x.created_at at time zone zone)::date < date_trunc('month', today)::date
       order by x.payee, x.created_at desc
    )
    select p.cyberx_id, p.display_name, p.alias, l.amount, l.note, l.paid_on,
           (l.paid_on + interval '1 month')::date, have,
           exists (select 1 from public.reminders r where r.owner = s.user_id and r.payee = l.payee
                     and r.remind_on = (l.paid_on + interval '1 month')::date)
      from last_month l
      join public.profiles p on p.id = l.payee
     where (l.paid_on + interval '1 month')::date between today and today + 5
       and not exists (select 1 from public.sends y where y.payer = s.user_id and y.payee = l.payee
                         and y.status in ('held', 'sent', 'protected')
                         and (y.created_at at time zone zone)::date >= date_trunc('month', today)::date)
     order by 7
     limit 3;
end;
$$;

-- "Remind me on the day". set | not_found.
create function public.askx_remind(session_token_hash bytea, who text, how_much bigint, what text, on_day date)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  them uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select p.id into them from public.profiles p where p.cyberx_id = who and p.id <> s.user_id;
  if them is null or how_much is null or how_much <= 0 or on_day is null
     or on_day < (select (now() at time zone r.time_zone)::date from public.app_state_rules_for(s.user_id) r) then
    return 'not_found';
  end if;
  insert into public.reminders (owner, payee, amount, note, remind_on)
  values (s.user_id, them, how_much, left(what, 80), on_day)
  on conflict on constraint reminders_owner_payee_remind_on_key do nothing;
  return 'set';
end;
$$;

-- The daily job: today's reminders, as alerts. Returns how many were sent.
create function public.askx_reminders_run()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  due record;
  sent integer := 0;
begin
  for due in
    select r.id, r.owner, r.amount, r.note, p.display_name, p.alias, p.cyberx_id
      from public.reminders r
      join public.profiles p on p.id = r.payee
      join public.app_state_rules_for(r.owner) z on true
     where r.sent_at is null and r.remind_on <= (now() at time zone z.time_zone)::date
     for update of r skip locked
  loop
    perform public.notify(due.owner, 'money_out', 'payment_reminder',
                          jsonb_build_object('amount', due.amount, 'name', due.display_name, 'alias', due.alias,
                                             'note', due.note, 'cyberx_id', due.cyberx_id));
    update public.reminders set sent_at = now() where id = due.id;
    sent := sent + 1;
  end loop;
  return sent;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.askx_questions_a_day(),
  public.askx_history(bytea, integer),
  public.askx_record(bytea, text, text, jsonb, boolean),
  public.askx_questions_left(bytea),
  public.askx_clear(bytea),
  public.askx_forget_old(),
  public.askx_bill_spending(bytea, timestamptz, timestamptz),
  public.askx_talk_to_person(bytea),
  public.staff_support_chats(bytea),
  public.staff_support_chat_read(bytea, text),
  public.goals_mine(bytea),
  public.goal_save(bytea, uuid, text, bigint, date),
  public.goal_remove(bytea, uuid),
  public.goal_shortfall(bytea, bigint),
  public.askx_headsups(bytea),
  public.askx_remind(bytea, text, bigint, text, date),
  public.askx_reminders_run()
  from public, anon, authenticated, service_role;

grant execute on function
  public.askx_history(bytea, integer),
  public.askx_record(bytea, text, text, jsonb, boolean),
  public.askx_questions_left(bytea),
  public.askx_clear(bytea),
  public.askx_forget_old(),
  public.askx_bill_spending(bytea, timestamptz, timestamptz),
  public.askx_talk_to_person(bytea),
  public.staff_support_chats(bytea),
  public.staff_support_chat_read(bytea, text),
  public.goals_mine(bytea),
  public.goal_save(bytea, uuid, text, bigint, date),
  public.goal_remove(bytea, uuid),
  public.goal_shortfall(bytea, bigint),
  public.askx_headsups(bytea),
  public.askx_remind(bytea, text, bigint, text, date),
  public.askx_reminders_run()
  to service_role;
