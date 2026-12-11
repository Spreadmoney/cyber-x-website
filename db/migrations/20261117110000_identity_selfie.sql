-- M3 part 3: the selfie (IDN 1.05–1.05f, 1.07b).
--
-- The selfie is matched to NIMC's photo by the identity provider (simulated
-- for now; the photo is never stored). 3 tries in 24 hours. With none left,
-- the person can ask the team for a second look: a team member checks it's
-- them on a video call, then lets them on, or refuses (1.07b, no reason given).

alter table public.identity_checks drop constraint identity_checks_step_check;
alter table public.identity_checks add constraint identity_checks_step_check
  check (step in ('nin', 'approve', 'check', 'selfie', 'pin', 'done', 'refused'));

alter table public.identity_checks
  add column review_requested_at timestamptz,
  add column review_decided_at timestamptz,
  add column review_by uuid references public.profiles (id) on delete set null,
  add column review_note text check (review_note is null or char_length(btrim(review_note)) between 10 and 500);

create table public.selfie_attempts (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  matched boolean not null,
  at timestamptz not null default now()
);
create index selfie_attempts_user_at on public.selfie_attempts (user_id, at desc);
alter table public.selfie_attempts enable row level security;
revoke all on public.selfie_attempts from public, anon, authenticated;

create function public.selfie_rules()
returns table (tries integer, per interval)
language sql
immutable
set search_path = ''
as $$
  select 3, interval '24 hours'
$$;

-- Tries left now, and when the oldest counted try stops counting.
create function public.selfie_tries(owner uuid)
returns table (tries_left integer, retry_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select greatest((select r.tries from public.selfie_rules() r) - count(*)::int, 0),
         min(a.at) + (select r.per from public.selfie_rules() r)
    from public.selfie_attempts a
   where a.user_id = owner and not a.matched
     and a.at > now() - (select r.per from public.selfie_rules() r)
$$;

-- What the selfie screens show.
--   review: none | waiting (the team is taking a second look)
create function public.identity_selfie_state(session_token_hash bytea)
returns table (step text, tries_left integer, retry_at timestamptz, review text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
begin
  return query
    select c.step, t.tries_left, t.retry_at,
           case when c.review_requested_at is not null and c.review_decided_at is null
                then 'waiting' else 'none' end
      from public.identity_checks c, public.selfie_tries(owner) t
     where c.user_id = owner;
end;
$$;

-- The provider's answer for one selfie.
--   matched   on to the PIN
--   no_match  try again; tries_left says how many
--   no_tries  none left in 24 hours (1.05d)
create function public.identity_selfie_result(session_token_hash bytea, matched boolean)
returns table (outcome text, tries_left integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  c public.identity_checks%rowtype;
  left_before integer;
begin
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step <> 'selfie' or (c.review_requested_at is not null and c.review_decided_at is null) then
    raise exception 'No selfie is expected now.' using errcode = '42501';
  end if;
  select t.tries_left into left_before from public.selfie_tries(owner) t;
  if left_before = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  insert into public.selfie_attempts (user_id, matched) values (owner, matched is true);
  if matched is true then
    update public.identity_checks set step = 'pin', updated_at = now() where user_id = owner;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (owner, owner, 'identity.selfie_matched', '{}'::jsonb);
    return query select 'matched'::text, left_before;
    return;
  end if;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'identity.selfie_failed', jsonb_build_object('tries_left', left_before - 1));
  if left_before - 1 = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  return query select 'no_match'::text, left_before - 1;
end;
$$;

-- 1.05d "Ask our team to check": only once today's tries are used up.
create function public.identity_selfie_review(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  c public.identity_checks%rowtype;
begin
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step <> 'selfie' or (select t.tries_left from public.selfie_tries(owner) t) > 0 then
    raise exception 'A second look is for when the tries are used up.' using errcode = '42501';
  end if;
  if c.review_requested_at is not null and c.review_decided_at is null then
    return;
  end if;
  update public.identity_checks
     set review_requested_at = now(), review_decided_at = null, review_by = null, review_note = null,
         updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'identity.review_requested', '{}'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- The team (the team page, after a video call)
-- ---------------------------------------------------------------------------

-- When an account asked for a second look, if it is still waiting.
create function public.staff_review_waiting(session_token_hash bytea, owner uuid)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return (select c.review_requested_at from public.identity_checks c
           where c.user_id = owner and c.step = 'selfie'
             and c.review_requested_at is not null and c.review_decided_at is null);
end;
$$;

-- Let the person on to the PIN, or refuse to open the account (1.07b).
create function public.staff_decide_review(
  session_token_hash bytea, owner uuid, approve boolean, confirmed_on_video boolean, note text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  c public.identity_checks%rowtype;
begin
  if approve is true and confirmed_on_video is not true then
    raise exception 'Confirm it''s the person on a video call first.' using errcode = '22023';
  end if;
  if note is null or char_length(btrim(note)) not between 10 and 500 then
    raise exception 'Say what you checked, in 10 to 500 characters.' using errcode = '22023';
  end if;
  if owner = staff then
    raise exception 'Nobody can decide their own verification.' using errcode = '42501';
  end if;
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step is distinct from 'selfie' or c.review_requested_at is null or c.review_decided_at is not null then
    raise exception 'There is no second look waiting.' using errcode = '22023';
  end if;
  update public.identity_checks
     set step = case when approve then 'pin' else 'refused' end,
         review_decided_at = now(), review_by = staff, review_note = btrim(note), updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, owner, case when approve then 'identity.review_approved' else 'identity.review_refused' end,
          jsonb_build_object('confirmed_on_video', confirmed_on_video is true, 'note', btrim(note)));
end;
$$;

revoke all on function
  public.selfie_rules(),
  public.selfie_tries(uuid),
  public.identity_selfie_state(bytea),
  public.identity_selfie_result(bytea, boolean),
  public.identity_selfie_review(bytea),
  public.staff_review_waiting(bytea, uuid),
  public.staff_decide_review(bytea, uuid, boolean, boolean, text)
  from public, anon, authenticated;

grant execute on function
  public.identity_selfie_state(bytea),
  public.identity_selfie_result(bytea, boolean),
  public.identity_selfie_review(bytea),
  public.staff_review_waiting(bytea, uuid),
  public.staff_decide_review(bytea, uuid, boolean, boolean, text)
  to service_role;
