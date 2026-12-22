-- ===========================================================================
-- M13 · Ask X: chats, and nothing lost to a timeout (Ayora, 8 Dec 2026).
--
--   "Let X have chat history and new chat option....and let connection
--   timeouts not cause X to lose data."
--
--   Until now X kept one conversation, and "New conversation" deleted it.
--   A question and its answer were also kept together, only once X had
--   answered: a slow line in between lost both.
--
--   askx_chats      a person's chats, each named after its first question.
--                   Kept 30 days from their last message, as before.
--   askx_messages   each message now belongs to a chat. A question is kept
--                   the moment it's asked, under the key the phone gave it,
--                   so asking it again (a retry after a timeout) finds the
--                   same question, and its answer if X had already given
--                   one. The answer is kept when it arrives.
--
--   Nothing here moves money. Every function takes only the session, so a
--   chat is only ever its owner's.
-- ===========================================================================

create table public.askx_chats (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  -- The first question, shortened: what the person typed, shown only to them.
  title text not null check (char_length(title) between 1 and 80),
  created_at timestamptz not null default now(),
  -- When it was last asked or answered in: the clock's time, not the
  -- transaction's, so two chats touched in one go still have an order.
  last_at timestamptz not null default now()
);
create index askx_chats_owner on public.askx_chats (owner, last_at desc);
alter table public.askx_chats enable row level security;
revoke all on public.askx_chats from public, anon, authenticated;

alter table public.askx_messages
  add column chat uuid references public.askx_chats (id) on delete cascade,
  -- A question's own key, made on the phone: asked twice, kept once.
  add column ask_key uuid,
  -- For X's message: the question it answers. One answer a question.
  add column answers bigint references public.askx_messages (id) on delete cascade;
create unique index askx_messages_ask_key on public.askx_messages (owner, ask_key)
  where ask_key is not null;
create unique index askx_messages_answers on public.askx_messages (answers)
  where answers is not null;
create index askx_messages_chat on public.askx_messages (chat, id);

-- A chat's name from its first question: one line, 60 characters at most.
create function public.askx_title(question text)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(nullif(left(btrim(regexp_replace(coalesce(question, ''), '\s+', ' ', 'g')), 60), ''), 'New chat')
$$;

-- What's already kept becomes one chat a person, named after its first
-- question, and each of X's messages is tied to the question before it.
insert into public.askx_chats (owner, title, created_at, last_at)
select m.owner,
       public.askx_title((select q.body from public.askx_messages q
                           where q.owner = m.owner and q.role = 'you' order by q.id limit 1)),
       min(m.created_at), max(m.created_at)
  from public.askx_messages m
 group by m.owner;
update public.askx_messages m set chat = c.id from public.askx_chats c where c.owner = m.owner;
with paired as (
  select m.id, m.role, lag(m.id) over w as before_id, lag(m.role) over w as before_role
    from public.askx_messages m
  window w as (partition by m.owner order by m.id)
)
update public.askx_messages x set answers = p.before_id
  from paired p
 where p.id = x.id and p.role = 'x' and p.before_role = 'you';
alter table public.askx_messages alter column chat set not null;

