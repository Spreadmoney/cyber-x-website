-- M3 part 2: the NIN (IDN 1.02–1.04b).
--
-- A signed-in account on tier 0 gives its NIN. The identity provider (simulated
-- for now, decided 17 Nov) looks it up and asks NIMC to send a code to the
-- phone linked to the NIN. Entering the code releases NIMC's record: name,
-- date of birth, phone (and photo, never stored). The person confirms it's
-- them, and the record's phone must be the account's number.
--
-- Privacy: the NIN itself is never stored, only its SHA-256 hash (to keep one
-- NIN to one account) and its last four digits. NOTE for the real provider:
-- an 11-digit number's hash can be reversed by trying them all; a keyed hash
-- (with a secret held outside the database) replaces it then.

create table public.identity_checks (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  -- Where the Tier 1 flow is: nin → approve → check → selfie → pin → done.
  step text not null default 'nin' check (step in ('nin', 'approve', 'check', 'selfie', 'pin', 'done')),
  nin_hash bytea check (nin_hash is null or octet_length(nin_hash) = 32),
  nin_last4 text check (nin_last4 is null or nin_last4 ~ '^[0-9]{4}$'),
  -- NIMC's code (its hash), while the request waits for approval.
  code_hash bytea check (code_hash is null or octet_length(code_hash) = 32),
  code_sent_at timestamptz,
  code_expires_at timestamptz,
  code_attempts integer not null default 0 check (code_attempts >= 0),
  -- NIMC's record. Kept from the lookup; shown only once the code is right.
  legal_name text check (legal_name is null or char_length(btrim(legal_name)) between 1 and 200),
  birth_date date,
  nin_phone text check (nin_phone is null or nin_phone ~ '^\+[1-9][0-9]{7,14}$'),
  confirmed_at timestamptz,
  updated_at timestamptz not null default now()
);

-- One NIN, one account: taken when the person confirms it's them.
create table public.nin_owners (
  nin_hash bytea primary key check (octet_length(nin_hash) = 32),
  user_id uuid not null unique references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now()
);

