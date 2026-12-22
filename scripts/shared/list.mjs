/**
 * The parts the website shares with the app. Codebase (the app) owns them:
 * they are changed there, then copied here by `npm run sync:shared`.
 *
 * Each entry is a path inside Codebase. The copy lands at the same path here,
 * so imports between shared files keep working, unless `to` says otherwise.
 * `extract: "theme"` copies only the @theme block (the design tokens) of a
 * stylesheet.
 *
 * Add an entry when a stage needs another shared part, then run the sync.
 */
export const SHARED = [
  // Design tokens: colours, type, shapes and motion.
  { from: "src/app/globals.css", to: "src/shared/app-theme.css", extract: "theme" },
  // The logo and the browser icons.
  { from: "src/components/brand/Wordmark.tsx" },
  { from: "src/components/brand/Wordmark.test.tsx" },
  { from: "src/app/icon.svg" },
  { from: "src/app/apple-icon.png" },
  // Country pack: naira, tiers and limits, the new-phone cap, phone format.
  { from: "src/config/countries/index.ts" },
  { from: "src/config/countries/ng.ts" },
  { from: "src/config/countries/types.ts" },
  { from: "src/config/countries/countries.test.ts" },
  // Money, alias and phone rules.
  { from: "src/lib/money.ts" },
  { from: "src/lib/money.test.ts" },
  { from: "src/lib/alias.ts" },
  { from: "src/lib/alias.test.ts" },
  { from: "src/lib/phone.ts" },
  { from: "src/lib/phone.test.ts" },
  // Texts and email: the providers' rules (requests, answers, the words).
  // The sending itself is the website's own (src/lib/auth/sms.ts): the
  // app's sender reads its database as the server, which the website can't.
  { from: "src/lib/sms/rules.ts" },
  { from: "src/lib/sms/rules.test.ts" },
  { from: "src/lib/email/rules.ts" },
  { from: "src/lib/email/rules.test.ts" },
  // The app's database, so the website's tests can build a real one (W2).
  // Add each new migration the website relies on, then sync.
  { from: "scripts/db/local-supabase-shim.sql", to: "db/local-supabase-shim.sql" },
  // Every app migration, in order, so the website's test database is the
  // app's (W4 brought in the lot: a receipt check needs payments and wallets).
  {
    from: "supabase/migrations/20261113120000_identity_foundation.sql",
    to: "db/migrations/20261113120000_identity_foundation.sql",
  },
  {
    from: "supabase/migrations/20261113160000_alias_reserved_words_anywhere.sql",
    to: "db/migrations/20261113160000_alias_reserved_words_anywhere.sql",
  },
  {
    from: "supabase/migrations/20261114180000_signups.sql",
    to: "db/migrations/20261114180000_signups.sql",
  },
  {
    from: "supabase/migrations/20261114210000_signup_phone.sql",
    to: "db/migrations/20261114210000_signup_phone.sql",
  },
  {
    from: "supabase/migrations/20261114230000_signup_account.sql",
    to: "db/migrations/20261114230000_signup_account.sql",
  },
  {
    from: "supabase/migrations/20261115080000_signup_finish.sql",
    to: "db/migrations/20261115080000_signup_finish.sql",
  },
  {
    from: "supabase/migrations/20261115120000_signup_decisions.sql",
    to: "db/migrations/20261115120000_signup_decisions.sql",
  },
  {
    from: "supabase/migrations/20261116090000_signin.sql",
    to: "db/migrations/20261116090000_signin.sql",
  },
  {
    from: "supabase/migrations/20261116150000_website_login.sql",
    to: "db/migrations/20261116150000_website_login.sql",
  },
  {
    from: "supabase/migrations/20261116160000_unlock.sql",
    to: "db/migrations/20261116160000_unlock.sql",
  },
  {
    from: "supabase/migrations/20261116180000_freeze.sql",
    to: "db/migrations/20261116180000_freeze.sql",
  },
  {
    from: "supabase/migrations/20261116200000_recovery.sql",
    to: "db/migrations/20261116200000_recovery.sql",
  },
  {
    from: "supabase/migrations/20261116220000_phone_move.sql",
    to: "db/migrations/20261116220000_phone_move.sql",
  },
  {
    from: "supabase/migrations/20261116230000_approvals.sql",
    to: "db/migrations/20261116230000_approvals.sql",
  },
  {
    from: "supabase/migrations/20261116233000_web_signin.sql",
    to: "db/migrations/20261116233000_web_signin.sql",
  },
  {
    from: "supabase/migrations/20261117090000_tiers.sql",
    to: "db/migrations/20261117090000_tiers.sql",
  },
  {
    from: "supabase/migrations/20261117100000_identity_nin.sql",
    to: "db/migrations/20261117100000_identity_nin.sql",
  },
  {
    from: "supabase/migrations/20261117110000_identity_selfie.sql",
    to: "db/migrations/20261117110000_identity_selfie.sql",
  },
  {
    from: "supabase/migrations/20261117120000_identity_open.sql",
    to: "db/migrations/20261117120000_identity_open.sql",
  },
  {
    from: "supabase/migrations/20261117130000_tier_two.sql",
    to: "db/migrations/20261117130000_tier_two.sql",
  },
  {
    from: "supabase/migrations/20261117140000_tier_three.sql",
    to: "db/migrations/20261117140000_tier_three.sql",
  },
  {
    from: "supabase/migrations/20261117150000_flow_selfies.sql",
    to: "db/migrations/20261117150000_flow_selfies.sql",
  },
  {
    from: "supabase/migrations/20261118090000_profile_alias.sql",
    to: "db/migrations/20261118090000_profile_alias.sql",
  },
  {
    from: "supabase/migrations/20261118100000_profile_details.sql",
    to: "db/migrations/20261118100000_profile_details.sql",
  },
  {
    from: "supabase/migrations/20261118110000_profile_security.sql",
    to: "db/migrations/20261118110000_profile_security.sql",
  },
  {
    from: "supabase/migrations/20261118120000_profile_advanced.sql",
    to: "db/migrations/20261118120000_profile_advanced.sql",
  },
  {
    from: "supabase/migrations/20261118130000_profile_limits.sql",
    to: "db/migrations/20261118130000_profile_limits.sql",
  },
  {
    from: "supabase/migrations/20261118140000_profile_privacy.sql",
    to: "db/migrations/20261118140000_profile_privacy.sql",
  },
  {
    from: "supabase/migrations/20261119085000_app_wake_kind.sql",
    to: "db/migrations/20261119085000_app_wake_kind.sql",
  },
  {
    from: "supabase/migrations/20261119090000_app_holds.sql",
    to: "db/migrations/20261119090000_app_holds.sql",
  },
  {
    from: "supabase/migrations/20261119100000_app_session_ended.sql",
    to: "db/migrations/20261119100000_app_session_ended.sql",
  },
  {
    from: "supabase/migrations/20261119110000_app_device_signals.sql",
    to: "db/migrations/20261119110000_app_device_signals.sql",
  },
  {
    from: "supabase/migrations/20261120090000_ledger.sql",
    to: "db/migrations/20261120090000_ledger.sql",
  },
  {
    from: "supabase/migrations/20261120100000_test_money.sql",
    to: "db/migrations/20261120100000_test_money.sql",
  },
  {
    from: "supabase/migrations/20261120110000_home.sql",
    to: "db/migrations/20261120110000_home.sql",
  },
  {
    from: "supabase/migrations/20261120120000_duress_view.sql",
    to: "db/migrations/20261120120000_duress_view.sql",
  },
  {
    from: "supabase/migrations/20261121090000_notifications.sql",
    to: "db/migrations/20261121090000_notifications.sql",
  },
  {
    from: "supabase/migrations/20261122090000_send.sql",
    to: "db/migrations/20261122090000_send.sql",
  },
  {
    from: "supabase/migrations/20261123090000_receive.sql",
    to: "db/migrations/20261123090000_receive.sql",
  },
  {
    from: "supabase/migrations/20261124090000_mutuals.sql",
    to: "db/migrations/20261124090000_mutuals.sql",
  },
  {
    from: "supabase/migrations/20261125090000_safe.sql",
    to: "db/migrations/20261125090000_safe.sql",
  },
  {
    from: "supabase/migrations/20261126090000_history.sql",
    to: "db/migrations/20261126090000_history.sql",
  },
  {
    from: "supabase/migrations/20261127090000_money_in_out.sql",
    to: "db/migrations/20261127090000_money_in_out.sql",
  },
  {
    from: "supabase/migrations/20261128090000_bills.sql",
    to: "db/migrations/20261128090000_bills.sql",
  },
  {
    from: "supabase/migrations/20261129090000_online.sql",
    to: "db/migrations/20261129090000_online.sql",
  },
  {
    from: "supabase/migrations/20261130090000_askx.sql",
    to: "db/migrations/20261130090000_askx.sql",
  },
  {
    from: "supabase/migrations/20261201090000_disputes.sql",
    to: "db/migrations/20261201090000_disputes.sql",
  },
  {
    from: "supabase/migrations/20261202090000_ussd_web.sql",
    to: "db/migrations/20261202090000_ussd_web.sql",
  },
  {
    from: "supabase/migrations/20261203090000_admin.sql",
    to: "db/migrations/20261203090000_admin.sql",
  },
  {
    from: "supabase/migrations/20261204090000_web_check.sql",
    to: "db/migrations/20261204090000_web_check.sql",
  },
  {
    from: "supabase/migrations/20261205090000_web_code_link.sql",
    to: "db/migrations/20261205090000_web_code_link.sql",
  },
  {
    from: "supabase/migrations/20261206090000_web_messages.sql",
    to: "db/migrations/20261206090000_web_messages.sql",
  },
  {
    from: "supabase/migrations/20261207090000_web_safely.sql",
    to: "db/migrations/20261207090000_web_safely.sql",
  },
  {
    from: "supabase/migrations/20261208090000_askx_chats.sql",
    to: "db/migrations/20261208090000_askx_chats.sql",
  },
  {
    from: "supabase/migrations/20261211090000_signup_email.sql",
    to: "db/migrations/20261211090000_signup_email.sql",
  },
  {
    from: "supabase/migrations/20261211100000_web_messages_admin.sql",
    to: "db/migrations/20261211100000_web_messages_admin.sql",
  },
  {
    from: "supabase/migrations/20261214090000_email_connect.sql",
    to: "db/migrations/20261214090000_email_connect.sql",
  },
  {
    from: "supabase/migrations/20261217090000_web_code_email.sql",
    to: "db/migrations/20261217090000_web_code_email.sql",
  },
];
