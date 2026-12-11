-- ===========================================================================
-- M4 part 2: test money (Ayora, 18 Nov)
--
-- Until a partner bank is connected (M10), staff add test money to an
-- account from the team page, with a note. It comes from Cyber X's
-- 'test_money' account, is labelled "Test money" everywhere it shows, and
-- stays within the account's limits (money_may_move 'in'): tier 0 can't
-- receive, and the balance limit and first-day cap hold. Nobody can add it
-- to their own account. It stops when ledger_settings.test_money is off.
-- ===========================================================================

-- added | duplicate | off | over_max | <a money_may_move reason>, with the
-- entry and the account's balance after.
create function public.staff_add_test_money(
  session_token_hash bytea, target uuid, how_much bigint, note text, key text
)
returns table (outcome text, entry bigint, balance_after bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  settings public.ledger_settings;
  source uuid;
  wallet uuid;
  have bigint;
  check_in record;
  done bigint;
  made bigint;
begin
  if note is null or char_length(btrim(note)) not between 10 and 140 then
    raise exception 'Say why, in 10 to 140 characters.' using errcode = '22023';
  end if;
  if how_much is null or how_much <= 0 then
    raise exception 'An amount must be more than zero.' using errcode = '22023';
  end if;
  if key is null or char_length(key) not between 8 and 120 then
    raise exception 'A key is needed.' using errcode = '22023';
  end if;
  if target = staff then
    raise exception 'Nobody can add test money to their own account.' using errcode = '42501';
  end if;
  select * into settings from public.ledger_settings;
  if not settings.test_money then
    return query select 'off'::text, null::bigint, null::bigint;
    return;
  end if;
  wallet := public.wallet_of(target);
  select a.id into source from public.ledger_accounts a where a.code = 'test_money';
  -- The same order as every other movement: by id.
  perform 1 from public.ledger_accounts a where a.id in (source, wallet) order by a.id for update;
  select e.id into done from public.ledger_entries e where e.idem_key = key;
  select a.balance into have from public.ledger_accounts a where a.id = wallet;
  if done is not null then
    return query select 'duplicate'::text, done, have;
    return;
  end if;
  if how_much > settings.test_money_max then
    return query select 'over_max'::text, null::bigint, have;
    return;
  end if;
  select * into check_in from public.ledger_may_move(target, 'in', how_much, wallet);
  if not check_in.allowed then
    return query select check_in.reason, null::bigint, have;
    return;
  end if;
  made := public.ledger_post(source, wallet, how_much, 'test_money', key, btrim(note), staff);
  insert into public.audit_log (actor_id, subject_id, action, details)
  values (staff, target, 'money.test_added',
          jsonb_build_object('entry', made, 'amount', how_much, 'note', btrim(note)));
  return query select 'added'::text, made, have + how_much;
end;
$$;

-- The team page: an account's wallet, its last entries, and the latest
-- daily add-up.
create function public.staff_wallet(session_token_hash bytea, target uuid)
returns table (currency text, balance bigint, test_money boolean, test_money_max bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
  wallet uuid := public.wallet_of(target);
begin
  return query
    select a.currency, a.balance, s.test_money, s.test_money_max
      from public.ledger_accounts a, public.ledger_settings s
     where a.id = wallet;
end;
$$;

create function public.staff_ledger_health(session_token_hash bytea)
returns table (ran_at timestamptz, problems integer, details jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  staff uuid := public.staff_session(session_token_hash);
begin
  return query
    select c.ran_at, c.problems, c.details from public.ledger_checks c order by c.id desc limit 1;
end;
$$;

revoke all on function
  public.staff_add_test_money(bytea, uuid, bigint, text, text),
  public.staff_wallet(bytea, uuid),
  public.staff_ledger_health(bytea)
  from public, anon, authenticated, service_role;
grant execute on function
  public.staff_add_test_money(bytea, uuid, bigint, text, text),
  public.staff_wallet(bytea, uuid),
  public.staff_ledger_health(bytea)
  to service_role;
