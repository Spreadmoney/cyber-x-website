# W4 · Check a payment: live

Built ahead on 17 Nov 2026 (the page, with every state behind previews);
switched on 28 Nov 2026 once the app had Send (M6) and History (M14).
Done when (roadmap): a payment made in the app checks as real; a changed
amount or reference fails; repeated guesses are blocked, a person checking
normally is not; first names and initials only, never a balance, full name
or account number.

## Ayora's decisions (28 Nov 2026)

1. **The website owns the public web pages.** The app's own copies (M18's
   `/check-payment`, later `/p/…`, `/o/…` and `/freeze/web`) send people to
   the website. One place, one design.
2. **One stage at a time**, as before: W4, then W5, W6, W7, then W9.

## What was built

**Database (new files for Codebase: `supabase/migrations/20261204090000_web_check.sql`,
`supabase/tests/database/91_web_check.sql`, 24 checks; `90_web_breakin.sql`
now expects 14 web functions).** `web.check_payment(visitor, reference,
amount)`, run by the website's login only. It uses M14's `receipt_check` as
it is (a finished payment, by reference) and adds: the amount must match
too (a wrong amount is "not found", and the real amount is never told);
first name and initial, "Maryam B."; and a limit per visitor, 20 checks in
10 minutes, then a 15-minute pause written to the audit log as
`website.check_paused`. Every check counts, real or not: the risk is
guessing references, not wrong answers.

**The app (one file changed in Codebase: `src/app/check-payment/page.tsx`,
plus `src/lib/security/relatedOrigins.ts` and its test).** Where
WEBSITE_URL is set (it is, on Vercel, for passkeys), `/check-payment` sends
the visitor to the website's `/check`. Without it (a laptop, the app's own
phone tests) the app's screen still shows, so M18's test keeps passing.

**The website.**

- `src/lib/check/store.ts`: the one call to the web function.
- `src/lib/check/actions.ts`: reads the two fields, runs the bot check,
  asks the database, answers Real, Not found or Paused; "We can't reach
  Cyber X" keeps what was typed.
- `src/lib/check/rules.ts`: CHECKS_LIVE is true; a reference typed without
  its dashes or with spaces (`dx77410912`, `DX 7741 0912`) becomes
  `DX-7741-0912`, the form receipts print; a new `paused` state and its
  preview.
- `src/lib/forms/bot.ts` (W4.3, reused by W7.3): a field nobody sees (out
  of sight, out of the Tab order, hidden from screen readers) and a signed
  stamp of when the form was served. Sent back inside two seconds: "That was
  quick"; older than an hour: "This page had been open a while". Signed with
  BOT_CHECK_SECRET or, without one, a secret derived from DATABASE_URL, so
  every server behind the website signs the same way.
- The page is made per visit (`force-dynamic`), so the stamp is fresh.
- Shared parts: every app migration is now copied (66 parts, from 29), so
  the website's test database is the app's; the app's country pack now
  carries fee bands (`send.feeBands`), which W3's Fees page can read next.

## Proven

- Database: 91_web_check 24 of 24; the whole suite 2,660 on a local
  Postgres with every migration.
- Unit: 495 tests, 99.3% lines (new: bot check 4, check action 7, form 3).
- Phone and desktop (Android and desktop engines, against a real test
  database with a payment made the app's way: test money, approval, Send,
  release): a finished payment checks as real with "Ayora O." and "Maryam
  B." and never the surnames, aliases or IDs; the amount off by ₦1 is not
  found; a made-up reference is not found; a held payment is not found;
  a form posted straight back is asked to try again; the three preview
  states; the whole suite 279 passed, 3 skipped, twice. iPhone WebKit runs
  in GitHub's checks.
- Accessibility: zero violations on every state; the honeypot is not in the
  accessible tree.

## Choices to confirm (mine, not in the design)

- **Twenty checks in ten minutes, then a 15-minute pause**, per visitor.
  Shared connections (an office, a campus) share the count.
- **Two seconds** is the least a person needs on the form; a faster post is
  asked to try again, not refused.
- **"Someone on Cyber X"** where an account has no name on it.
- **A held payment is "not found"**, as the app's own check says: it isn't
  finished, and the seller should wait for "Accepted, final".
- **Paid at** shows the date and time in Lagos time, "28 Nov 2026, 10:41".

## Your steps

1. In Codebase: `npm run db:push` (the new migration), then commit the five
   files (`git add supabase/migrations/20261204090000_web_check.sql
supabase/tests/database/91_web_check.sql supabase/tests/database/90_web_breakin.sql
src/app/check-payment/page.tsx src/lib/security/relatedOrigins.ts
src/lib/security/relatedOrigins.test.ts`) and push.
2. The website redeploys from GitHub on its own. Nothing to add in Vercel:
   BOT_CHECK_SECRET is optional.
3. On your phone: make a payment in the app, open the receipt's reference
   and amount on the website's Check a payment; then change the amount by
   ₦1. Then try the app's `/check-payment` address: it should land on the
   website.
