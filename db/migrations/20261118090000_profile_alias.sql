-- M15 part 1: Profile, your ID and changing your alias (PRF 1.01–1.03, 1.02b).
--
-- Rules:
-- - An alias can be changed once every 30 days. The first alias (chosen at
--   sign-up) doesn't count as a change.
-- - The new alias works for payers the moment it is saved. The old one stops
--   at once and is held for its owner for 90 days: nobody else can take it,
--   and the owner can take it back at any time (that undoes a mistake, so it
--   isn't held to the 30 days).
-- - A closed account's alias is held for five years (part 6 uses the same
--   table), so nobody can take it to catch payments meant for the old owner.
-- - Only an active account can change its alias.
-- - "Is this alias free?" as the person types: 300 questions a day.
-- - Every change is in the audit log, with the person as the actor.

-- ---------------------------------------------------------------------------
-- Rules
-- ---------------------------------------------------------------------------

create function public.alias_rules()
returns table (change_every interval, held_after_change interval, held_after_close interval, checks_per_day integer)
language sql
immutable
set search_path = ''
as $$
  select interval '30 days', interval '90 days', interval '5 years', 300
$$;

-- ---------------------------------------------------------------------------
-- Held aliases
-- ---------------------------------------------------------------------------

create table public.alias_holds (
  alias text primary key check (public.is_valid_alias(alias)),
  owner uuid not null references public.profiles (id) on delete cascade,
  reason text not null check (reason in ('changed', 'closed')),
  held_until timestamptz not null,
  created_at timestamptz not null default now()
);
create index alias_holds_owner on public.alias_holds (owner);

comment on table public.alias_holds is
  'Aliases given up by a change (90 days) or a closed account (5 years): only their owner may take them. Server only.';

alter table public.alias_holds enable row level security;
revoke all on public.alias_holds from public, anon, authenticated;

alter table public.profiles add column alias_changed_at timestamptz;

-- Counted per person per day, like sign-up's 300.
create table public.alias_checks (
  user_id uuid not null references public.profiles (id) on delete cascade,
  day date not null,
  asked integer not null default 0 check (asked >= 0),
  primary key (user_id, day)
);
alter table public.alias_checks enable row level security;
revoke all on public.alias_checks from public, anon, authenticated;

-- Held for someone else right now?
create function public.alias_held_for_other(candidate text, asker uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.alias_holds h
     where h.alias = candidate and h.held_until > now()
       and h.owner is distinct from asker
  )
$$;

-- Nobody may take an alias held for someone else, whichever way they try:
-- sign-up, Profile, or anything added later. Refused as "taken", the same
-- error as two people choosing the same alias.
create function public.profiles_respect_alias_holds()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.alias is not null
     and (tg_op = 'INSERT' or new.alias is distinct from old.alias)
     and public.alias_held_for_other(new.alias, new.id) then
    raise exception 'That alias is taken.' using errcode = '23505';
  end if;
  return new;
end;
$$;

create trigger profiles_alias_holds
  before insert or update of alias on public.profiles
  for each row execute function public.profiles_respect_alias_holds();

-- The audit entry for an alias change names the person when the server
-- makes the change on their behalf (cx.actor, set for this transaction only).
create or replace function public.audit_profile_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor uuid := coalesce(auth.uid(), nullif(current_setting('cx.actor', true), '')::uuid);
begin
  if tg_op = 'INSERT' then
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (actor, new.id, 'account.created', jsonb_build_object('cyberx_id', new.cyberx_id));
    return new;
  end if;

  if new.alias is distinct from old.alias then
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (actor, new.id, 'alias.changed', jsonb_build_object('from', old.alias, 'to', new.alias));
  end if;
  if new.tier is distinct from old.tier then
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (actor, new.id, 'tier.changed', jsonb_build_object('from', old.tier, 'to', new.tier));
  end if;
  if new.status is distinct from old.status then
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (actor, new.id, 'status.changed', jsonb_build_object('from', old.status, 'to', new.status));
  end if;
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- Sign-up sees held aliases as taken too
-- ---------------------------------------------------------------------------

