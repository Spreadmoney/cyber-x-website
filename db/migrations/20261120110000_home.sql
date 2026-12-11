-- ===========================================================================
-- M4 part 3: what Home and Wallet show (HOM 1.01–1.02, FND 6.01)
--
-- A person sees only their own wallet: both functions start from an
-- unlocked session and never take an account id. Test money shows as test
-- money; the team's note about it stays with the team.
-- ===========================================================================

-- The balance on Home and Wallet.
create function public.wallet_home(session_token_hash bytea)
returns table (currency text, balance bigint)
language plpgsql
security definer
set search_path = ''
as $$
declare
  s record;
  wallet uuid;
begin
  select * into s from public.session_unlocked(session_token_hash);
  wallet := public.wallet_of(s.user_id);
  return query select a.currency, a.balance from public.ledger_accounts a where a.id = wallet;
end;
$$;

-- Recent activity (HOM 1.02): the last movements on the wallet, newest
-- first. amount is signed for this wallet (money in > 0, out < 0); for a
-- transfer, the other person's name and alias; the payer's note.
create function public.wallet_activity(session_token_hash bytea, how_many integer)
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
begin
  if how_many is null or how_many not between 1 and 50 then
    raise exception 'Ask for 1 to 50.' using errcode = '22023';
  end if;
  select * into s from public.session_unlocked(session_token_hash);
  wallet := public.wallet_of(s.user_id);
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
     order by mine.id desc
     limit how_many;
end;
$$;

revoke all on function
  public.wallet_home(bytea),
  public.wallet_activity(bytea, integer)
  from public, anon, authenticated;
grant execute on function
  public.wallet_home(bytea),
  public.wallet_activity(bytea, integer)
  to service_role;
