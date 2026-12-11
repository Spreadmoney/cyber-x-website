-- ===========================================================================
-- M5 part 1: notifications, the outbox, settings and push subscriptions
--
-- Every notification is written by the database from the audit log it
-- already keeps, in the same transaction as the change, with an outbox row
-- for each channel that should carry it. The app writes the words from the
-- facts (money formatted by the country pack) and the server sends the
-- outbox at once (Ayora, 19 Nov: from the app server, push for both).
--
-- Never for the person: the duress PIN, staff look-ups, failed tries.
-- Security and Disputes can't be switched off and ignore quiet hours.
-- Quiet hours only hold back push: the notification is in the inbox at
-- once ("waiting in your inbox in the morning", NTF 3.03).
-- ===========================================================================

create table public.notifications (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  category text not null
    check (category in ('money_in', 'money_out', 'requests', 'mutuals', 'security', 'account', 'disputes')),
  kind text not null check (kind ~ '^[a-z]+(_[a-z]+)*$'),
  -- What the words are made from: an amount, a name, a phone's label.
  facts jsonb not null default '{}'::jsonb check (jsonb_typeof(facts) = 'object'),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  -- Arrived during quiet hours: in the inbox, with no push.
  held boolean not null default false
);
create index notifications_user on public.notifications (user_id, id desc);
create index notifications_unread on public.notifications (user_id) where read_at is null;

create table public.notification_outbox (
  id bigint generated always as identity primary key,
  notification_id bigint not null references public.notifications (id) on delete cascade,
  channel text not null check (channel in ('push', 'email')),
  -- Only these phones (the old phone after a move); null: every phone in use.
  device_ids uuid[],
  created_at timestamptz not null default now(),
  claimed_at timestamptz,
  attempts integer not null default 0,
  sent_at timestamptz,
  -- sent | simulated | no_phone | failed
  outcome text check (outcome is null or outcome in ('sent', 'simulated', 'no_phone', 'failed'))
);
create index notification_outbox_due on public.notification_outbox (id) where sent_at is null;

-- Each person's switches, only where they differ from the defaults.
create table public.notification_prefs (
  user_id uuid not null references public.profiles (id) on delete cascade,
  category text not null
    check (category in ('money_in', 'money_out', 'requests', 'mutuals', 'security', 'account', 'disputes')),
  push boolean not null,
  email boolean not null,
  primary key (user_id, category)
);

create table public.quiet_hours (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  is_on boolean not null default false,
  starts time not null default '22:00',
  ends time not null default '07:00',
  check (starts <> ends)
);

-- A phone's Web Push subscription. One per phone; it goes with the phone.
create table public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  device_id uuid not null unique references public.devices (id) on delete cascade,
  endpoint text not null unique check (endpoint ~ '^https://' and char_length(endpoint) <= 1000),
  p256dh text not null check (p256dh ~ '^[A-Za-z0-9_-]{80,100}$'),
  auth text not null check (auth ~ '^[A-Za-z0-9_-]{16,32}$'),
  created_at timestamptz not null default now(),
  last_ok_at timestamptz
);

alter table public.notifications enable row level security;
alter table public.notification_outbox enable row level security;
alter table public.notification_prefs enable row level security;
alter table public.quiet_hours enable row level security;
alter table public.push_subscriptions enable row level security;
revoke all on public.notifications, public.notification_outbox, public.notification_prefs,
  public.quiet_hours, public.push_subscriptions from public, anon, authenticated;
comment on table public.notifications is 'Each person''s notifications (NTF 1). Server only.';
comment on table public.notification_outbox is 'Push and email waiting to go out. Server only.';
comment on table public.notification_prefs is 'Notification switches that differ from the defaults (NTF 3.01). Server only.';
comment on table public.quiet_hours is 'Quiet hours (NTF 3.03). Server only.';
comment on table public.push_subscriptions is 'Each phone''s Web Push subscription. Server only.';

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------

