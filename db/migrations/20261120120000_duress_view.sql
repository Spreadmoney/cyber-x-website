-- ===========================================================================
-- M4 part 4: the duress view (HOM 1.03, 1.03b; Ayora's decision 2)
--
-- Unlocking with the duress PIN (PRF 2.08) puts the account in duress mode.
-- While it's on, Home and Wallet show the smaller of the real balance and
-- the country's duress amount (₦10,000 in Nigeria), and only past payments
-- up to that amount. Nothing on screen says so. The next time the owner is
-- in with their real PIN or a fresh sign-in, they're asked if they're safe
-- (1.03b); "I'm safe now" needs a selfie, then everything shows again.
-- M6 holds back larger payments with duress_spendable.
-- ===========================================================================

-- The amount a duress view shows at most, per country (rule 7).
alter table public.app_state_rules
  add column duress_balance bigint not null default 1000000 check (duress_balance >= 0);
comment on column public.app_state_rules.duress_balance is
  'Under a duress PIN, Home shows at most this balance (minor units); payments above it are held back.';

create table public.duress_modes (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  since timestamptz not null default now(),
  -- The phone the duress PIN was typed on.
  device_id uuid
);

-- Sessions opened with the duress PIN: they never see 1.03b.
create table public.duress_sessions (
  session_id uuid primary key references public.sessions (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade
);

alter table public.duress_modes enable row level security;
alter table public.duress_sessions enable row level security;
revoke all on public.duress_modes, public.duress_sessions from public, anon, authenticated;
comment on table public.duress_modes is 'Accounts in duress mode (HOM 1.03). Never shown to the person as such. Server only.';
comment on table public.duress_sessions is 'Sessions unlocked with a duress PIN. Server only.';

-- The duress PIN was typed: unlock exactly as the Payment PIN does, alert
-- the team, and put the account (and this session) in duress mode.
create or replace function public.unlock_duress(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_get(session_token_hash);
  if s.user_id is null or not s.locked
     or not exists (select 1 from public.duress_pins d where d.user_id = s.user_id) then
    raise exception 'There is nothing to unlock here.' using errcode = '42501';
  end if;
  update public.payment_pins set failures = 0 where user_id = s.user_id;
  update public.sessions set last_seen_at = now() where token_hash = session_token_hash;
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'unlock.succeeded', jsonb_build_object('method', 'pin'), s.device_id);
  insert into public.duress_alerts (user_id, device_id) values (s.user_id, s.device_id);
  insert into public.duress_modes (user_id, device_id) values (s.user_id, s.device_id)
  on conflict (user_id) do nothing;
  insert into public.duress_sessions (session_id, user_id)
  select x.id, s.user_id from public.sessions x where x.token_hash = session_token_hash
  on conflict (session_id) do nothing;
end;
$$;

-- Unlocked with the real Payment PIN: this session is the owner's again.
create function public.duress_session_real(session_token_hash bytea)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  delete from public.duress_sessions d
   using public.sessions x
   where x.token_hash = session_token_hash and d.session_id = x.id;
end;
$$;

-- For Home: is the account in duress mode, since when, from this phone, and
-- is this session the one the duress PIN opened?
create function public.duress_state(session_token_hash bytea)
returns table (since timestamptz, this_phone boolean, duress_session boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
begin
  select * into s from public.session_unlocked(session_token_hash);
  return query
    select m.since, m.device_id is not distinct from s.device_id,
           exists (select 1 from public.duress_sessions d
                     join public.sessions x on x.id = d.session_id
                    where x.token_hash = session_token_hash)
      from public.duress_modes m where m.user_id = s.user_id;
end;
$$;

-- What a person in duress mode can spend (M6), or null when it isn't on.
create function public.duress_spendable(owner uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select least(a.balance, (public.app_state_rules_for(duress_spendable.owner)).duress_balance)
    from public.duress_modes m
    join public.ledger_accounts a on a.owner = m.user_id and a.kind = 'wallet'
   where m.user_id = duress_spendable.owner
   order by a.opened_at
   limit 1
$$;

-- 1.03b "I'm safe now": a selfie, with the same 3 tries a day as every
-- other selfie, and never from a session the duress PIN opened.
-- matched | no_match | no_tries | not_on
create function public.duress_safe_selfie_result(session_token_hash bytea, matched boolean)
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
  if exists (select 1 from public.duress_sessions d join public.sessions x on x.id = d.session_id
              where x.token_hash = session_token_hash) then
    raise exception 'Not from here.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.duress_modes m where m.user_id = s.user_id) then
    return query select 'not_on'::text, 0;
    return;
  end if;
  select t.tries_left into left_before from public.selfie_tries(s.user_id) t;
  if left_before = 0 then
    return query select 'no_tries'::text, 0;
    return;
  end if;
  insert into public.selfie_attempts (user_id, matched) values (s.user_id, matched is true);
  insert into public.audit_log (actor_id, subject_id, action, details, device_id)
  values (s.user_id, s.user_id, 'duress.selfie',
          jsonb_build_object('match', case when matched then 'matched' else 'no_match' end), s.device_id);
  if matched is true then
    delete from public.duress_modes where user_id = s.user_id;
    delete from public.duress_sessions where user_id = s.user_id;
    insert into public.audit_log (actor_id, subject_id, action, details, device_id)
    values (s.user_id, s.user_id, 'duress.ended', '{}'::jsonb, s.device_id);
    return query select 'matched'::text, left_before;
    return;
  end if;
  return query select case when left_before - 1 = 0 then 'no_tries' else 'no_match' end, left_before - 1;
end;
$$;

-- ---------------------------------------------------------------------------
-- Home and Wallet under duress: the small balance, and only small payments
-- ---------------------------------------------------------------------------

create or replace function public.wallet_home(session_token_hash bytea)
returns table (currency text, balance bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wallet uuid;
  shown bigint;
begin
  select * into s from public.session_unlocked(session_token_hash);
  wallet := public.wallet_of(s.user_id);
  shown := public.duress_spendable(s.user_id);
  return query
    select a.currency, coalesce(shown, a.balance) from public.ledger_accounts a where a.id = wallet;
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
    select e.id, e.kind, mine.amount,
           case when e.kind = 'transfer' then p.display_name end,
           case when e.kind = 'transfer' then p.alias end,
           case when e.kind = 'transfer' then e.memo end,
           e.created_at
      from public.ledger_lines mine
      join public.ledger_entries e on e.id = mine.entry_id
      left join public.ledger_lines other
        on other.entry_id = e.id and other.account_id <> wallet
      left join public.ledger_accounts oa on oa.id = other.account_id and oa.kind = 'wallet'
      left join public.profiles p on p.id = oa.owner
     where mine.account_id = wallet
       and (shown is null or abs(mine.amount) <= shown)
     order by mine.id desc
     limit how_many;
end;
$$;

-- Delete my data (M15): duress records go with the rest.
create function public.duress_purged()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.duress_modes where user_id = new.id;
  delete from public.duress_sessions where user_id = new.id;
  return null;
end;
$$;
create trigger profiles_duress_purged after update of purged_at on public.profiles
  for each row when (new.purged_at is not null and old.purged_at is null)
  execute function public.duress_purged();

revoke all on function
  public.unlock_duress(bytea),
  public.duress_session_real(bytea),
  public.duress_state(bytea),
  public.duress_spendable(uuid),
  public.duress_safe_selfie_result(bytea, boolean),
  public.duress_purged()
  from public, anon, authenticated, service_role;
grant execute on function
  public.unlock_duress(bytea),
  public.duress_session_real(bytea),
  public.duress_state(bytea),
  public.duress_safe_selfie_result(bytea, boolean)
  to service_role;
