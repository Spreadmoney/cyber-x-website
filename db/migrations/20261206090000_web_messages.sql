-- ===========================================================================
-- Website · W7 · Reports and forms (codebase2)
--
-- Four forms on the website, open to anyone: Report a scam, Contact us,
-- Complaints and Careers ("Introduce yourself"). Each is stored here with a
-- reference the person keeps, and read in CYBER X Admin (M19) by the team.
--
--   Reference   SCM-7Q4M-2811 (a scam report), CT-7Q4M-2811 (a message),
--               CMP-7Q4M-2811 (a complaint), CR-7Q4M-2811 (careers): four
--               letters without 0, 1, I and O, then the day and month.
--   Complaint   Carries the day the team aims to resolve it by: the
--               country's complaint_days (14 for Nigeria, as the app's own
--               complaints, M16), and the reply within 3 days the page says.
--   Limit       Per visitor (a hash of the browser's network address): 5
--               messages in an hour, then a pause of an hour. Every message
--               counts.
--   Sizes       The body at most 2,000 characters; a name 80; a reply
--               address 120; the rest in details, at most 2 KB. The website
--               checks each field; the database refuses anything bigger.
--
-- The website never reads messages back; only the team does, in the app.
-- Nothing here names an account unless the person typed their own alias.
-- ===========================================================================

create function web.message_rules()
returns table (visitor_messages integer, visitor_window interval, visitor_pause interval, reply_days integer)
language sql
immutable
set search_path = ''
as $$
  select 5, interval '1 hour', interval '1 hour', 3
$$;

create table web.message_visitors (
  visitor_hash bytea primary key check (octet_length(visitor_hash) = 32),
  sent integer not null default 0,
  window_started_at timestamptz not null default now(),
  paused_until timestamptz
);
comment on table web.message_visitors is 'Messages per visitor, for the website''s limit. Owner only.';
alter table web.message_visitors enable row level security;
revoke all on web.message_visitors from public, anon, authenticated, service_role, cyberx_website;

create table web.messages (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique check (reference ~ '^(SCM|CT|CMP|CR)-[2-9A-HJ-NP-Z]{4}-[0-9]{4}$'),
  kind text not null check (kind in ('scam_report', 'contact', 'complaint', 'careers')),
  -- The person, as they gave themselves: never looked up, never linked.
  name text check (name is null or char_length(btrim(name)) between 1 and 80),
  reply text check (reply is null or char_length(btrim(reply)) between 1 and 120),
  -- Their alias or Cyber X ID, if they typed one (a complaint asks for it).
  who text check (who is null or char_length(btrim(who)) between 1 and 60),
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  -- The form's other fields: a scam report's kind, who and when; a
  -- message's topic; a complaint's reference; a careers link.
  details jsonb not null default '{}'::jsonb
    check (jsonb_typeof(details) = 'object' and pg_column_size(details) <= 2048),
  visitor_hash bytea not null check (octet_length(visitor_hash) = 32),
  -- A complaint: when the team aims to have resolved it (the page says so).
  resolve_by timestamptz,
  status text not null default 'open' check (status in ('open', 'picked', 'done')),
  picked_by uuid references public.profiles (id) on delete set null,
  done_by uuid references public.profiles (id) on delete set null,
  note text check (note is null or char_length(btrim(note)) between 1 and 1000),
  idem_key text not null unique check (char_length(idem_key) between 8 and 120),
  created_at timestamptz not null default now(),
  done_at timestamptz,
  check ((kind = 'complaint') = (resolve_by is not null)),
  check ((status = 'done') = (done_at is not null))
);
create index web_messages_open on web.messages (created_at) where status <> 'done';
comment on table web.messages is 'Scam reports, messages, complaints and introductions from the website. Owner only; read by the team in the app.';
alter table web.messages enable row level security;
revoke all on web.messages from public, anon, authenticated, service_role, cyberx_website;

-- SCM-7Q4M-2811: letters without 0, 1, I and O, then the day and month in Lagos.
create function web.message_new_reference(kind_of text, at_time timestamptz)
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  letters constant text := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
  prefix text := case kind_of when 'scam_report' then 'SCM' when 'contact' then 'CT'
                              when 'complaint' then 'CMP' else 'CR' end;
  day_month text := to_char(at_time at time zone 'Africa/Lagos', 'DDMM');
  made text;
begin
  loop
    made := '';
    for i in 1..4 loop
      made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
    end loop;
    made := prefix || '-' || made || '-' || day_month;
    exit when not exists (select 1 from web.messages m where m.reference = made);
  end loop;
  return made;
end;
$$;

-- One message from the website. Returns one row:
--   outcome   'sent': stored, with its reference (and, for a complaint, the
--                     day the team aims to resolve it by)
--             'paused': too many from this visitor; paused_until says when
--             'invalid': a size or a kind the database refuses
-- The same idem_key twice is the same message (a form sent again).
create function web.message_send(
  visitor bytea, kind_of text, given_name text, given_reply text, given_who text,
  given_body text, given_details jsonb, key text
)
returns table (outcome text, reference text, resolve_by timestamptz, paused_until timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  rules record;
  v web.message_visitors%rowtype;
  done web.messages%rowtype;
  until timestamptz;
  clean_name text := nullif(btrim(coalesce(given_name, '')), '');
  clean_reply text := nullif(btrim(coalesce(given_reply, '')), '');
  clean_who text := nullif(btrim(coalesce(given_who, '')), '');
  clean_body text := nullif(btrim(coalesce(given_body, '')), '');
  details_given jsonb := coalesce(given_details, '{}'::jsonb);
begin
  if visitor is null or octet_length(visitor) <> 32 then
    raise exception 'A visitor is 32 bytes.' using errcode = '22023';
  end if;
  if key is not null then
    select * into done from web.messages m where m.idem_key = key;
    if done.id is not null then
      return query select 'sent'::text, done.reference, done.resolve_by, null::timestamptz;
      return;
    end if;
  end if;
  if kind_of not in ('scam_report', 'contact', 'complaint', 'careers')
     or clean_body is null or char_length(clean_body) > 2000
     or (clean_name is not null and char_length(clean_name) > 80)
     or (clean_reply is not null and char_length(clean_reply) > 120)
     or (clean_who is not null and char_length(clean_who) > 60)
     or jsonb_typeof(details_given) <> 'object' or pg_column_size(details_given) > 2048
     or key is null or char_length(key) not between 8 and 120 then
    return query select 'invalid'::text, null::text, null::timestamptz, null::timestamptz;
    return;
  end if;

  select * into rules from web.message_rules();
  insert into web.message_visitors (visitor_hash) values (visitor) on conflict do nothing;
  select * into v from web.message_visitors c where c.visitor_hash = visitor for update;
  if v.paused_until is not null and v.paused_until > now() then
    return query select 'paused'::text, null::text, null::timestamptz, v.paused_until;
    return;
  end if;
  if v.window_started_at <= now() - rules.visitor_window then
    v.sent := 0;
    v.window_started_at := now();
  end if;
  v.sent := v.sent + 1;
  if v.sent > rules.visitor_messages then
    v.paused_until := now() + rules.visitor_pause;
    v.sent := 0;
    v.window_started_at := now();
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (null, null, 'website.message_paused', jsonb_build_object('until', v.paused_until));
    update web.message_visitors
       set sent = v.sent, window_started_at = v.window_started_at, paused_until = v.paused_until
     where visitor_hash = visitor;
    return query select 'paused'::text, null::text, null::timestamptz, v.paused_until;
    return;
  end if;
  update web.message_visitors
     set sent = v.sent, window_started_at = v.window_started_at, paused_until = null
   where visitor_hash = visitor;

  if kind_of = 'complaint' then
    until := now() + make_interval(days => (select r.complaint_days from public.dispute_rules r where r.country_code = 'NG'));
  end if;
  insert into web.messages (reference, kind, name, reply, who, body, details, visitor_hash, resolve_by, idem_key)
  values (web.message_new_reference(kind_of, now()), kind_of, clean_name, clean_reply, clean_who, clean_body,
          details_given, visitor, until, key)
  returning * into done;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (null, null, 'website.message_sent', jsonb_build_object('reference', done.reference, 'kind', kind_of));
  return query select 'sent'::text, done.reference, done.resolve_by, null::timestamptz;
end;
$$;

revoke execute on function
  web.message_rules(), web.message_new_reference(text, timestamptz),
  web.message_send(bytea, text, text, text, text, text, jsonb, text)
  from public, anon, authenticated, service_role;
grant execute on function web.message_send(bytea, text, text, text, text, text, jsonb, text) to cyberx_website;

-- ---------------------------------------------------------------------------
-- CYBER X Admin (M19): the team reads and closes website messages
-- ---------------------------------------------------------------------------

-- The inbox: open and picked messages, oldest first, at most 200.
create function public.staff_web_messages(session_token_hash bytea)
returns table (
  reference text, kind text, name text, who text, body text, details jsonb, status text,
  resolve_by timestamptz, created_at timestamptz, picked_by_me boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select m.reference, m.kind, m.name, m.who, m.body, m.details, m.status, m.resolve_by, m.created_at,
           m.picked_by = staff
      from web.messages m
     where m.status <> 'done'
     order by m.created_at
     limit 200;
end;
$$;

-- One, in full, with how to reply.
create function public.staff_web_message(session_token_hash bytea, ref text)
returns table (
  reference text, kind text, name text, reply text, who text, body text, details jsonb, status text,
  resolve_by timestamptz, created_at timestamptz, done_at timestamptz, note text, picked_by_me boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select m.reference, m.kind, m.name, m.reply, m.who, m.body, m.details, m.status, m.resolve_by,
           m.created_at, m.done_at, m.note, m.picked_by = staff
      from web.messages m
     where m.reference = upper(btrim(coalesce(ref, '')));
end;
$$;

-- Pick it up ('picked'), or close it with a note ('done'). Returns the new
-- status, or 'not_found'.
create function public.staff_web_message_act(session_token_hash bytea, ref text, what text, words text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  m web.messages%rowtype;
begin
  select * into m from web.messages x where x.reference = upper(btrim(coalesce(ref, ''))) for update;
  if m.id is null then
    return 'not_found';
  end if;
  if what = 'pick' and m.status = 'open' then
    update web.messages x set status = 'picked', picked_by = staff where x.id = m.id;
    return 'picked';
  end if;
  if what = 'done' and m.status <> 'done' then
    update web.messages x
       set status = 'done', done_by = staff, done_at = now(), note = nullif(btrim(coalesce(words, '')), '')
     where x.id = m.id;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (staff, null, 'website.message_done', jsonb_build_object('reference', m.reference));
    return 'done';
  end if;
  return m.status;
end;
$$;

revoke execute on function
  public.staff_web_messages(bytea), public.staff_web_message(bytea, text),
  public.staff_web_message_act(bytea, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function
  public.staff_web_messages(bytea), public.staff_web_message(bytea, text),
  public.staff_web_message_act(bytea, text, text, text)
  to service_role;
