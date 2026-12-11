-- ===========================================================================
-- M16 · Disputes and reports (DSP 1–3).
--
--   disputes          a payment dispute (RX-), a report of a payment you
--                     didn't make (RX-, after Secure my account), or a
--                     complaint (CP-) about anything else
--   dispute_events    what happened, as the person and the team see it
--   dispute_photos    up to 3 at a time, for the person and the team only
--   account_secures   "Secure my account" (DSP 1.04): payments out wait for
--                     a new Payment PIN
--
--   Money moves only when the team decides (decision 1): a hold takes up to
--   the disputed amount still in the receiver's wallet; the team returns it
--   to the payer (with the fee) or releases it. One ledger entry each.
--
--   Decisions (Ayora, 24 Nov 2026): the team holds and decides; photos now;
--   disputes, complaints and reports of payments you didn't make, as drawn;
--   one inbox (Ask X's Talk to a person opens a complaint; Pay me safely
--   problems show in My disputes).
-- ===========================================================================

alter table public.ledger_entries drop constraint ledger_entries_kind_check;
alter table public.ledger_entries add constraint ledger_entries_kind_check
  check (kind in ('test_money', 'transfer', 'send', 'send_release', 'send_undo', 'code_fee',
                  'bank_in', 'card_in', 'withdraw', 'withdraw_sent', 'withdraw_back',
                  'bill', 'bill_done', 'bill_back', 'online_charge',
                  'dispute_hold', 'dispute_return', 'dispute_release'));

insert into public.ledger_accounts (kind, code, currency) values ('system', 'dispute_holding', 'NGN');

alter table public.sessions drop constraint sessions_ended_reason_check;
alter table public.sessions add constraint sessions_ended_reason_check check (ended_reason in (
  'signed_out', 'expired', 'idle', 'password_changed', 'account_unavailable', 'phone_replaced',
  'locked', 'signed_in_again', 'pin_locked', 'frozen',
  'pin_reset', 'pin_changed', 'secured'
));

-- ---------------------------------------------------------------------------
-- The country's rules (rule 7; the pack has the same numbers)
-- ---------------------------------------------------------------------------

create table public.dispute_rules (
  country_code text primary key check (country_code ~ '^[A-Z]{2}$'),
  -- "We'll reply within two working days" (DSP 1.05, 3.02).
  reply_working_days integer not null check (reply_working_days between 1 and 30),
  -- A complaint (1.05b): "We'll confirm we've started within 24 hours",
  -- "We aim to resolve it within 2 weeks".
  complaint_ack_hours integer not null check (complaint_ack_hours between 1 and 168),
  complaint_days integer not null check (complaint_days between 1 and 90),
  -- Photos at a time (1.03, 3.01).
  most_photos integer not null check (most_photos between 0 and 10),
  -- Days after a dispute closes that another look can be asked for (3.02).
  look_again_days integer not null check (look_again_days between 1 and 365)
);
alter table public.dispute_rules enable row level security;
revoke all on public.dispute_rules from public, anon, authenticated;
insert into public.dispute_rules values ('NG', 2, 24, 14, 3, 30);

create function public.dispute_rules_for(person uuid)
returns public.dispute_rules
language sql
stable
security definer
set search_path = ''
as $$
  select r.* from public.dispute_rules r where r.country_code = 'NG'
$$;

-- "Within two working days": Monday to Friday where the person lives.
create function public.dispute_working_days(from_at timestamptz, how_many integer, zone text)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  local_at timestamp := from_at at time zone zone;
  added integer := 0;
begin
  while added < how_many loop
    local_at := local_at + interval '1 day';
    if extract(isodow from local_at) < 6 then
      added := added + 1;
    end if;
  end loop;
  return local_at at time zone zone;
end;
$$;

-- ---------------------------------------------------------------------------
-- The tables
-- ---------------------------------------------------------------------------

