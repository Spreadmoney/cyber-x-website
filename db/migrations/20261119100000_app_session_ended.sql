-- ===========================================================================
-- M17 App-wide states, part 4: "Session expired" (APP 1.07)
--
-- Why this phone's session ended, when it ended by itself: unused for 30
-- minutes ('idle'), 12 hours in all ('expired'), or 5 minutes away without
-- a Payment PIN ('locked'). Nothing for a session the person ended, or one
-- ended for any other reason (those have screens of their own). Only the
-- session's own secret can ask, and only for a week.
-- ===========================================================================

create function public.session_ended_why(session_token_hash bytea)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select s.ended_reason from public.sessions s
   where s.token_hash = session_token_hash
     and s.ended_at > now() - interval '7 days'
     and s.ended_reason in ('idle', 'expired', 'locked')
$$;

revoke all on function public.session_ended_why(bytea) from public, anon, authenticated;
grant execute on function public.session_ended_why(bytea) to service_role;