-- How many questions a person has asked today (the day's cap counts
-- questions, answered or not; asking the same one again isn't another).
create function public.askx_asked_today(who uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from public.askx_messages m
   where m.owner = who and m.role = 'you'
     and m.created_at >= (select d.starts from public.essentials_day(who) d)
$$;

-- ---------------------------------------------------------------------------
-- The chats, and one chat
-- ---------------------------------------------------------------------------

-- Your chats with anything in them from the last 30 days, newest first.
create function public.askx_chats_mine(session_token_hash bytea, how_many integer)
returns table (id uuid, title text, last_at timestamptz, questions integer)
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
    select c.id, c.title, c.last_at,
           (select count(*)::integer from public.askx_messages m
             where m.chat = c.id and m.role = 'you' and m.created_at > now() - interval '30 days')
      from public.askx_chats c
     where c.owner = s.user_id
       and exists (select 1 from public.askx_messages m
                    where m.chat = c.id and m.created_at > now() - interval '30 days')
     order by c.last_at desc, c.created_at desc
     limit how_many;
end;
$$;

-- One chat of yours, oldest first (its last how_many messages). With no
-- chat named: the one you used last. Nothing for a chat that isn't yours.
-- A question says whether X has answered it yet.
create function public.askx_chat(session_token_hash bytea, which uuid, how_many integer)
returns table (
  chat uuid, title text, id bigint, role text, body text, cards jsonb, voice boolean,
  created_at timestamptz, ask_key uuid, answered boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wanted uuid := which;
begin
  if how_many is null or how_many not between 1 and 100 then
    raise exception 'Ask for 1 to 100.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  if wanted is null then
    select c.id into wanted from public.askx_chats c
     where c.owner = s.user_id
       and exists (select 1 from public.askx_messages m
                    where m.chat = c.id and m.created_at > now() - interval '30 days')
     order by c.last_at desc, c.created_at desc limit 1;
  end if;
  return query
    select m.chat, c.title, m.id, m.role, m.body, m.cards, m.voice, m.created_at, m.ask_key,
           m.role = 'x' or exists (select 1 from public.askx_messages a where a.answers = m.id)
      from (
        select x.* from public.askx_messages x
         where x.chat = wanted and x.owner = s.user_id
           and x.created_at > now() - interval '30 days'
         order by x.id desc limit how_many
      ) m
      join public.askx_chats c on c.id = m.chat
     order by m.id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Asking and answering, each kept as it happens
-- ---------------------------------------------------------------------------

-- A question, kept now. `which` is the chat, or null to start a new one.
-- `key` is the question's own, from the phone: the same key again finds the
-- same question, and X's answer if it already has one.
--   asked      kept (or already kept), waiting for X
--   answered   already answered: here is the answer
--   too_many   the day's cap
--   not_found  not a chat of yours
create function public.askx_ask(
  session_token_hash bytea, which uuid, key uuid, question text, by_voice boolean
)
returns table (outcome text, chat uuid, question_id bigint, answer text, answer_cards jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  q public.askx_messages%rowtype;
  a public.askx_messages%rowtype;
  into_chat uuid := which;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if key is null or char_length(coalesce(question, '')) not between 1 and 4000 then
    raise exception 'A question and its key.' using errcode = '22023';
  end if;
  for attempt in 1..2 loop
    select * into q from public.askx_messages m where m.owner = s.user_id and m.ask_key = key;
    if q.id is not null then
      select * into a from public.askx_messages x where x.answers = q.id;
      return query select case when a.id is null then 'asked' else 'answered' end,
                          q.chat, q.id, a.body, a.cards;
      return;
    end if;
    if public.askx_asked_today(s.user_id) >= public.askx_questions_a_day() then
      return query select 'too_many'::text, null::uuid, null::bigint, null::text, null::jsonb;
      return;
    end if;
    begin
      if into_chat is null then
        insert into public.askx_chats (owner, title, created_at, last_at)
        values (s.user_id, public.askx_title(question), clock_timestamp(), clock_timestamp())
        returning id into into_chat;
      elsif not exists (select 1 from public.askx_chats c where c.id = into_chat and c.owner = s.user_id) then
        return query select 'not_found'::text, null::uuid, null::bigint, null::text, null::jsonb;
        return;
      end if;
      insert into public.askx_messages (owner, chat, role, body, voice, ask_key)
      values (s.user_id, into_chat, 'you', question, coalesce(by_voice, false), key)
      returning * into q;
      update public.askx_chats c set last_at = clock_timestamp() where c.id = into_chat;
      return query select 'asked'::text, q.chat, q.id, null::text, null::jsonb;
      return;
    exception when unique_violation then
      -- The same question arrived twice at once: the other one kept it.
      into_chat := which;
    end;
  end loop;
  raise exception 'The question could not be kept.' using errcode = '40001';
end;
$$;

-- X's answer to a question of yours, kept once. ok | already | not_found.
create function public.askx_answer(
  session_token_hash bytea, question_id bigint, answer text, answer_cards jsonb
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  q public.askx_messages%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if char_length(coalesce(answer, '')) not between 1 and 4000
     or jsonb_typeof(coalesce(answer_cards, '[]'::jsonb)) <> 'array' then
    raise exception 'An answer.' using errcode = '22023';
  end if;
  select * into q from public.askx_messages m
   where m.id = question_id and m.owner = s.user_id and m.role = 'you';
  if q.id is null then
    return 'not_found';
  end if;
  insert into public.askx_messages (owner, chat, role, body, cards, answers)
  values (s.user_id, q.chat, 'x', answer, coalesce(answer_cards, '[]'::jsonb), q.id)
  on conflict (answers) where answers is not null do nothing;
  if not found then
    return 'already';
  end if;
  update public.askx_chats c set last_at = clock_timestamp() where c.id = q.chat;
  return 'ok';
end;
$$;

-- The copy of the app still running while this is applied keeps a question
-- and its answer together: they go into the chat used last (or a first one).
create or replace function public.askx_record(
  session_token_hash bytea, question text, answer text, answer_cards jsonb, by_voice boolean
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  into_chat uuid;
  asked bigint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if char_length(coalesce(question, '')) not between 1 and 4000
     or char_length(coalesce(answer, '')) not between 1 and 4000
     or jsonb_typeof(coalesce(answer_cards, '[]'::jsonb)) <> 'array' then
    raise exception 'A question and an answer.' using errcode = '22023';
  end if;
  if public.askx_asked_today(s.user_id) >= public.askx_questions_a_day() then
    return 'too_many';
  end if;
  select c.id into into_chat from public.askx_chats c
   where c.owner = s.user_id order by c.last_at desc, c.created_at desc limit 1;
  if into_chat is null then
    insert into public.askx_chats (owner, title, created_at, last_at)
        values (s.user_id, public.askx_title(question), clock_timestamp(), clock_timestamp())
    returning id into into_chat;
  end if;
  insert into public.askx_messages (owner, chat, role, body, voice)
  values (s.user_id, into_chat, 'you', question, coalesce(by_voice, false))
  returning id into asked;
  insert into public.askx_messages (owner, chat, role, body, cards, answers)
  values (s.user_id, into_chat, 'x', answer, coalesce(answer_cards, '[]'::jsonb), asked);
  update public.askx_chats c set last_at = clock_timestamp() where c.id = into_chat;
  return 'ok';
end;
$$;

create or replace function public.askx_questions_left(session_token_hash bytea)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return greatest(public.askx_questions_a_day() - public.askx_asked_today(s.user_id), 0);
end;
$$;

-- ---------------------------------------------------------------------------
-- Forgetting: one chat, all of them, and anything older than 30 days
-- ---------------------------------------------------------------------------

-- "Delete this chat": X forgets it. removed | not_found.
create function public.askx_chat_remove(session_token_hash bytea, which uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  gone integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if not exists (select 1 from public.askx_chats c where c.id = which and c.owner = s.user_id) then
    return 'not_found';
  end if;
  select count(*)::integer into gone from public.askx_messages m where m.chat = which;
  delete from public.askx_chats c where c.id = which and c.owner = s.user_id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'askx.chat_removed', jsonb_build_object('messages', gone), s.device_id);
  return 'removed';
end;
$$;

-- Profile › Privacy "Clear your Ask X conversation": every chat. Returns how
-- many messages went.
create or replace function public.askx_clear(session_token_hash bytea)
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
  select count(*)::integer into gone from public.askx_messages m where m.owner = s.user_id;
  delete from public.askx_chats c where c.owner = s.user_id;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'askx.cleared', jsonb_build_object('messages', gone), s.device_id);
  return gone;
end;
$$;

-- The daily job: messages older than 30 days go, and chats left empty.
create or replace function public.askx_forget_old()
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
  delete from public.askx_chats c
   where not exists (select 1 from public.askx_messages m where m.chat = c.id)
     and c.last_at <= now() - interval '1 hour';
  return gone;
end;
$$;

-- ---------------------------------------------------------------------------
-- AGX 3.02 · Talk to a person: the chat you're in, not every chat
-- ---------------------------------------------------------------------------

-- As M16's (a complaint with the chat in full; asking again while one is
-- open brings it up to date), for one chat. With no chat named, the one
-- used last.
create function public.askx_talk_to_person(session_token_hash bytea, which uuid)
returns table (reference text, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wanted uuid := which;
  chat jsonb;
  open_one public.disputes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if wanted is null then
    select c.id into wanted from public.askx_chats c
     where c.owner = s.user_id order by c.last_at desc, c.created_at desc limit 1;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'body', m.body, 'at', m.created_at) order by m.id), '[]'::jsonb)
    into chat
    from public.askx_messages m
   where m.owner = s.user_id and m.chat = wanted and m.created_at > now() - interval '30 days';
  select * into open_one from public.disputes d
   where d.owner = s.user_id and d.source = 'askx' and d.status in ('open', 'in_review')
   order by d.created_at desc limit 1 for update;
  if open_one.id is not null then
    update public.disputes d set transcript = chat where d.id = open_one.id;
    return query select open_one.reference, open_one.created_at;
    return;
  end if;
  insert into public.disputes (reference, kind, owner, source, transcript, reply_by)
  values (public.dispute_new_reference('complaint', now()), 'complaint', s.user_id, 'askx', chat,
          now() + make_interval(days => (public.dispute_rules_for(s.user_id)).complaint_days))
  returning * into open_one;
  insert into public.dispute_events (dispute, who, what, body)
  values (open_one.id, 'you', 'opened', 'You asked X for a person.');
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'askx.person', jsonb_build_object('reference', open_one.reference), s.device_id);
  return query select open_one.reference, open_one.created_at;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.askx_title(text),
  public.askx_asked_today(uuid),
  public.askx_chats_mine(bytea, integer),
  public.askx_chat(bytea, uuid, integer),
  public.askx_ask(bytea, uuid, uuid, text, boolean),
  public.askx_answer(bytea, bigint, text, jsonb),
  public.askx_chat_remove(bytea, uuid),
  public.askx_talk_to_person(bytea, uuid)
  from public, anon, authenticated, service_role;

grant execute on function
  public.askx_chats_mine(bytea, integer),
  public.askx_chat(bytea, uuid, integer),
  public.askx_ask(bytea, uuid, uuid, text, boolean),
  public.askx_answer(bytea, bigint, text, jsonb),
  public.askx_chat_remove(bytea, uuid),
  public.askx_talk_to_person(bytea, uuid)
  to service_role;