create table public.disputes (
  id uuid primary key default gen_random_uuid(),
  -- RX-8T2W-1509 (a dispute or a report), CP-4471-1509 (a complaint).
  reference text not null unique check (reference ~ '^(RX-[2-9A-HJ-NP-Z]{4}|CP-[0-9]{4})-[0-9]{4}$'),
  kind text not null check (kind in ('dispute', 'report', 'complaint')),
  -- Kept when the account is closed: the record is the company's too.
  owner uuid references public.profiles (id) on delete set null,
  -- Where it came from: a payment, Support, Ask X's Talk to a person.
  source text not null check (source in ('payment', 'support', 'askx')),
  -- DSP 1.01's four reasons; a complaint has none.
  reason text check (reason in ('not_authorised', 'not_arrived', 'wrong_amount', 'other')),
  -- The payment: its reference and kind, who or what it went to, and how
  -- far it can be followed (1.03 inside; 1.03b can't; 1.03c left).
  payment_ref text,
  payment_kind text check (payment_kind in ('sent', 'bill', 'airtime', 'withdrawn', 'online')),
  reach text check (reach in ('inside', 'cant', 'left')),
  receiver uuid references public.profiles (id) on delete set null,
  payee_name text,
  amount bigint check (amount is null or amount > 0),
  fee bigint check (fee is null or fee >= 0),
  paid_at timestamptz,
  -- A complaint about a payment names it ("About DX-…").
  about text check (about is null or about ~ '^([A-Z]{2}-[0-9A-Z]{4}-[0-9]{4}|CX-ONL-[0-9A-Z]{6})$'),
  -- Ask X's chat, in full, when the complaint came from there.
  transcript jsonb check (transcript is null or jsonb_typeof(transcript) = 'array'),
  status text not null default 'open'
    check (status in ('open', 'in_review', 'second_look', 'resolved', 'closed', 'withdrawn')),
  -- A second look's answer (or a closed complaint) is final.
  final boolean not null default false,
  -- The team's answer, shown on 2.03 and 2.03b.
  outcome text check (outcome is null or char_length(btrim(outcome)) between 5 and 600),
  reply_by timestamptz not null,
  -- A complaint: when the team said it had started (1.05b).
  acknowledged_at timestamptz,
  picked_by uuid references public.profiles (id) on delete set null,
  closed_by uuid references public.profiles (id) on delete set null,
  second_by uuid references public.profiles (id) on delete set null,
  -- Held from the receiver's wallet while the team looks (decision 1).
  held bigint not null default 0 check (held >= 0),
  returned bigint not null default 0 check (returned >= 0),
  bank_alerted_at timestamptz,
  idem_key text unique check (idem_key is null or char_length(idem_key) between 8 and 120),
  created_at timestamptz not null default now(),
  closed_at timestamptz,
  check ((kind = 'complaint') = (reason is null)),
  check ((kind = 'complaint') = (payment_ref is null)),
  check (held = 0 or reach = 'inside')
);
create index disputes_owner on public.disputes (owner, created_at desc);
create index disputes_waiting on public.disputes (reply_by) where status in ('open', 'in_review', 'second_look');
-- One open dispute per payment.
create unique index disputes_one_open on public.disputes (payment_ref)
  where payment_ref is not null and status in ('open', 'in_review', 'second_look');
alter table public.disputes enable row level security;
revoke all on public.disputes from public, anon, authenticated;

create table public.dispute_events (
  id bigint generated always as identity primary key,
  dispute uuid not null references public.disputes (id) on delete cascade,
  who text not null check (who in ('you', 'team')),
  what text not null check (what in (
    'opened', 'picked_up', 'note', 'added', 'second_look', 'held', 'bank_alerted',
    'resolved', 'closed', 'withdrawn')),
  body text check (body is null or char_length(btrim(body)) between 1 and 2000),
  photos integer not null default 0 check (photos between 0 and 10),
  staff uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now()
);
create index dispute_events_dispute on public.dispute_events (dispute, id);
alter table public.dispute_events enable row level security;
revoke all on public.dispute_events from public, anon, authenticated;

-- Photos go up first (DSP 1.03's Add a photo), then go with the report.
create table public.dispute_photos (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references public.profiles (id) on delete cascade,
  dispute uuid references public.disputes (id) on delete cascade,
  event bigint references public.dispute_events (id) on delete cascade,
  content_type text not null check (content_type in ('image/jpeg', 'image/png')),
  body bytea not null check (octet_length(body) between 100 and 3145728),
  created_at timestamptz not null default now(),
  check ((dispute is null) = (event is null))
);
create index dispute_photos_dispute on public.dispute_photos (dispute, created_at);
create index dispute_photos_loose on public.dispute_photos (owner, created_at) where dispute is null;
alter table public.dispute_photos enable row level security;
revoke all on public.dispute_photos from public, anon, authenticated;

create table public.account_secures (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  -- The payment that started it (DSP 1.04), to come back to.
  payment_ref text,
  others_ended integer not null default 0,
  started_at timestamptz not null default now(),
  pin_set_at timestamptz
);
alter table public.account_secures enable row level security;
revoke all on public.account_secures from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

create function public.dispute_new_reference(which text, at_time timestamptz)
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  letters constant text := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
  day_month text := to_char(at_time at time zone 'Africa/Lagos', 'DDMM');
  made text;
begin
  loop
    if which = 'complaint' then
      made := 'CP-' || lpad(floor(random() * 10000)::int::text, 4, '0');
    else
      made := 'RX-';
      for i in 1..4 loop
        made := made || substr(letters, 1 + floor(random() * length(letters))::int, 1);
      end loop;
    end if;
    made := made || '-' || day_month;
    exit when not exists (select 1 from public.disputes d where d.reference = made);
  end loop;
  return made;
end;
$$;

-- Photos the person just added (theirs, not yet with a report), at most the
-- country's number. Returns how many were attached.
create function public.dispute_attach_photos(person uuid, which uuid, to_event bigint, photo_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  wanted integer := coalesce(cardinality(photo_ids), 0);
  attached integer;
begin
  if wanted = 0 then
    return 0;
  end if;
  if wanted > (public.dispute_rules_for(person)).most_photos then
    raise exception 'Too many photos.' using errcode = '22023';
  end if;
  update public.dispute_photos ph set dispute = which, event = to_event
   where ph.id = any(photo_ids) and ph.owner = person and ph.dispute is null;
  get diagnostics attached = row_count;
  if attached <> wanted then
    raise exception 'Those photos aren''t yours to add.' using errcode = '22023';
  end if;
  update public.dispute_events e set photos = attached where e.id = to_event;
  return attached;
end;
$$;

-- A payment of yours that can be reported: what went where, and how far it
-- can be followed.
create function public.dispute_payment_rows(person uuid)
returns table (
  key text, kind text, amount bigint, fee bigint, memo text, at timestamptz, other uuid,
  payee_name text, reach text
)
language sql
stable
security definer
set search_path = ''
as $$
  select h.key, h.kind, h.amount, h.fee, h.memo, h.at, h.other,
         case when h.kind = 'sent' then coalesce(p.display_name, '@' || p.alias)
              when h.kind in ('bill', 'airtime', 'online') then split_part(h.memo, ' · ', 1)
              when h.kind = 'withdrawn' then split_part(h.memo, ' •••• ', 1) end,
         case when h.kind = 'sent' then 'inside'
              when h.kind in ('bill', 'airtime') then 'cant'
              else 'left' end
    from public.history_rows(person) h
    left join public.profiles p on p.id = h.other
   where (h.kind = 'sent' and h.status = 'sent' and coalesce(h.for_kind, '') <> 'safe')
      or (h.kind in ('bill', 'airtime') and h.status = 'done')
      or (h.kind = 'withdrawn' and h.status = 'sent')
      or (h.kind = 'online')
$$;

-- ---------------------------------------------------------------------------
-- DSP 1 · Reporting
-- ---------------------------------------------------------------------------

-- DSP 1.02: your payments out, newest first, with any open dispute.
create function public.dispute_payments(session_token_hash bytea, q text, how_many integer)
returns table (
  key text, kind text, amount bigint, fee bigint, memo text, at timestamptz, payee_name text,
  payee_alias text, reach text, reported text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wanted text := lower(btrim(coalesce(q, '')));
begin
  if how_many is null or how_many not between 1 and 100 then
    raise exception 'Ask for 1 to 100.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select r.key, r.kind, r.amount, r.fee, r.memo, r.at, r.payee_name, p.alias, r.reach,
           (select d.reference from public.disputes d
             where d.payment_ref = r.key and d.owner = s.user_id
               and d.status in ('open', 'in_review', 'second_look'))
      from public.dispute_payment_rows(s.user_id) r
      left join public.profiles p on p.id = r.other
     where public.duress_spendable(s.user_id) is null
       and (wanted = ''
            or position(wanted in lower(coalesce(r.payee_name, ''))) > 0
            or position(ltrim(wanted, '@') in lower(coalesce(p.alias, ''))) > 0
            or position(wanted in lower(coalesce(r.memo, ''))) > 0
            or position(wanted in lower(r.key)) > 0)
     order by r.at desc
     limit how_many;
end;
$$;

-- DSP 1.01 and 1.03: one payment of yours, and any open dispute on it.
create function public.dispute_payment(session_token_hash bytea, ref text)
returns table (
  key text, kind text, amount bigint, fee bigint, memo text, at timestamptz, payee_name text,
  payee_alias text, reach text, reported text, reported_at timestamptz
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
    select r.key, r.kind, r.amount, r.fee, r.memo, r.at, r.payee_name, p.alias, r.reach,
           d.reference, d.created_at
      from public.dispute_payment_rows(s.user_id) r
      left join public.profiles p on p.id = r.other
      left join public.disputes d
        on d.payment_ref = r.key and d.owner = s.user_id and d.status in ('open', 'in_review', 'second_look')
     where r.key = upper(ref) and public.duress_spendable(s.user_id) is null;
end;
$$;

-- A photo, before it goes with a report. Returns its id.
create function public.dispute_photo_add(session_token_hash bytea, kind_of text, photo bytea)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  made uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if (select count(*) from public.dispute_photos ph
       where ph.owner = s.user_id and ph.dispute is null and ph.created_at > now() - interval '1 day') >= 20 then
    raise exception 'Too many photos waiting.' using errcode = '22023';
  end if;
  insert into public.dispute_photos (owner, content_type, body) values (s.user_id, kind_of, photo)
  returning id into made;
  return made;
end;
$$;

-- DSP 1.03 Submit. opened | already | not_found | invalid, with the
-- reference (the open one, when already).
create function public.dispute_open(
  session_token_hash bytea, ref text, why text, words text, photo_ids uuid[], key text
)
returns table (outcome text, reference text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  pay record;
  zone text;
  made public.disputes%rowtype;
  first_event bigint;
  words_clean text := nullif(btrim(coalesce(words, '')), '');
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into made from public.disputes d where d.idem_key = key and d.owner = s.user_id;
  if made.id is not null then
    return query select 'opened'::text, made.reference;
    return;
  end if;
  if why is null or why not in ('not_authorised', 'not_arrived', 'wrong_amount', 'other')
     or char_length(coalesce(words_clean, '')) > 2000 or key is null or char_length(key) not between 8 and 120
     or (why in ('wrong_amount', 'other') and words_clean is null) then
    return query select 'invalid'::text, null::text;
    return;
  end if;
  select * into pay from public.dispute_payment_rows(s.user_id) r where r.key = upper(ref);
  if pay.key is null or public.duress_spendable(s.user_id) is not null then
    return query select 'not_found'::text, null::text;
    return;
  end if;
  select * into made from public.disputes d
   where d.payment_ref = pay.key and d.status in ('open', 'in_review', 'second_look');
  if made.id is not null then
    return query select 'already'::text, made.reference;
    return;
  end if;
  zone := (select r.time_zone from public.app_state_rules_for(s.user_id) r);
  insert into public.disputes (
    reference, kind, owner, source, reason, payment_ref, payment_kind, reach, receiver, payee_name,
    amount, fee, paid_at, reply_by, idem_key)
  values (
    public.dispute_new_reference('dispute', now()),
    case when why = 'not_authorised' then 'report' else 'dispute' end,
    s.user_id, 'payment', why, pay.key, pay.kind, pay.reach,
    case when pay.kind = 'sent' then pay.other end, pay.payee_name, pay.amount, pay.fee, pay.at,
    public.dispute_working_days(now(), (public.dispute_rules_for(s.user_id)).reply_working_days, zone), key)
  returning * into made;
  insert into public.dispute_events (dispute, who, what, body) values (made.id, 'you', 'opened', words_clean)
  returning id into first_event;
  perform public.dispute_attach_photos(s.user_id, made.id, first_event, photo_ids);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'dispute.opened',
          jsonb_build_object('reference', made.reference, 'payment', made.payment_ref, 'kind', made.kind), s.device_id);
  return query select 'opened'::text, made.reference;
end;
$$;

-- DSP 1.05b: a complaint about anything else. Returns the CP- reference.
create function public.complaint_open(session_token_hash bytea, about_ref text, words text, photo_ids uuid[], key text)
returns table (outcome text, reference text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  made public.disputes%rowtype;
  first_event bigint;
  rules public.dispute_rules;
  words_clean text := nullif(btrim(coalesce(words, '')), '');
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into made from public.disputes d where d.idem_key = key and d.owner = s.user_id;
  if made.id is not null then
    return query select 'opened'::text, made.reference;
    return;
  end if;
  if words_clean is null or char_length(words_clean) > 2000 or key is null or char_length(key) not between 8 and 120
     or (about_ref is not null and upper(about_ref) !~ '^([A-Z]{2}-[0-9A-Z]{4}-[0-9]{4}|CX-ONL-[0-9A-Z]{6})$') then
    return query select 'invalid'::text, null::text;
    return;
  end if;
  rules := public.dispute_rules_for(s.user_id);
  insert into public.disputes (reference, kind, owner, source, about, reply_by, idem_key)
  values (public.dispute_new_reference('complaint', now()), 'complaint', s.user_id, 'support', upper(about_ref),
          now() + make_interval(days => rules.complaint_days), key)
  returning * into made;
  insert into public.dispute_events (dispute, who, what, body) values (made.id, 'you', 'opened', words_clean)
  returning id into first_event;
  perform public.dispute_attach_photos(s.user_id, made.id, first_event, photo_ids);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'dispute.opened',
          jsonb_build_object('reference', made.reference, 'kind', 'complaint'), s.device_id);
  return query select 'opened'::text, made.reference;
end;
$$;

-- AGX 3.02 (decision 4): Talk to a person opens a complaint with the chat in
-- full; asking again while one is open adds the newer messages to it.
drop function public.staff_support_chat_read(bytea, text);
drop function public.staff_support_chats(bytea);
drop function public.askx_talk_to_person(bytea);
drop table public.support_chats;

create function public.askx_talk_to_person(session_token_hash bytea)
returns table (reference text, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  chat jsonb;
  open_one public.disputes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'body', m.body, 'at', m.created_at) order by m.id), '[]'::jsonb)
    into chat
    from public.askx_messages m
   where m.owner = s.user_id and m.created_at > now() - interval '30 days';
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
-- DSP 1.04 · Secure my account
-- ---------------------------------------------------------------------------

-- Every other phone signed out, payments out wait for a new PIN, and an
-- alert. Returns how many other phones were signed out.
create function public.account_secure(session_token_hash bytea, ref text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  ended integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  update public.sessions x set ended_at = now(), ended_reason = 'secured'
   where x.user_id = s.user_id and x.ended_at is null and x.token_hash <> session_token_hash;
  get diagnostics ended = row_count;
  insert into public.account_secures (user_id, payment_ref, others_ended)
  values (s.user_id, upper(nullif(ref, '')), ended)
  on conflict (user_id) do update
    set payment_ref = excluded.payment_ref, others_ended = excluded.others_ended,
        started_at = now(), pin_set_at = null;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'account.secured', jsonb_build_object('others', ended), s.device_id);
  perform public.notify(s.user_id, 'security', 'account_secured', jsonb_build_object('others', ended));
  return ended;
end;
$$;

-- Where Secure my account is up to: waiting for a PIN, or done (and when).
create function public.account_secure_state(session_token_hash bytea)
returns table (payment_ref text, others_ended integer, started_at timestamptz, pin_set_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select a.payment_ref, a.others_ended, a.started_at, a.pin_set_at
      from public.account_secures a where a.user_id = s.user_id;
end;
$$;

-- A new Payment PIN ends the wait.
create function public.account_secure_pin_set()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.pin_hash is distinct from old.pin_hash then
    update public.account_secures a set pin_set_at = now() where a.user_id = new.user_id and a.pin_set_at is null;
  end if;
  return new;
end;
$$;
create trigger payment_pins_secure after update of pin_hash on public.payment_pins
  for each row execute function public.account_secure_pin_set();

-- money_may_move learns 'new_pin': nothing leaves until the new PIN is set.
create or replace function public.money_may_move(
  owner uuid, direction text, amount bigint, sent_today bigint, balance bigint, moved_in_cap bigint
)
returns table (allowed boolean, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  l record;
begin
  if direction not in ('in', 'out') or amount is null or amount <= 0
     or coalesce(sent_today, 0) < 0 or coalesce(balance, 0) < 0 or coalesce(moved_in_cap, 0) < 0 then
    return query select false, 'invalid'::text;
    return;
  end if;
  select * into l from public.limits_for(owner);
  if l.tier is null then
    return query select false, 'invalid'::text;
    return;
  end if;
  if l.tier = 0 then
    return query select false, 'not_verified'::text;
    return;
  end if;
  if l.status = 'closed' or (direction = 'out' and l.status <> 'active') then
    return query select false, 'unavailable'::text;
    return;
  end if;
  if direction = 'out' and public.screen_shared(owner) then
    return query select false, 'screen_shared'::text;
    return;
  end if;
  if direction = 'out' and public.payments_paused_until(owner) is not null then
    return query select false, 'paused'::text;
    return;
  end if;
  -- Secure my account (DSP 1.04): until a new Payment PIN is set.
  if direction = 'out' and exists (select 1 from public.account_secures a
                                     where a.user_id = owner and a.pin_set_at is null) then
    return query select false, 'new_pin'::text;
    return;
  end if;
  if direction = 'out' and exists (select 1 from public.own_limits o where o.user_id = owner and o.instant_off) then
    return query select false, 'instant_off'::text;
    return;
  end if;
  if l.cap_amount is not null and coalesce(moved_in_cap, 0) + amount > l.cap_amount then
    return query select false, 'first_day_cap'::text;
    return;
  end if;
  if direction = 'out' and coalesce(sent_today, 0) + amount > l.daily_limit then
    return query select false, 'daily_limit'::text;
    return;
  end if;
  if direction = 'in' and l.max_balance is not null and coalesce(balance, 0) + amount > l.max_balance then
    return query select false, 'balance_limit'::text;
    return;
  end if;
  return query select true, null::text;
end;
$$;

-- ---------------------------------------------------------------------------
-- DSP 2–3 · Following up
-- ---------------------------------------------------------------------------

-- DSP 2.01: yours, newest first, with Pay me safely problems (decision 4).
create function public.disputes_mine(session_token_hash bytea)
returns table (
  reference text, kind text, source text, status text, final boolean, payee_name text, amount bigint,
  fee bigint, paid_at timestamptz, created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if public.duress_spendable(s.user_id) is not null then
    return;
  end if;
  return query
    select * from (
      select d.reference, d.kind, d.source, d.status, d.final, d.payee_name, d.amount, d.fee, d.paid_at, d.created_at
        from public.disputes d where d.owner = s.user_id
      union all
      select x.reference, 'safe'::text, case when x.buyer = s.user_id then 'safe_buyer' else 'safe_seller' end,
             case when x.settled is null then 'open' else 'resolved' end, x.settled is not null,
             case when x.buyer = s.user_id then coalesce(sp.display_name, '@' || sp.alias)
                  else coalesce(bp.display_name, '@' || bp.alias) end,
             x.price, 0::bigint, x.problem_at, x.problem_at
        from public.safe_sales x
        left join public.profiles sp on sp.id = x.seller
        left join public.profiles bp on bp.id = x.buyer
       where x.problem is not null and (x.buyer = s.user_id or x.seller = s.user_id)
    ) all_of_them
    order by all_of_them.created_at desc;
end;
$$;

-- DSP 2.02–2.03d: one of yours, and what happened.
create function public.dispute_mine(session_token_hash bytea, ref text)
returns table (
  reference text, kind text, source text, reason text, status text, final boolean, payment_ref text,
  payment_kind text, reach text, payee_name text, payee_alias text, amount bigint, fee bigint,
  paid_at timestamptz, about text, outcome text, held bigint, returned bigint, reply_by timestamptz,
  acknowledged_at timestamptz, created_at timestamptz, closed_at timestamptz, may_look_again boolean,
  events jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if public.duress_spendable(s.user_id) is not null then
    return;
  end if;
  return query
    select d.reference, d.kind, d.source, d.reason, d.status, d.final, d.payment_ref, d.payment_kind, d.reach,
           d.payee_name, p.alias, d.amount, d.fee, d.paid_at, d.about, d.outcome, d.held, d.returned, d.reply_by,
           d.acknowledged_at, d.created_at, d.closed_at,
           d.kind <> 'complaint' and d.status = 'closed' and not d.final and d.second_by is null
             and d.closed_at > now() - make_interval(days => (public.dispute_rules_for(s.user_id)).look_again_days),
           coalesce((select jsonb_agg(jsonb_build_object('who', e.who, 'what', e.what, 'body', e.body,
                                                         'photos', e.photos, 'at', e.created_at) order by e.id)
                       from public.dispute_events e where e.dispute = d.id), '[]'::jsonb)
      from public.disputes d
      left join public.profiles p on p.id = d.receiver
     where d.owner = s.user_id and d.reference = upper(ref);
end;
$$;

-- DSP 3.01 Add. added | not_open | not_found.
create function public.dispute_add(session_token_hash bytea, ref text, words text, photo_ids uuid[])
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  d public.disputes%rowtype;
  made bigint;
  words_clean text := nullif(btrim(coalesce(words, '')), '');
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into d from public.disputes x where x.owner = s.user_id and x.reference = upper(ref) for update;
  if d.id is null then
    return 'not_found';
  end if;
  if d.status not in ('open', 'in_review', 'second_look') then
    return 'not_open';
  end if;
  if (words_clean is null and coalesce(cardinality(photo_ids), 0) = 0) or char_length(coalesce(words_clean, '')) > 2000 then
    raise exception 'Something to add.' using errcode = '22023';
  end if;
  insert into public.dispute_events (dispute, who, what, body) values (d.id, 'you', 'added', words_clean)
  returning id into made;
  perform public.dispute_attach_photos(s.user_id, d.id, made, photo_ids);
  return 'added';
end;
$$;

-- DSP 3.02 Send for another look. asked | not_allowed | not_found.
create function public.dispute_look_again(session_token_hash bytea, ref text, words text, photo_ids uuid[])
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  d public.disputes%rowtype;
  made bigint;
  zone text;
  words_clean text := nullif(btrim(coalesce(words, '')), '');
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into d from public.disputes x where x.owner = s.user_id and x.reference = upper(ref) for update;
  if d.id is null then
    return 'not_found';
  end if;
  if d.kind = 'complaint' or d.status <> 'closed' or d.final or d.second_by is not null
     or d.closed_at <= now() - make_interval(days => (public.dispute_rules_for(s.user_id)).look_again_days) then
    return 'not_allowed';
  end if;
  if words_clean is null or char_length(words_clean) > 2000 then
    raise exception 'What''s changed?' using errcode = '22023';
  end if;
  zone := (select r.time_zone from public.app_state_rules_for(s.user_id) r);
  update public.disputes x
     set status = 'second_look', closed_at = null,
         reply_by = public.dispute_working_days(now(), (public.dispute_rules_for(s.user_id)).reply_working_days, zone)
   where x.id = d.id;
  insert into public.dispute_events (dispute, who, what, body) values (d.id, 'you', 'second_look', words_clean)
  returning id into made;
  perform public.dispute_attach_photos(s.user_id, d.id, made, photo_ids);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'dispute.look_again', jsonb_build_object('reference', d.reference), s.device_id);
  return 'asked';
end;
$$;

-- DSP 3.03 Withdraw dispute. withdrawn | not_allowed | not_found. A hold
-- goes back to the receiver.
create function public.dispute_withdraw(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  d public.disputes%rowtype;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select * into d from public.disputes x where x.owner = s.user_id and x.reference = upper(ref) for update;
  if d.id is null then
    return 'not_found';
  end if;
  if d.status not in ('open', 'in_review') then
    return 'not_allowed';
  end if;
  perform public.dispute_release_hold(d.id, s.user_id);
  update public.disputes x set status = 'withdrawn', closed_at = now() where x.id = d.id;
  insert into public.dispute_events (dispute, who, what) values (d.id, 'you', 'withdrawn');
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'dispute.withdrawn', jsonb_build_object('reference', d.reference), s.device_id);
  return 'withdrawn';
end;
$$;

-- ---------------------------------------------------------------------------
-- Money (decision 1): hold, return, release. Called by the team's functions.
-- ---------------------------------------------------------------------------

-- Gives back to the receiver whatever is held. Returns how much.
create function public.dispute_release_hold(which uuid, by_whom uuid)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  d public.disputes%rowtype;
  giving bigint;
begin
  select * into d from public.disputes x where x.id = which for update;
  giving := d.held - d.returned;
  if giving <= 0 or d.receiver is null then
    return 0;
  end if;
  perform public.ledger_post_lines('dispute_release', 'dispute-release-' || d.id, d.reference, by_whom,
    array[public.ledger_system_account('dispute_holding'), public.wallet_of(d.receiver)],
    array[-giving, giving]);
  update public.disputes x set held = d.returned where x.id = d.id;
  perform public.notify(d.receiver, 'disputes', 'dispute_hold_released',
                        jsonb_build_object('amount', giving, 'payment', d.payment_ref));
  return giving;
end;
$$;

-- ---------------------------------------------------------------------------
-- The team page (the control room until M19)
-- ---------------------------------------------------------------------------

-- A team member can't act on a dispute they're part of.
create function public.dispute_for_staff(session_token_hash bytea, ref text)
returns public.disputes
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes%rowtype;
begin
  select * into d from public.disputes x where x.reference = upper(ref) for update;
  if d.id is not null and staff in (d.owner, d.receiver) then
    raise exception 'You can''t decide a dispute you''re part of.' using errcode = '42501';
  end if;
  return d;
end;
$$;

-- Waiting for the team, the soonest reply-by first (done when).
create function public.staff_disputes(session_token_hash bytea)
returns table (
  reference text, kind text, source text, reason text, status text, reach text, cyberx_id text,
  display_name text, payee_name text, amount bigint, held bigint, reply_by timestamptz,
  acknowledged_at timestamptz, created_at timestamptz, picked_by_me boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select d.reference, d.kind, d.source, d.reason, d.status, d.reach, p.cyberx_id, p.display_name,
           d.payee_name, d.amount, d.held, d.reply_by, d.acknowledged_at, d.created_at, d.picked_by = staff
      from public.disputes d
      left join public.profiles p on p.id = d.owner
     where d.status in ('open', 'in_review', 'second_look')
     order by d.reply_by, d.created_at
     limit 100;
end;
$$;

-- One, in full: the payment, the receiver's balance now, the events, the
-- photos' ids and Ask X's chat.
create function public.staff_dispute(session_token_hash bytea, ref text)
returns table (
  reference text, kind text, source text, reason text, status text, final boolean, reach text,
  cyberx_id text, display_name text, payment_ref text, payment_kind text, payee_name text,
  receiver_cyberx_id text, receiver_balance bigint, amount bigint, fee bigint, paid_at timestamptz, about text,
  held bigint, returned bigint, bank_alerted_at timestamptz, reply_by timestamptz, acknowledged_at timestamptz,
  closed_by_me boolean, transcript jsonb, events jsonb, photos jsonb
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select d.reference, d.kind, d.source, d.reason, d.status, d.final, d.reach, p.cyberx_id, p.display_name,
           d.payment_ref, d.payment_kind, d.payee_name, rp.cyberx_id,
           case when d.receiver is not null then
             (select a.balance from public.ledger_accounts a where a.id = public.wallet_of(d.receiver)) end,
           d.amount, d.fee, d.paid_at, d.about, d.held, d.returned, d.bank_alerted_at, d.reply_by, d.acknowledged_at,
           d.closed_by = staff, d.transcript,
           coalesce((select jsonb_agg(jsonb_build_object('who', e.who, 'what', e.what, 'body', e.body,
                                                         'photos', e.photos, 'at', e.created_at) order by e.id)
                       from public.dispute_events e where e.dispute = d.id), '[]'::jsonb),
           coalesce((select jsonb_agg(ph.id order by ph.created_at) from public.dispute_photos ph
                      where ph.dispute = d.id), '[]'::jsonb)
      from public.disputes d
      left join public.profiles p on p.id = d.owner
      left join public.profiles rp on rp.id = d.receiver
     where d.reference = upper(ref);
end;
$$;

-- A photo, for the team. Every look is logged.
create function public.staff_dispute_photo(session_token_hash bytea, photo uuid)
returns table (content_type text, body bytea)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  ph public.dispute_photos%rowtype;
begin
  select * into ph from public.dispute_photos x where x.id = photo and x.dispute is not null;
  if ph.id is null then
    return;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, ph.owner, 'staff.dispute_photo_viewed', jsonb_build_object('photo', ph.id));
  return query select ph.content_type, ph.body;
end;
$$;

-- Picked up (2.02b "A support agent picked this up"; a complaint's "we've
-- started"). picked | not_found.
create function public.staff_dispute_pick(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes := public.dispute_for_staff(session_token_hash, ref);
begin
  if d.id is null or d.status <> 'open' then
    return 'not_found';
  end if;
  update public.disputes x set status = 'in_review', picked_by = staff,
         acknowledged_at = case when d.kind = 'complaint' then now() end
   where x.id = d.id;
  insert into public.dispute_events (dispute, who, what, staff) values (d.id, 'team', 'picked_up', staff);
  perform public.notify(d.owner, 'disputes', 'dispute_update',
                        jsonb_build_object('reference', d.reference, 'what', 'picked_up'));
  return 'picked';
end;
$$;

-- A note to the person (2.02b "Cyber X: We've asked Tunde…"). noted | not_found.
create function public.staff_dispute_note(session_token_hash bytea, ref text, words text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes := public.dispute_for_staff(session_token_hash, ref);
begin
  if d.id is null or d.status not in ('open', 'in_review', 'second_look') then
    return 'not_found';
  end if;
  if char_length(btrim(coalesce(words, ''))) not between 5 and 600 then
    raise exception 'Write the note (5 to 600 characters).' using errcode = '22023';
  end if;
  insert into public.dispute_events (dispute, who, what, body, staff) values (d.id, 'team', 'note', btrim(words), staff);
  perform public.notify(d.owner, 'disputes', 'dispute_update',
                        jsonb_build_object('reference', d.reference, 'what', 'note'));
  return 'noted';
end;
$$;

-- Hold up to the disputed amount still in the receiver's wallet (decision
-- 1). Returns how much is held now; 0 when nothing could be.
create function public.staff_dispute_hold(session_token_hash bytea, ref text, how_much bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes := public.dispute_for_staff(session_token_hash, ref);
  wallet uuid;
  have bigint;
  taking bigint;
begin
  if d.id is null or d.status not in ('open', 'in_review', 'second_look') or d.reach <> 'inside' or d.receiver is null then
    return 0;
  end if;
  wallet := public.wallet_of(d.receiver);
  select a.balance into have from public.ledger_accounts a where a.id = wallet for update;
  taking := least(coalesce(how_much, 0), d.amount - d.held, greatest(have, 0));
  if taking <= 0 then
    return d.held;
  end if;
  perform public.ledger_post_lines('dispute_hold', 'dispute-hold-' || d.id || '-' || d.held, d.reference, staff,
    array[wallet, public.ledger_system_account('dispute_holding')], array[-taking, taking]);
  update public.disputes x set held = d.held + taking where x.id = d.id;
  insert into public.dispute_events (dispute, who, what, body, staff)
  values (d.id, 'team', 'held', null, staff);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, d.receiver, 'staff.dispute_hold', jsonb_build_object('reference', d.reference, 'amount', taking));
  perform public.notify(d.receiver, 'disputes', 'dispute_hold',
                        jsonb_build_object('amount', taking, 'payment', d.payment_ref));
  return d.held + taking;
end;
$$;

-- In the person's favour (2.03): anything held goes to them, with the fee.
-- resolved | not_found | not_yours (the second look is someone else's).
create function public.staff_dispute_resolve(session_token_hash bytea, ref text, words text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes := public.dispute_for_staff(session_token_hash, ref);
  back bigint;
  fee_back bigint := 0;
begin
  if d.id is null or d.status not in ('open', 'in_review', 'second_look') then
    return 'not_found';
  end if;
  if d.status = 'second_look' and d.closed_by = staff then
    return 'not_yours';
  end if;
  if char_length(btrim(coalesce(words, ''))) not between 5 and 600 then
    raise exception 'Say what was decided (5 to 600 characters).' using errcode = '22023';
  end if;
  back := d.held - d.returned;
  if back > 0 and d.owner is not null then
    fee_back := coalesce(d.fee, 0);
    perform public.ledger_post_lines('dispute_return', 'dispute-return-' || d.id, d.reference, staff,
      array[public.ledger_system_account('dispute_holding'), public.ledger_system_account('fees'), public.wallet_of(d.owner)],
      array[-back, -fee_back, back + fee_back]);
  end if;
  update public.disputes x
     set status = 'resolved', final = true, outcome = btrim(words), closed_at = now(),
         returned = d.returned + greatest(back, 0),
         closed_by = case when d.status = 'second_look' then d.closed_by else staff end,
         second_by = case when d.status = 'second_look' then staff end
   where x.id = d.id;
  insert into public.dispute_events (dispute, who, what, body, staff) values (d.id, 'team', 'resolved', btrim(words), staff);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, d.owner, 'staff.dispute_resolved',
          jsonb_build_object('reference', d.reference, 'returned', greatest(back, 0), 'fee', fee_back));
  perform public.notify(d.owner, 'disputes', 'dispute_resolved',
                        jsonb_build_object('reference', d.reference, 'amount', greatest(back, 0) + fee_back));
  if back > 0 and d.receiver is not null then
    perform public.notify(d.receiver, 'disputes', 'dispute_hold_returned',
                          jsonb_build_object('amount', back, 'payment', d.payment_ref));
  end if;
  return 'resolved';
end;
$$;

-- Not in the person's favour (2.03b), or the second look's answer (2.03c,
-- final). Anything held goes back to the receiver. closed | not_found |
-- not_yours.
create function public.staff_dispute_close(session_token_hash bytea, ref text, words text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes := public.dispute_for_staff(session_token_hash, ref);
  second boolean;
begin
  if d.id is null or d.status not in ('open', 'in_review', 'second_look') then
    return 'not_found';
  end if;
  second := d.status = 'second_look';
  if second and d.closed_by = staff then
    return 'not_yours';
  end if;
  if char_length(btrim(coalesce(words, ''))) not between 5 and 600 then
    raise exception 'Say why (5 to 600 characters).' using errcode = '22023';
  end if;
  perform public.dispute_release_hold(d.id, staff);
  update public.disputes x
     set status = 'closed', closed_at = now(),
         final = second or d.kind = 'complaint',
         outcome = case when second then d.outcome else btrim(words) end,
         closed_by = case when second then d.closed_by else staff end,
         second_by = case when second then staff end
   where x.id = d.id;
  insert into public.dispute_events (dispute, who, what, body, staff) values (d.id, 'team', 'closed', btrim(words), staff);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, d.owner, 'staff.dispute_closed', jsonb_build_object('reference', d.reference, 'final', second));
  perform public.notify(d.owner, 'disputes', 'dispute_closed',
                        jsonb_build_object('reference', d.reference, 'final', second or d.kind = 'complaint'));
  return 'closed';
end;
$$;

-- 1.05c "we alert the receiver's bank if it has left Cyber X": simulated,
-- labelled Test on the team page (decision 3). alerted | not_found.
create function public.staff_dispute_alert_bank(session_token_hash bytea, ref text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.disputes := public.dispute_for_staff(session_token_hash, ref);
begin
  if d.id is null or d.reach <> 'left' or d.bank_alerted_at is not null
     or d.status not in ('open', 'in_review', 'second_look') then
    return 'not_found';
  end if;
  update public.disputes x set bank_alerted_at = now() where x.id = d.id;
  insert into public.dispute_events (dispute, who, what, staff) values (d.id, 'team', 'bank_alerted', staff);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, d.owner, 'staff.dispute_bank_alerted', jsonb_build_object('reference', d.reference, 'simulated', true));
  return 'alerted';
end;
$$;

-- The daily job: photos never sent with a report go after a day.
create function public.dispute_photos_forget()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  gone integer;
begin
  delete from public.dispute_photos ph where ph.dispute is null and ph.created_at < now() - interval '1 day';
  get diagnostics gone = row_count;
  return gone;
end;
$$;

-- ---------------------------------------------------------------------------
-- History and Home: a hold, a return and a release are wallet movements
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
    join public.ledger_entries e on e.id = mine.entry_id and e.kind in ('test_money', 'transfer', 'code_fee',
                                                                               'dispute_hold', 'dispute_return', 'dispute_release')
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
  money_in boolean := h_kind in ('received', 'test_money', 'added', 'dispute_return', 'dispute_release')
                      or (h_kind = 'transfer' and h_amount > 0);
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
    or (h_kind in ('test_money', 'transfer', 'code_fee', 'dispute_hold', 'dispute_return', 'dispute_release')
        and 'other' = any(kinds))) then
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
     or (h_kind = 'online' and position(wanted in 'online payment') > 0)
     or (h_kind like 'dispute_%' and position(wanted in 'dispute') > 0) then
    return true;
  end if;
  if digits ~ '^[0-9]+(\.[0-9]{1,2})?$' and wanted ~ '^[^a-z]*$' then
    minor := round(digits::numeric * 100)::bigint;
    return abs(h_amount) = minor or abs(h_amount) + h_fee = minor;
  end if;
  return false;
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
                                'online_charge', 'dispute_hold', 'dispute_return', 'dispute_release')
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

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.dispute_rules_for(uuid),
  public.dispute_working_days(timestamptz, integer, text),
  public.dispute_new_reference(text, timestamptz),
  public.dispute_attach_photos(uuid, uuid, bigint, uuid[]),
  public.dispute_payment_rows(uuid),
  public.dispute_payments(bytea, text, integer),
  public.dispute_payment(bytea, text),
  public.dispute_photo_add(bytea, text, bytea),
  public.dispute_open(bytea, text, text, text, uuid[], text),
  public.complaint_open(bytea, text, text, uuid[], text),
  public.askx_talk_to_person(bytea),
  public.account_secure(bytea, text),
  public.account_secure_state(bytea),
  public.account_secure_pin_set(),
  public.disputes_mine(bytea),
  public.dispute_mine(bytea, text),
  public.dispute_add(bytea, text, text, uuid[]),
  public.dispute_look_again(bytea, text, text, uuid[]),
  public.dispute_withdraw(bytea, text),
  public.dispute_release_hold(uuid, uuid),
  public.dispute_for_staff(bytea, text),
  public.staff_disputes(bytea),
  public.staff_dispute(bytea, text),
  public.staff_dispute_photo(bytea, uuid),
  public.staff_dispute_pick(bytea, text),
  public.staff_dispute_note(bytea, text, text),
  public.staff_dispute_hold(bytea, text, bigint),
  public.staff_dispute_resolve(bytea, text, text),
  public.staff_dispute_close(bytea, text, text),
  public.staff_dispute_alert_bank(bytea, text),
  public.dispute_photos_forget()
  from public, anon, authenticated, service_role;

grant execute on function
  public.dispute_payments(bytea, text, integer),
  public.dispute_payment(bytea, text),
  public.dispute_photo_add(bytea, text, bytea),
  public.dispute_open(bytea, text, text, text, uuid[], text),
  public.complaint_open(bytea, text, text, uuid[], text),
  public.askx_talk_to_person(bytea),
  public.account_secure(bytea, text),
  public.account_secure_state(bytea),
  public.disputes_mine(bytea),
  public.dispute_mine(bytea, text),
  public.dispute_add(bytea, text, text, uuid[]),
  public.dispute_look_again(bytea, text, text, uuid[]),
  public.dispute_withdraw(bytea, text),
  public.staff_disputes(bytea),
  public.staff_dispute(bytea, text),
  public.staff_dispute_photo(bytea, uuid),
  public.staff_dispute_pick(bytea, text),
  public.staff_dispute_note(bytea, text, text),
  public.staff_dispute_hold(bytea, text, bigint),
  public.staff_dispute_resolve(bytea, text, text),
  public.staff_dispute_close(bytea, text, text),
  public.staff_dispute_alert_bank(bytea, text),
  public.dispute_photos_forget()
  to service_role;
