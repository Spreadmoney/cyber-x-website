-- M15 part 6: Privacy, your data, and closing (PRF 6.01–6.03, 8.02–8.03).
--
-- Rules:
-- - Privacy (6.01) shows what was agreed and when. The two choices (news
--   and offers; finding mutuals in contacts) can be changed any time.
-- - Download my data (6.02): after "Confirm it's you", a copy of what we
--   hold (details, consents, sign-ins, security changes) for 24 hours. Never
--   a hash, a code or a document photo.
-- - Close account (8.02): typed CLOSE, then "Confirm it's you". Refused while
--   money is in the wallet, an obligation is part-paid or a dispute is open
--   (none of these exist until M4 and M16). Closing ends every session and
--   stops the alias and Cyber X ID at once; the alias is held for 5 years.
-- - Delete my data (Ayora, 17 Nov): 30 days after closing (the team can
--   reopen the account until then), a daily job deletes the personal data.
--   Kept for five years, as the law requires: payment records, the ID
--   checks (name, date of birth, NIN and BVN as hashes and last 4 digits)
--   and the audit log. After five years those go too, all but the audit
--   log (how long that is kept is an open question).

alter table public.consents drop constraint consents_kind_check;
alter table public.consents
  add constraint consents_kind_check check (kind in ('adult', 'terms', 'nin_check', 'selfie', 'news', 'contacts'));

alter table public.profiles add column closed_at timestamptz;
alter table public.profiles add column purge_after timestamptz;
alter table public.profiles add column purged_at timestamptz;

-- ---------------------------------------------------------------------------
-- 6.01 · Privacy and data
-- ---------------------------------------------------------------------------

create function public.privacy_state(session_token_hash bytea)
returns table (kind text, given_at timestamptz, version text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select c.kind, c.given_at, c.version from public.consents c
     where c.user_id = s.user_id and c.withdrawn_at is null
    union all
    -- The BVN check (IDN 2.03) was agreed with the partner bank's code.
    select 'bvn_check', t.updated_at, null from public.tier2_checks t
     where t.user_id = s.user_id and t.step = 'done';
end;
$$;

-- News and offers, or finding mutuals in contacts: on or off.
create function public.privacy_set_choice(session_token_hash bytea, choice text, turned_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  version text;
begin
  if choice not in ('news', 'contacts') then
    raise exception 'Only news and contacts are choices.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  if turned_on then
    select c.version into version from public.consents c
     where c.user_id = s.user_id and c.kind = 'terms' and c.withdrawn_at is null;
    insert into public.consents (user_id, kind, version, given_at)
    select s.user_id, choice, coalesce(version, to_char(now(), 'YYYY-MM-DD')), now()
     where not exists (select 1 from public.consents c
                        where c.user_id = s.user_id and c.kind = choice and c.withdrawn_at is null);
  else
    update public.consents set withdrawn_at = now()
     where user_id = s.user_id and kind = choice and withdrawn_at is null;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, case when turned_on then 'consent.given' else 'consent.withdrawn' end,
          jsonb_build_object('kind', choice), s.device_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- 6.02 · Download my data
-- ---------------------------------------------------------------------------

create table public.data_exports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  made_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours'
);
create index data_exports_user on public.data_exports (user_id, made_at desc);
alter table public.data_exports enable row level security;
revoke all on public.data_exports from public, anon, authenticated;

-- After "Confirm it's you" for downloading: a copy ready for 24 hours.
create function public.data_export_make(session_token_hash bytea)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  made uuid;
begin
  select * into s from public.approval_session(session_token_hash);
  if not exists (
    select 1 from public.approvals a
     where a.session_id = s.session_id and a.kind = 'download_data' and a.status = 'used'
       and a.used_at > now() - interval '10 minutes'
  ) then
    raise exception 'Confirm it''s you first.' using errcode = '42501';
  end if;
  insert into public.data_exports (user_id) values (s.user_id) returning id into made;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'data.exported', jsonb_build_object('export', made), s.device_id);
  return made;
end;
$$;

