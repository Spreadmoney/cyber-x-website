-- M3 part 6: Tier 3 and the re-check (IDN 3.01–3.06, 4.01).
--
-- A Tier 2 account adds a government ID, its address and a recent bill; a
-- person on the team checks them (decided 17 Nov) and lets it on to Tier 3,
-- or says the address or the ID couldn't be confirmed, or asks for proof of
-- income (3.05). The photos and files are kept here, server only, for the
-- team to view; how long they're kept is an open question for Ayora.
--
-- The re-check (4.01): the team can ask a verified account for a fresh
-- selfie; the account keeps working while it does it.

create table public.tier3_checks (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  step text not null default 'id'
    check (step in ('id', 'id_photo', 'address', 'proof', 'review', 'income',
                    'address_refused', 'id_refused', 'done')),
  id_type text check (id_type in ('passport', 'drivers_licence', 'voters_card', 'national_id_card')),
  street text check (street is null or char_length(btrim(street)) between 3 and 120),
  area text check (area is null or char_length(btrim(area)) between 2 and 80),
  city text check (city is null or char_length(btrim(city)) between 2 and 80),
  region text check (region is null or char_length(btrim(region)) between 2 and 80),
  review_requested_at timestamptz,
  decided_at timestamptz,
  decided_by uuid references public.profiles (id) on delete set null,
  decision text check (decision in ('approve', 'address', 'id', 'income')),
  decision_note text check (decision_note is null or char_length(btrim(decision_note)) between 10 and 500),
  updated_at timestamptz not null default now()
);

-- Photos and files for the team to check: at most 3 MB each.
create table public.identity_documents (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  kind text not null check (kind in ('id_front', 'address_proof', 'income_proof')),
  content_type text not null check (content_type in ('image/jpeg', 'image/png', 'application/pdf')),
  body bytea not null check (octet_length(body) between 100 and 3145728),
  created_at timestamptz not null default now()
);
create index identity_documents_user on public.identity_documents (user_id, created_at desc);

create table public.identity_rechecks (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  reason text not null check (reason in ('selfie')),
  requested_by uuid references public.profiles (id) on delete set null,
  requested_at timestamptz not null default now(),
  done_at timestamptz
);

alter table public.tier3_checks enable row level security;
alter table public.identity_documents enable row level security;
alter table public.identity_rechecks enable row level security;
revoke all on public.tier3_checks, public.identity_documents, public.identity_rechecks
  from public, anon, authenticated;

comment on table public.identity_documents is
  'ID photos, bills and proof of income for the team to check (Tier 3). Server only.';

create function public.tier3_owner(session_token_hash bytea)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  level smallint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  select p.tier into level from public.profiles p where p.id = s.user_id;
  if level is distinct from 2 then
    raise exception 'Tier 3 follows Tier 2.' using errcode = '42501';
  end if;
  insert into public.tier3_checks (user_id) values (s.user_id) on conflict (user_id) do nothing;
  return s.user_id;
end;
$$;