create or replace function public.signup_alias_check(hash bytea, candidate text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.signup_owner(hash);
  clean text := lower(btrim(candidate));
  asked integer;
begin
  update public.signups
     set alias_checks = alias_checks + 1
   where token_hash = hash
  returning alias_checks into asked;
  if asked > 300 then
    return 'busy';
  end if;
  if not public.is_valid_alias(clean) then
    return 'invalid';
  end if;
  if exists (select 1 from public.profiles p where p.alias = clean and p.id <> owner)
     or public.alias_held_for_other(clean, owner) then
    return 'taken';
  end if;
  return 'available';
end;
$$;

create or replace function public.signup_alias_free(hash bytea, candidates text[])
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.signup_owner(hash);
  asked integer;
  free text[];
begin
  update public.signups
     set alias_checks = alias_checks + 1
   where token_hash = hash
  returning alias_checks into asked;
  if asked > 300 or candidates is null or cardinality(candidates) > 24 then
    return '{}';
  end if;

  select coalesce(array_agg(c.alias order by c.position), '{}')
    into free
    from (
      select c.alias, min(c.position) as position
        from unnest(candidates) with ordinality as c (alias, position)
       where public.is_valid_alias(c.alias)
         and not exists (select 1 from public.profiles p where p.alias = c.alias)
         and not public.alias_held_for_other(c.alias, owner)
       group by c.alias
       order by min(c.position)
       limit 3
    ) c;
  return free;
end;
$$;

-- ---------------------------------------------------------------------------
-- Changing an alias: one set of rules for every way in
-- ---------------------------------------------------------------------------

-- ok | same | invalid | taken | too_soon | unavailable
create function public.alias_change(person uuid, new_alias text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  rules record;
  p public.profiles%rowtype;
  clean text := lower(btrim(new_alias));
  taking_back boolean;
begin
  select * into rules from public.alias_rules();
  if not public.is_valid_alias(clean) then
    return 'invalid';
  end if;
  select * into p from public.profiles x where x.id = person for update;
  if p.id is null or p.status <> 'active' then
    return 'unavailable';
  end if;
  if p.alias = clean then
    return 'same';
  end if;
  taking_back := exists (
    select 1 from public.alias_holds h
     where h.alias = clean and h.owner = person and h.held_until > now()
  );
  if p.alias is not null and not taking_back
     and p.alias_changed_at > now() - rules.change_every then
    return 'too_soon';
  end if;

  perform set_config('cx.actor', person::text, true);
  begin
    update public.profiles
       set alias = clean,
           -- The first alias isn't a change; taking one back doesn't restart the 30 days.
           alias_changed_at = case
             when p.alias is null or taking_back then p.alias_changed_at
             else now() end
     where id = person;
  exception
    when unique_violation then
      perform set_config('cx.actor', '', true);
      return 'taken';
  end;
  perform set_config('cx.actor', '', true);

  delete from public.alias_holds where alias = clean and owner = person;
  if p.alias is not null then
    insert into public.alias_holds (alias, owner, reason, held_until)
    values (p.alias, person, 'changed', now() + rules.held_after_change)
    on conflict (alias) do update
      set owner = excluded.owner, reason = excluded.reason,
          held_until = excluded.held_until, created_at = now();
  end if;
  return 'ok';
end;
$$;

-- Phase 1's set_alias (a signed-in person through Supabase's API) now keeps
-- the same rules. It still raises, as before, so callers see a clear error.
create or replace function public.set_alias(new_alias text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  answer text;
begin
  if me is null then
    raise exception 'You need to be signed in.' using errcode = '42501';
  end if;
  answer := public.alias_change(me, new_alias);
  case answer
    when 'ok', 'same' then
      return lower(btrim(new_alias));
    when 'invalid' then
      raise exception 'That alias isn''t allowed.' using errcode = '22023';
    when 'taken' then
      raise exception 'That alias is taken.' using errcode = '23505';
    when 'too_soon' then
      raise exception 'You can change your alias once every 30 days.' using errcode = '42501';
    else
      raise exception 'Your account can''t change its alias right now.' using errcode = '42501';
  end case;
end;
$$;

-- ---------------------------------------------------------------------------
-- Payers: who does this alias or Cyber X ID belong to?
-- ---------------------------------------------------------------------------

-- The account that receives payments sent to this alias or Cyber X ID right
-- now, or nothing. A held alias, a closed account and a mistyped one all
-- find nobody. M6 (Send) builds on this.
create function public.alias_resolve(candidate text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id from public.profiles p
   where p.status <> 'closed'
     and (p.alias = lower(btrim(regexp_replace(candidate, '^\s*@', '')))
          or p.cyberx_id = upper(btrim(candidate)))
   limit 1
$$;

-- ---------------------------------------------------------------------------
-- The Profile screens
-- ---------------------------------------------------------------------------

-- PRF 1.01–1.03: who's signed in, as Profile shows them.
create function public.profile_summary(session_token_hash bytea)
returns table (
  display_name text, legal_name text, alias text, cyberx_id text, tier smallint,
  daily_limit bigint, alias_changed_at timestamptz, next_alias_change timestamptz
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
    select p.display_name,
           (select c.legal_name from public.identity_checks c
             where c.user_id = p.id and c.step = 'done'),
           p.alias, p.cyberx_id, p.tier,
           (select l.daily_limit from public.limits_for(p.id) l),
           p.alias_changed_at,
           case when p.alias_changed_at > now() - (select change_every from public.alias_rules())
                then p.alias_changed_at + (select change_every from public.alias_rules()) end
      from public.profiles p where p.id = s.user_id;
end;
$$;

-- PRF 1.02b, as the person types: available | taken | invalid | same | busy.
-- An alias held for this person is available to them.
create function public.profile_alias_check(session_token_hash bytea, candidate text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  clean text := lower(btrim(candidate));
  n integer;
begin
  select * into s from public.session_unlocked(session_token_hash);
  insert into public.alias_checks as c (user_id, day, asked)
  values (s.user_id, current_date, 1)
  on conflict (user_id, day) do update set asked = c.asked + 1
  returning asked into n;
  if n > (select checks_per_day from public.alias_rules()) then
    return 'busy';
  end if;
  if not public.is_valid_alias(clean) then
    return 'invalid';
  end if;
  if exists (select 1 from public.profiles p where p.id = s.user_id and p.alias = clean) then
    return 'same';
  end if;
  if exists (select 1 from public.profiles p where p.alias = clean)
     or public.alias_held_for_other(clean, s.user_id) then
    return 'taken';
  end if;
  return 'available';
end;
$$;

-- PRF 1.02b "Continue".
create function public.profile_alias_change(session_token_hash bytea, new_alias text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return public.alias_change(s.user_id, new_alias);
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------

revoke all on function
  public.alias_rules(),
  public.alias_held_for_other(text, uuid),
  public.profiles_respect_alias_holds(),
  public.alias_change(uuid, text),
  public.alias_resolve(text),
  public.profile_summary(bytea),
  public.profile_alias_check(bytea, text),
  public.profile_alias_change(bytea, text)
  from public, anon, authenticated;

grant execute on function
  public.alias_rules(),
  public.alias_resolve(text),
  public.profile_summary(bytea),
  public.profile_alias_check(bytea, text),
  public.profile_alias_change(bytea, text)
  to service_role;