-- The copy itself, for this person's own export while it lasts.
create function public.data_export_read(session_token_hash bytea, export uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  owner uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select e.user_id into owner from public.data_exports e
   where e.id = export and e.user_id = s.user_id and e.expires_at > now();
  if owner is null then
    return null;
  end if;
  return jsonb_build_object(
    'made_at', now(),
    'account', (
      select jsonb_build_object(
        'cyberx_id', p.cyberx_id, 'alias', p.alias, 'first_name', p.display_name,
        'legal_name', c.legal_name, 'date_of_birth', c.birth_date,
        'nin_last4', c.nin_last4,
        'bvn_last4', (select t.bvn_last4 from public.tier2_checks t where t.user_id = p.id and t.step = 'done'),
        'phone', '+' || u.phone, 'email', u.email, 'tier', p.tier, 'status', p.status,
        'opened_at', p.opened_at, 'created_at', p.created_at)
        from public.profiles p join auth.users u on u.id = p.id
        left join public.identity_checks c on c.user_id = p.id and c.step = 'done'
       where p.id = owner),
    'address', (
      select jsonb_build_object('street', t.street, 'city', t.city, 'region', t.region)
        from public.tier3_checks t where t.user_id = owner and t.street is not null),
    'consents', coalesce((
      select jsonb_agg(jsonb_build_object('kind', c.kind, 'version', c.version,
                                          'given_at', c.given_at, 'withdrawn_at', c.withdrawn_at)
                       order by c.given_at)
        from public.consents c where c.user_id = owner), '[]'::jsonb),
    'devices', coalesce((
      select jsonb_agg(jsonb_build_object('label', d.label, 'platform', d.platform,
                                          'active', d.is_active, 'since', d.activated_at)
                       order by d.activated_at)
        from public.devices d where d.user_id = owner), '[]'::jsonb),
    'trusted_countries', coalesce((
      select jsonb_agg(t.country_code order by t.country_code)
        from public.trusted_countries t where t.user_id = owner), '[]'::jsonb),
    -- Everything the log holds about this person, but never what it says
    -- about the team or the duress PIN.
    'activity', coalesce((
      select jsonb_agg(jsonb_build_object('when', a.occurred_at, 'what', a.action) order by a.id)
        from public.audit_log a
       where a.subject_id = owner and a.action !~ '^(staff|security)\.'), '[]'::jsonb)
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 8.02 · Close account
-- ---------------------------------------------------------------------------

-- What stops a closing. Money and disputes arrive with M4 and M16; until
-- then there is nothing, and each module adds its own check here.
create function public.account_close_blockers(owner uuid)
returns table (blocker text, detail text)
language sql
stable
security definer
set search_path = ''
as $$
  select null::text, null::text where false
$$;

create function public.account_close_check(session_token_hash bytea)
returns table (blocker text, detail text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query select * from public.account_close_blockers(s.user_id);
end;
$$;

-- 'closed' | 'blocked' | 'not_confirmed'
create function public.account_close(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  p public.profiles%rowtype;
begin
  select * into s from public.approval_session(session_token_hash);
  if s.session_id is null then
    raise exception 'There is no unlocked session here.' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.approvals a
     where a.session_id = s.session_id and a.kind = 'close_account' and a.status = 'used'
       and a.used_at > now() - interval '10 minutes'
  ) then
    return 'not_confirmed';
  end if;
  if exists (select 1 from public.account_close_blockers(s.user_id)) then
    return 'blocked';
  end if;
  select * into p from public.profiles x where x.id = s.user_id for update;
  perform set_config('cx.actor', s.user_id::text, true);
  -- The alias stops paying at once and is held for five years.
  if p.alias is not null then
    insert into public.alias_holds (alias, owner, reason, held_until)
    values (p.alias, p.id, 'closed', now() + (select held_after_close from public.alias_rules()))
    on conflict (alias) do update
      set owner = excluded.owner, reason = excluded.reason, held_until = excluded.held_until;
  end if;
  update public.profiles
     set status = 'closed', alias = null, closed_at = now(), purge_after = now() + interval '30 days'
   where id = p.id;
  perform set_config('cx.actor', '', true);
  update public.sessions set ended_at = now(), ended_reason = 'account_unavailable'
   where user_id = p.id and ended_at is null;
  -- The website's sessions end too (W2).
  update web.sessions set ended_at = now(), ended_reason = 'account_unavailable'
   where user_id = p.id and ended_at is null;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (p.id, p.id, 'account.closed',
          jsonb_build_object('alias', p.alias, 'purge_after', now() + interval '30 days'), s.device_id);
  return 'closed';
end;
$$;

-- The team can reopen a closed account during its 30 days (not after the
-- data is gone). The alias comes back if nobody else has it.
create function public.staff_reopen(session_token_hash bytea, target uuid, note text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  p public.profiles%rowtype;
  old_alias text;
begin
  if note is null or char_length(btrim(note)) < 10 then
    raise exception 'Say how you checked it''s the owner.' using errcode = '22023';
  end if;
  select * into p from public.profiles x where x.id = target for update;
  if p.id is null or p.status <> 'closed' or p.purged_at is not null then
    return 'not_closed';
  end if;
  select h.alias into old_alias from public.alias_holds h
   where h.owner = target and h.reason = 'closed' order by h.created_at desc limit 1;
  update public.profiles
     set status = 'active', closed_at = null, purge_after = null,
         alias = case when old_alias is not null
                       and not exists (select 1 from public.profiles q where q.alias = old_alias)
                      then old_alias end
   where id = target;
  delete from public.alias_holds h where h.owner = target and h.reason = 'closed';
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, target, 'staff.reopened', jsonb_build_object('note', btrim(note)));
  return 'reopened';
end;
$$;

-- ---------------------------------------------------------------------------
-- Delete my data: the daily job
-- ---------------------------------------------------------------------------

-- Deletes one closed account's personal data. Keeps what the law requires.
create function public.account_purge(owner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_phone text;
begin
  select '+' || u.phone into old_phone from auth.users u where u.id = owner;

  -- Sign-in and sign-up traces.
  delete from public.sessions where user_id = owner;
  delete from public.device_keys where device_id in (select d.id from public.devices d where d.user_id = owner);
  delete from public.passkeys where user_id = owner;
  delete from public.devices where user_id = owner;
  delete from public.signin_guards where user_id = owner;
  delete from public.signup_codes where signup_id in (select g.id from public.signups g where g.user_id = owner)
                                     or (old_phone is not null and signup_codes.phone = old_phone);
  delete from public.signups where user_id = owner;
  delete from public.notification_choices where user_id = owner;
  -- The website's sign-ins (W2): its sessions, codes and attempts.
  delete from web.sessions where user_id = owner;
  delete from web.codes_sent where user_id = owner;
  delete from web.signin_attempts where user_id = owner;

  -- Secrets and settings.
  delete from public.payment_pins where user_id = owner;
  delete from public.duress_pins where user_id = owner;
  delete from public.duress_alerts where user_id = owner;
  delete from public.trusted_countries where user_id = owner;
  delete from public.own_limits where user_id = owner;
  delete from public.alias_checks where user_id = owner;

  -- Requests and codes, which name numbers and addresses.
  delete from public.approval_codes where user_id = owner;
  delete from public.approvals where user_id = owner;
  delete from public.phone_changes where user_id = owner;
  delete from public.email_changes where user_id = owner;
  delete from public.data_exports where user_id = owner;
  delete from public.recovery_codes where user_id = owner;
  delete from public.recoveries where user_id = owner;
  delete from public.freeze_codes where old_phone is not null and freeze_codes.phone = old_phone;
  delete from public.freeze_requests where user_id = owner;
  delete from public.phone_moves where user_id = owner;

  -- Photos and the address (Tier 3), and selfie tries.
  delete from public.identity_documents where user_id = owner;
  delete from public.identity_rechecks where user_id = owner;
  delete from public.selfie_attempts where user_id = owner;
  update public.tier3_checks set street = null, city = null, region = null where user_id = owner;

  -- Kept: the ID checks (name, date of birth, hashes, last 4 digits), but
  -- not the phone number NIMC gave.
  update public.identity_checks set nin_phone = null where user_id = owner;

  -- The login: no number, no email, no password.
  update auth.users
     set phone = null, phone_confirmed_at = null, email = null, encrypted_password = null,
         raw_user_meta_data = '{}'::jsonb, updated_at = now()
   where id = owner;
  delete from auth.identities where user_id = owner;
  update public.profiles set display_name = null, purged_at = now() where id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (null, owner, 'account.purged', '{}'::jsonb);
end;
$$;

-- The daily job: personal data 30 days after closing; everything else
-- (except the audit log) five years after closing. Returns how many of each.
create function public.purge_closed_accounts()
returns table (purged integer, removed integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid;
  done integer := 0;
  gone integer := 0;
begin
  for owner in
    select p.id from public.profiles p
     where p.status = 'closed' and p.purged_at is null and p.purge_after <= now()
     order by p.purge_after limit 500
  loop
    perform public.account_purge(owner);
    done := done + 1;
  end loop;
  for owner in
    select p.id from public.profiles p
     where p.status = 'closed' and p.purged_at is not null
       and p.closed_at <= now() - interval '5 years'
     limit 500
  loop
    delete from auth.users where id = owner;
    gone := gone + 1;
  end loop;
  return query select done, gone;
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.privacy_state(bytea),
  public.privacy_set_choice(bytea, text, boolean),
  public.data_export_make(bytea),
  public.data_export_read(bytea, uuid),
  public.account_close_blockers(uuid),
  public.account_close_check(bytea),
  public.account_close(bytea),
  public.staff_reopen(bytea, uuid, text),
  public.account_purge(uuid),
  public.purge_closed_accounts()
  from public, anon, authenticated;

grant execute on function
  public.privacy_state(bytea),
  public.privacy_set_choice(bytea, text, boolean),
  public.data_export_make(bytea),
  public.data_export_read(bytea, uuid),
  public.account_close_check(bytea),
  public.account_close(bytea),
  public.staff_reopen(bytea, uuid, text),
  public.purge_closed_accounts()
  to service_role;