create function public.tier3_state(session_token_hash bytea)
returns table (step text, id_type text, street text, area text, city text, region text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier3_owner(session_token_hash);
begin
  return query
    select t.step, t.id_type, t.street, t.area, t.city, t.region
      from public.tier3_checks t where t.user_id = owner;
end;
$$;

-- 3.01: the kind of ID.
create function public.tier3_choose_id(session_token_hash bytea, kind text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier3_owner(session_token_hash);
begin
  update public.tier3_checks set id_type = kind, step = 'id_photo', updated_at = now()
   where user_id = owner and step in ('id', 'id_photo');
  if not found then
    raise exception 'The ID comes first.' using errcode = '42501';
  end if;
end;
$$;

-- 3.02: the address.
create function public.tier3_set_address(
  session_token_hash bytea, new_street text, new_area text, new_city text, new_region text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier3_owner(session_token_hash);
begin
  update public.tier3_checks
     set street = btrim(new_street), area = btrim(new_area), city = btrim(new_city),
         region = btrim(new_region), step = 'proof', updated_at = now()
   where user_id = owner and step in ('address', 'proof');
  if not found then
    raise exception 'The address comes after the ID.' using errcode = '42501';
  end if;
end;
$$;

-- 3.01b, 3.03, 3.05: a photo or file. Each moves the account on.
create function public.tier3_add_document(
  session_token_hash bytea, kind text, new_content_type text, new_body bytea
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier3_owner(session_token_hash);
  t public.tier3_checks%rowtype;
  expected text;
  made uuid;
begin
  select * into t from public.tier3_checks x where x.user_id = owner for update;
  expected := case t.step when 'id_photo' then 'id_front' when 'proof' then 'address_proof'
                          when 'income' then 'income_proof' end;
  if expected is null or kind is distinct from expected then
    raise exception 'That document isn''t asked for now.' using errcode = '42501';
  end if;
  insert into public.identity_documents (user_id, kind, content_type, body)
  values (owner, kind, new_content_type, new_body)
  returning id into made;
  update public.tier3_checks
     set step = case t.step when 'id_photo' then 'address' else 'review' end,
         review_requested_at = case when t.step = 'id_photo' then review_requested_at else now() end,
         updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'tier_three.document_added', jsonb_build_object('kind', kind));
  return made;
end;
$$;

-- 3.04b "Add another bill" / 3.04c "Try another ID".
create function public.tier3_retry(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.tier3_owner(session_token_hash);
begin
  update public.tier3_checks
     set step = case step when 'address_refused' then 'proof' else 'id' end, updated_at = now()
   where user_id = owner and step in ('address_refused', 'id_refused');
  if not found then
    raise exception 'There is nothing to try again.' using errcode = '42501';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- The team
-- ---------------------------------------------------------------------------

-- A Tier 3 waiting for the team: the ID type, the address, and the documents.
create function public.staff_tier3_waiting(session_token_hash bytea, owner uuid)
returns table (id_type text, address text, document_id uuid, kind text, content_type text, added_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select t.id_type, concat_ws(', ', t.street, t.area, t.city, t.region), d.id, d.kind, d.content_type, d.created_at
      from public.tier3_checks t
      join public.identity_documents d on d.user_id = t.user_id
     where t.user_id = owner and t.step = 'review'
     order by d.created_at desc;
end;
$$;

-- One document, for a team member to look at. Every look is logged.
create function public.staff_document(session_token_hash bytea, document uuid)
returns table (content_type text, body bytea)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  d public.identity_documents%rowtype;
begin
  select * into d from public.identity_documents x where x.id = document;
  if d.id is null then
    return;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, d.user_id, 'staff.document_viewed', jsonb_build_object('kind', d.kind));
  return query select d.content_type, d.body;
end;
$$;

--   approve  Tier 3
--   address  the bill didn't confirm the address (3.04b)
--   id       the ID didn't confirm who it is (3.04c)
--   income   ask for proof of income (3.05)
create function public.staff_decide_tier3(session_token_hash bytea, owner uuid, outcome text, note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  t public.tier3_checks%rowtype;
begin
  if outcome not in ('approve', 'address', 'id', 'income') then
    raise exception 'That isn''t a decision.' using errcode = '22023';
  end if;
  if note is null or char_length(btrim(note)) not between 10 and 500 then
    raise exception 'Say what you checked, in 10 to 500 characters.' using errcode = '22023';
  end if;
  if owner = staff then
    raise exception 'Nobody can decide their own checks.' using errcode = '42501';
  end if;
  select * into t from public.tier3_checks x where x.user_id = owner for update;
  if t.step is distinct from 'review' then
    raise exception 'There is nothing waiting for the team.' using errcode = '22023';
  end if;
  update public.tier3_checks
     set step = case outcome when 'approve' then 'done' when 'address' then 'address_refused'
                             when 'id' then 'id_refused' else 'income' end,
         decided_at = now(), decided_by = staff, decision = outcome, decision_note = btrim(note),
         updated_at = now()
   where user_id = owner;
  if outcome = 'approve' then
    perform public.profile_raise_tier(owner, 3::smallint);
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, owner, 'tier_three.decided', jsonb_build_object('outcome', outcome, 'note', btrim(note)));
end;
$$;

-- ---------------------------------------------------------------------------
-- The re-check (IDN 4.01)
-- ---------------------------------------------------------------------------

create function public.staff_request_recheck(session_token_hash bytea, owner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  if owner = staff then
    raise exception 'Nobody can ask themselves for a re-check.' using errcode = '42501';
  end if;
  if coalesce((select p.tier from public.profiles p where p.id = owner), 0) < 1 then
    raise exception 'Only a verified account can be re-checked.' using errcode = '22023';
  end if;
  insert into public.identity_rechecks (user_id, reason, requested_by) values (owner, 'selfie', staff)
  on conflict (user_id) do update
    set reason = 'selfie', requested_by = staff, requested_at = now(), done_at = null;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, owner, 'identity.recheck_requested', jsonb_build_object('reason', 'selfie'));
end;
$$;

-- What a signed-in account is asked to re-check, if anything.
create function public.recheck_waiting(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select r.reason from public.identity_rechecks r where r.user_id = s.user_id and r.done_at is null);
end;
$$;

-- The new selfie's answer: 3 tries a day, as at Tier 1.
--   matched | no_match | no_tries
create function public.recheck_selfie_result(session_token_hash bytea, matched boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  left_before integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  if not exists (select 1 from public.identity_rechecks r where r.user_id = s.user_id and r.done_at is null) then
    raise exception 'No re-check is waiting.' using errcode = '42501';
  end if;
  select t.tries_left into left_before from public.selfie_tries(s.user_id) t;
  if left_before = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  insert into public.selfie_attempts (user_id, matched) values (s.user_id, matched is true);
  if matched is true then
    update public.identity_rechecks set done_at = now() where user_id = s.user_id;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (s.user_id, s.user_id, 'identity.recheck_done', '{}'::jsonb);
    return query select 'matched'::text, left_before;
    return;
  end if;
  if left_before - 1 = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  return query select 'no_match'::text, left_before - 1;
end;
$$;

-- The NIN's last four digits, for the provider to find its photo (simulated).
create function public.identity_nin_last4(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return (select c.nin_last4 from public.identity_checks c where c.user_id = s.user_id);
end;
$$;

revoke all on function
  public.identity_nin_last4(bytea),
  public.tier3_owner(bytea),
  public.tier3_state(bytea),
  public.tier3_choose_id(bytea, text),
  public.tier3_set_address(bytea, text, text, text, text),
  public.tier3_add_document(bytea, text, text, bytea),
  public.tier3_retry(bytea),
  public.staff_tier3_waiting(bytea, uuid),
  public.staff_document(bytea, uuid),
  public.staff_decide_tier3(bytea, uuid, text, text),
  public.staff_request_recheck(bytea, uuid),
  public.recheck_waiting(bytea),
  public.recheck_selfie_result(bytea, boolean)
  from public, anon, authenticated;

grant execute on function
  public.identity_nin_last4(bytea),
  public.tier3_state(bytea),
  public.tier3_choose_id(bytea, text),
  public.tier3_set_address(bytea, text, text, text, text),
  public.tier3_add_document(bytea, text, text, bytea),
  public.tier3_retry(bytea),
  public.staff_tier3_waiting(bytea, uuid),
  public.staff_document(bytea, uuid),
  public.staff_decide_tier3(bytea, uuid, text, text),
  public.staff_request_recheck(bytea, uuid),
  public.recheck_waiting(bytea),
  public.recheck_selfie_result(bytea, boolean)
  to service_role;