-- Can't be switched off (NTF 3.02), and come through in quiet hours.
create function public.notify_locked(category text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select category in ('security', 'disputes')
$$;

-- The switches for one category: the person's, or the defaults (push on;
-- email on for security only), with the locked ones always on.
create function public.notify_pref(owner uuid, which text)
returns table (push boolean, email boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select case when public.notify_locked(which) then true else coalesce(p.push, true) end,
         case when public.notify_locked(which) then true else coalesce(p.email, false) end
    from (select 1) one
    left join public.notification_prefs p on p.user_id = owner and p.category = which
$$;

-- Is it quiet hours now, where the person lives?
create function public.notify_quiet_now(owner uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case when q.starts < q.ends then here >= q.starts and here < q.ends
                else here >= q.starts or here < q.ends end
      from public.quiet_hours q,
           lateral (select (now() at time zone (public.app_state_rules_for(owner)).time_zone)::time as here) t
     where q.user_id = owner and q.is_on
  ), false)
$$;

-- ---------------------------------------------------------------------------
-- Writing a notification
-- ---------------------------------------------------------------------------

create function public.notify(
  owner uuid, which text, what text, facts jsonb, only_phones uuid[] default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  pref record;
  quiet boolean;
  made bigint;
begin
  if not exists (select 1 from public.profiles p where p.id = owner and p.purged_at is null) then
    return null;
  end if;
  select * into pref from public.notify_pref(owner, which);
  quiet := not public.notify_locked(which) and public.notify_quiet_now(owner);
  insert into public.notifications (user_id, category, kind, facts, held)
  values (owner, which, what, coalesce(facts, '{}'::jsonb), quiet)
  returning id into made;
  if (pref.push and not quiet) or only_phones is not null then
    insert into public.notification_outbox (notification_id, channel, device_ids)
    values (made, 'push', only_phones);
  end if;
  if pref.email and only_phones is null then
    insert into public.notification_outbox (notification_id, channel) values (made, 'email');
  end if;
  -- Tells the app server, on its own line to the database, that there's
  -- something to send (no extra trip). Off in tests and anywhere else.
  if current_setting('cx.notices', true) = 'on' then
    raise notice 'cx-outbox';
  end if;
  return made;
end;
$$;

-- From the audit log: which changes the person hears about, and the facts.
create function public.notify_from_audit()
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
create trigger audit_log_notify after insert on public.audit_log
  for each row execute function public.notify_from_audit();

-- ---------------------------------------------------------------------------
-- Sending (the app server)
-- ---------------------------------------------------------------------------

-- Takes up to how_many waiting rows (and any claimed over a minute ago
-- that never finished), with what's needed to send them.
create function public.outbox_claim(how_many integer)
returns table (
  id bigint, channel text, user_id uuid, category text, kind text, facts jsonb, created_at timestamptz,
  notification bigint, phones jsonb, email text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  return query
    with due as (
      select o.id from public.notification_outbox o
       where o.sent_at is null
         and (o.claimed_at is null or o.claimed_at < now() - interval '1 minute')
         and o.attempts < 5
       order by o.id
       limit greatest(1, least(how_many, 100))
         for update skip locked
    ), taken as (
      update public.notification_outbox o
         set claimed_at = now(), attempts = o.attempts + 1
        from due where o.id = due.id
      returning o.*
    )
    select t.id, t.channel, n.user_id, n.category, n.kind, n.facts, n.created_at, n.id,
           case when t.channel = 'push' then coalesce((
             select jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint,
                                                 'p256dh', s.p256dh, 'auth', s.auth))
               from public.push_subscriptions s
               join public.devices x on x.id = s.device_id
              where s.user_id = n.user_id
                and (case when t.device_ids is null then x.is_active else x.id = any(t.device_ids) end)
           ), '[]'::jsonb) end,
           case when t.channel = 'email' then (select u.email::text from auth.users u where u.id = n.user_id) end
      from taken t join public.notifications n on n.id = t.notification_id
     order by t.id;
end;
$$;

