-- ===========================================================================
-- M17 App-wide states · a third kind of recovery: "wake"
--
-- A dormant account (APP 2.07), or one restricted until a new selfie
-- (APP 2.04), is woken on its own phone with the recovery steps of M2: a
-- code to the number, then a selfie matched to the NIN photo. No new
-- password or PIN follows.
--
-- On its own, because a new enum value can only be used once it is
-- committed (the next migration uses it).
-- ===========================================================================

alter type public.recovery_kind add value if not exists 'wake';