-- Every lookup, for the daily limit (each one costs, and NINs mustn't be guessed).
create table public.nin_lookups (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  found boolean not null,
  at timestamptz not null default now()
);
create index nin_lookups_user_at on public.nin_lookups (user_id, at desc);

alter table public.identity_checks enable row level security;
alter table public.nin_owners enable row level security;
alter table public.nin_lookups enable row level security;
revoke all on public.identity_checks, public.nin_owners, public.nin_lookups from public, anon, authenticated;

comment on table public.identity_checks is 'Each account''s Tier 1 verification: where it is, and NIMC''s record. Server only.';
comment on table public.nin_owners is 'Which account each NIN (hashed) belongs to: one NIN, one account. Server only.';

create function public.identity_rules()
returns table (code_life interval, resend_after interval, code_tries integer, lookups_per_day integer)
language sql
immutable
set search_path = ''
as $$
  -- NIMC's code lasts 10 minutes, a new one after 60 seconds, 5 tries.
  -- At most 5 NIN lookups a day per account.
  select interval '10 minutes', interval '60 seconds', 5, 5
$$;

-- The session's account, if it is on tier 0 (Tier 1 not yet passed).
create function public.identity_owner(session_token_hash bytea)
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
  if level is distinct from 0 then
    raise exception 'This account is already verified.' using errcode = '42501';
  end if;
  insert into public.identity_checks (user_id) values (s.user_id) on conflict (user_id) do nothing;
  return s.user_id;
end;
$$;

-- What the screens show.
create function public.identity_state(session_token_hash bytea)
returns table (
  step text, nin_last4 text, code_expires_at timestamptz, code_resend_at timestamptz,
  code_tries_left integer, legal_name text, birth_date date, nin_phone text, account_phone text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  rules record;
begin
  select * into rules from public.identity_rules();
  return query
    select c.step, c.nin_last4, c.code_expires_at, c.code_sent_at + rules.resend_after,
           greatest(rules.code_tries - c.code_attempts, 0),
           -- NIMC's record only once the code was right.
           case when c.step in ('check', 'selfie', 'pin', 'done') then c.legal_name end,
           case when c.step in ('check', 'selfie', 'pin', 'done') then c.birth_date end,
           case when c.step in ('check', 'selfie', 'pin', 'done') then c.nin_phone end,
           '+' || u.phone
      from public.identity_checks c join auth.users u on u.id = c.user_id
     where c.user_id = owner;
end;
$$;

-- IDN 1.02 Continue. The server has asked the provider: found or not, and
-- NIMC's record when found. A found NIN gets a code (sent by NIMC; in test
-- mode, shown on the screen).
--   sent       on to 1.03
--   not_found  1.02b
--   limit      too many lookups today; retry_at says when
create function public.identity_nin_begin(
  session_token_hash bytea, new_nin_hash bytea, new_last4 text,
  found_name text, found_birth date, found_phone text, new_code_hash bytea
)
returns table (status text, expires_at timestamptz, resend_at timestamptz, retry_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  rules record;
  recent integer;
  oldest timestamptz;
  found boolean := found_name is not null;
begin
  select * into rules from public.identity_rules();
  if new_nin_hash is null or octet_length(new_nin_hash) <> 32 or new_last4 !~ '^[0-9]{4}$' then
    raise exception 'A NIN must arrive as a 32-byte hash and its last four digits.' using errcode = '22023';
  end if;
  if found and (new_code_hash is null or octet_length(new_code_hash) <> 32) then
    raise exception 'A code must arrive as a 32-byte hash.' using errcode = '22023';
  end if;
  select count(*), min(l.at) into recent, oldest from public.nin_lookups l
   where l.user_id = owner and l.at > now() - interval '24 hours';
  if recent >= rules.lookups_per_day then
    return query select 'limit'::text, null::timestamptz, null::timestamptz, oldest + interval '24 hours';
    return;
  end if;
  insert into public.nin_lookups (user_id, found) values (owner, found);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'identity.nin_lookup', jsonb_build_object('found', found, 'last4', new_last4));
  if not found then
    return query select 'not_found'::text, null::timestamptz, null::timestamptz, null::timestamptz;
    return;
  end if;
  update public.identity_checks
     set step = 'approve', nin_hash = new_nin_hash, nin_last4 = new_last4,
         code_hash = new_code_hash, code_sent_at = now(), code_expires_at = now() + rules.code_life,
         code_attempts = 0, legal_name = found_name, birth_date = found_birth, nin_phone = found_phone,
         confirmed_at = null, updated_at = now()
   where user_id = owner;
  return query select 'sent'::text, now() + rules.code_life, now() + rules.resend_after, null::timestamptz;
end;
$$;

-- 1.03 "Resend". A new code; the wrong tries so far still count.
create function public.identity_nin_resend(session_token_hash bytea, new_code_hash bytea)
returns table (status text, expires_at timestamptz, resend_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  c public.identity_checks%rowtype;
  rules record;
begin
  select * into rules from public.identity_rules();
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step <> 'approve' then
    raise exception 'There is no NIMC request waiting.' using errcode = '42501';
  end if;
  if new_code_hash is null or octet_length(new_code_hash) <> 32 then
    raise exception 'A code must arrive as a 32-byte hash.' using errcode = '22023';
  end if;
  if c.code_sent_at > now() - rules.resend_after then
    return query select 'too_soon'::text, c.code_expires_at, c.code_sent_at + rules.resend_after;
    return;
  end if;
  update public.identity_checks
     set code_hash = new_code_hash, code_sent_at = now(), code_expires_at = now() + rules.code_life,
         updated_at = now()
   where user_id = owner;
  return query select 'sent'::text, now() + rules.code_life, now() + rules.resend_after;
end;
$$;

-- 1.03 the code.
--   ok       NIMC's record is released: on to 1.04
--   taken    the NIN already belongs to another Cyber X account
--   wrong    try again
--   burned   5 wrong tries: start again with the NIN
--   expired  ask for a new code
create function public.identity_nin_verify(session_token_hash bytea, try_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  c public.identity_checks%rowtype;
  tries integer := (select r.code_tries from public.identity_rules() r);
begin
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step <> 'approve' then
    raise exception 'There is no NIMC request waiting.' using errcode = '42501';
  end if;
  if c.code_attempts >= tries then
    return 'burned';
  end if;
  if c.code_hash is null or c.code_expires_at <= now() then
    return 'expired';
  end if;
  if try_hash is distinct from c.code_hash then
    update public.identity_checks set code_attempts = code_attempts + 1, updated_at = now()
     where user_id = owner;
    if c.code_attempts + 1 >= tries then
      update public.identity_checks
         set step = 'nin', code_hash = null, legal_name = null, birth_date = null, nin_phone = null
       where user_id = owner;
      return 'burned';
    end if;
    return 'wrong';
  end if;
  if exists (select 1 from public.nin_owners o where o.nin_hash = c.nin_hash and o.user_id <> owner) then
    update public.identity_checks
       set step = 'nin', code_hash = null, nin_hash = null, nin_last4 = null,
           legal_name = null, birth_date = null, nin_phone = null, updated_at = now()
     where user_id = owner;
    insert into public.audit_log (actor_id, subject_id, action, details)
    values (owner, owner, 'identity.nin_taken', jsonb_build_object('last4', c.nin_last4));
    return 'taken';
  end if;
  update public.identity_checks
     set step = 'check', code_hash = null, updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'identity.nimc_approved', jsonb_build_object('last4', c.nin_last4));
  return 'ok';
end;
$$;

-- 1.04 "Yes, this is me". The record's phone must be this account's number.
--   ok              on to the selfie
--   phone_mismatch  the NIN is linked to another number
create function public.identity_confirm(session_token_hash bytea)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := public.identity_owner(session_token_hash);
  c public.identity_checks%rowtype;
  phone text;
begin
  select * into c from public.identity_checks x where x.user_id = owner for update;
  if c.step <> 'check' then
    raise exception 'There is nothing to confirm.' using errcode = '42501';
  end if;
  select '+' || u.phone into phone from auth.users u where u.id = owner;
  if c.nin_phone is distinct from phone then
    return 'phone_mismatch';
  end if;
  insert into public.nin_owners (nin_hash, user_id) values (c.nin_hash, owner)
  on conflict (user_id) do update set nin_hash = excluded.nin_hash, created_at = now();
  update public.identity_checks
     set step = 'selfie', confirmed_at = now(), updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'identity.nin_confirmed', jsonb_build_object('last4', c.nin_last4));
  return 'ok';
end;
$$;

-- 1.04 "This isn't me": NIMC's record is forgotten; back to the NIN.
create function public.identity_not_me(session_token_hash bytea)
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
  if c.step not in ('approve', 'check') then
    raise exception 'There is nothing to undo.' using errcode = '42501';
  end if;
  update public.identity_checks
     set step = 'nin', nin_hash = null, nin_last4 = null, code_hash = null,
         legal_name = null, birth_date = null, nin_phone = null, updated_at = now()
   where user_id = owner;
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (owner, owner, 'identity.not_me', jsonb_build_object('last4', c.nin_last4));
end;
$$;

revoke all on function
  public.identity_rules(),
  public.identity_owner(bytea),
  public.identity_state(bytea),
  public.identity_nin_begin(bytea, bytea, text, text, date, text, bytea),
  public.identity_nin_resend(bytea, bytea),
  public.identity_nin_verify(bytea, bytea),
  public.identity_confirm(bytea),
  public.identity_not_me(bytea)
  from public, anon, authenticated;

grant execute on function
  public.identity_state(bytea),
  public.identity_nin_begin(bytea, bytea, text, text, date, text, bytea),
  public.identity_nin_resend(bytea, bytea),
  public.identity_nin_verify(bytea, bytea),
  public.identity_confirm(bytea),
  public.identity_not_me(bytea)
  to service_role;