-- sent | simulated | no_phone | failed (tried again, up to 5 times).
create function public.outbox_done(row_id bigint, how text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if how not in ('sent', 'simulated', 'no_phone', 'failed') then
    raise exception 'Unknown outcome.' using errcode = '22023';
  end if;
  update public.notification_outbox
     set sent_at = case when how = 'failed' and attempts < 5 then null else now() end,
         claimed_at = case when how = 'failed' then null else claimed_at end,
         outcome = how
   where id = row_id;
end;
$$;

-- A push service said the subscription is gone (404 or 410), or it worked.
create function public.push_subscription_gone(subscription uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from public.push_subscriptions where id = subscription
$$;

create function public.push_subscription_ok(subscription uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.push_subscriptions set last_ok_at = now() where id = subscription
$$;

-- ---------------------------------------------------------------------------
-- This phone's push (ACC 2.09, NTF 3.01b)
-- ---------------------------------------------------------------------------

create function public.push_subscribe(session_token_hash bytea, push_endpoint text, key text, secret text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if s.device_id is null then
    raise exception 'This session has no phone.' using errcode = '42501';
  end if;
  -- An endpoint belongs to one phone: taken over if another account had it.
  delete from public.push_subscriptions where endpoint = push_endpoint and device_id <> s.device_id;
  insert into public.push_subscriptions (user_id, device_id, endpoint, p256dh, auth)
  values (s.user_id, s.device_id, push_endpoint, key, secret)
  on conflict (device_id) do update
     set endpoint = excluded.endpoint, p256dh = excluded.p256dh, auth = excluded.auth,
         user_id = excluded.user_id, created_at = now(), last_ok_at = null;
end;
$$;

create function public.push_unsubscribe(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  delete from public.push_subscriptions where device_id = s.device_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- The inbox (NTF 1) and settings (NTF 3)
-- ---------------------------------------------------------------------------

-- Newest first; tab: all | security; before: the last id already shown.
create function public.inbox_list(session_token_hash bytea, tab text, before bigint, how_many integer)
returns table (id bigint, category text, kind text, facts jsonb, created_at timestamptz, is_read boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  if tab not in ('all', 'security') or how_many is null or how_many not between 1 and 100 then
    raise exception 'Ask for all or security, 1 to 100.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select n.id, n.category, n.kind, n.facts, n.created_at, n.read_at is not null
      from public.notifications n
     where n.user_id = s.user_id
       and (tab = 'all' or n.category = 'security')
       and (before is null or n.id < before)
     order by n.id desc
     limit how_many;
end;
$$;

create function public.inbox_unread(session_token_hash bytea)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select count(*)::int from public.notifications n where n.user_id = s.user_id and n.read_at is null);
end;
$$;

-- For Home's bell and the open app's check for news: the newest
-- notification's id, its words' facts, and how many are unread.
create function public.inbox_head(session_token_hash bytea)
returns table (latest bigint, category text, kind text, facts jsonb, created_at timestamptz, unread integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select n.id, n.category, n.kind, n.facts, n.created_at,
           (select count(*)::int from public.notifications u where u.user_id = s.user_id and u.read_at is null)
      from (select 1) one
      left join lateral (
        select x.* from public.notifications x where x.user_id = s.user_id order by x.id desc limit 1
      ) n on true;
end;
$$;

-- One notification (NTF 1.02), marked read; nothing if it isn't theirs.
create function public.inbox_open(session_token_hash bytea, which bigint)
returns table (id bigint, category text, kind text, facts jsonb, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    update public.notifications n set read_at = coalesce(n.read_at, now())
     where n.id = which and n.user_id = s.user_id
    returning n.id, n.category, n.kind, n.facts, n.created_at;
end;
$$;

create function public.inbox_read_all(session_token_hash bytea)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  n integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  update public.notifications set read_at = now() where user_id = s.user_id and read_at is null;
  get diagnostics n = row_count;
  return n;
end;
$$;

-- NTF 3.01: every category's switches, which are locked, quiet hours, and
-- whether this phone has push.
create function public.notify_settings(session_token_hash bytea)
returns table (category text, push boolean, email boolean, locked boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.category, p.push, p.email, public.notify_locked(c.category)
      from unnest(array['money_in', 'money_out', 'requests', 'mutuals', 'security', 'account', 'disputes'])
           with ordinality as c(category, place),
           lateral public.notify_pref(s.user_id, c.category) p
     order by c.place;
end;
$$;

create function public.notify_set(session_token_hash bytea, which text, channel text, turned_on boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  now_pref record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if which not in ('money_in', 'money_out', 'requests', 'mutuals', 'security', 'account', 'disputes')
     or channel not in ('push', 'email') or turned_on is null then
    raise exception 'Choose a category and push or email.' using errcode = '22023';
  end if;
  if public.notify_locked(which) then
    return 'locked';
  end if;
  select * into now_pref from public.notify_pref(s.user_id, which);
  insert into public.notification_prefs (user_id, category, push, email)
  values (s.user_id, which,
          case when channel = 'push' then turned_on else now_pref.push end,
          case when channel = 'email' then turned_on else now_pref.email end)
  on conflict (user_id, category) do update
     set push = excluded.push, email = excluded.email;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'notifications.changed',
          jsonb_build_object('category', which, 'channel', channel, 'on', turned_on), s.device_id);
  return 'saved';
end;
$$;

create function public.quiet_hours_get(session_token_hash bytea)
returns table (is_on boolean, starts time, ends time, has_push boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select coalesce(q.is_on, false), coalesce(q.starts, '22:00'::time), coalesce(q.ends, '07:00'::time),
           exists (select 1 from public.push_subscriptions x where x.device_id = s.device_id)
      from (select 1) one
      left join public.quiet_hours q on q.user_id = s.user_id;
end;
$$;

create function public.quiet_hours_set(session_token_hash bytea, turned_on boolean, from_time time, to_time time)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if turned_on is null or from_time is null or to_time is null or from_time = to_time
     or extract(minute from from_time)::int % 15 <> 0 or extract(minute from to_time)::int % 15 <> 0 then
    raise exception 'Choose two different times, on the quarter hour.' using errcode = '22023';
  end if;
  insert into public.quiet_hours (user_id, is_on, starts, ends)
  values (s.user_id, turned_on, from_time, to_time)
  on conflict (user_id) do update set is_on = excluded.is_on, starts = excluded.starts, ends = excluded.ends;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'notifications.quiet_hours',
          jsonb_build_object('on', turned_on, 'from', from_time, 'to', to_time), s.device_id);
end;
$$;

-- Twelve months in the inbox, then gone (the daily job).
create function public.notifications_tidy()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  n integer;
begin
  delete from public.notifications where created_at < now() - interval '12 months';
  get diagnostics n = row_count;
  return n;
end;
$$;

-- Delete my data (M15): notifications, settings and push go too.
create function public.notifications_purged()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.notifications where user_id = new.id;
  delete from public.notification_prefs where user_id = new.id;
  delete from public.quiet_hours where user_id = new.id;
  delete from public.push_subscriptions where user_id = new.id;
  return null;
end;
$$;
create trigger profiles_notifications_purged after update of purged_at on public.profiles
  for each row when (new.purged_at is not null and old.purged_at is null)
  execute function public.notifications_purged();

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.notify_locked(text),
  public.notify_pref(uuid, text),
  public.notify_quiet_now(uuid),
  public.notify(uuid, text, text, jsonb, uuid[]),
  public.notify_from_audit(),
  public.outbox_claim(integer),
  public.outbox_done(bigint, text),
  public.push_subscription_gone(uuid),
  public.push_subscription_ok(uuid),
  public.push_subscribe(bytea, text, text, text),
  public.push_unsubscribe(bytea),
  public.inbox_list(bytea, text, bigint, integer),
  public.inbox_unread(bytea),
  public.inbox_head(bytea),
  public.inbox_open(bytea, bigint),
  public.inbox_read_all(bytea),
  public.notify_settings(bytea),
  public.notify_set(bytea, text, text, boolean),
  public.quiet_hours_get(bytea),
  public.quiet_hours_set(bytea, boolean, time, time),
  public.notifications_tidy(),
  public.notifications_purged()
  from public, anon, authenticated, service_role;

grant execute on function
  public.outbox_claim(integer),
  public.outbox_done(bigint, text),
  public.push_subscription_gone(uuid),
  public.push_subscription_ok(uuid),
  public.push_subscribe(bytea, text, text, text),
  public.push_unsubscribe(bytea),
  public.inbox_list(bytea, text, bigint, integer),
  public.inbox_unread(bytea),
  public.inbox_head(bytea),
  public.inbox_open(bytea, bigint),
  public.inbox_read_all(bytea),
  public.notify_settings(bytea),
  public.notify_set(bytea, text, text, boolean),
  public.quiet_hours_get(bytea),
  public.quiet_hours_set(bytea, boolean, time, time),
  public.notifications_tidy()
  to service_role;
