# W5 · Payment request link: live

Built ahead on 17 Nov 2026; switched on 28 Nov 2026 with the app's M7.
Done when (roadmap): the page shows who is asking and the state, never the
amount; open, paid, expired and cancelled from real requests made on a
phone; a guessed code shows Not a real link; signed-up people land in the
app, others on Get the app.

## What the app really shares

The app's requests (RCV 1) go to a named person inside the app, in
Settlements: they have no link. What the app shares as a link is a
**payment code** (RCV 2, "Pay me"): a QR and `/c/CX-7K2B-1509`, for one
payment or live for up to a week. So the website's "payment request link"
is a payment code's link, opened by someone without the app. The design's
five states map onto a code as follows.

| Website   | Code (the app's `code_status`)                                                    |
| --------- | --------------------------------------------------------------------------------- |
| open      | live (a one-payment code whose payment is in its 30 seconds still counts as open) |
| paid      | retired after its one payment                                                     |
| cancelled | retired by its owner                                                              |
| expired   | its hours ran out                                                                 |
| not real  | no such code, or not a code of ours at all                                        |

## What was built

**Database (new file for Codebase: `supabase/migrations/20261205090000_web_code_link.sql`;
`supabase/tests/database/92_web_code_link.sql`, 17 checks; `90_web_breakin.sql`
now expects 15 web functions).** `web.code_link(reference)`: the state and
the owner's name and alias, nothing else. The amount, the purpose, the
Cyber X ID, a phone number and the payments are never asked for, so they
can't reach the page.

**The website.**

- Answers at `/r/<code>` (the design's address) and `/c/<code>` (the address
  the app prints), with or without the dashes and in any case.
- `src/lib/requests/rules.ts`: REQUESTS_LIVE is true; `normaliseCode`
  (anything that can't be `CX-XXXX-DDDD` is not a real link and is never
  looked up); `viewOf` turns the database's answer into the page.
- `src/lib/requests/store.ts` and `read.ts`: the one call, and "We can't
  reach Cyber X right now" when the database is down (never "not a real
  link" while it can't be checked).
- The page: a code is for anyone, so there is no "Sent to" row and the
  title is "Chidi is asking for a payment."; "Open in the Cyber X app" goes
  to the app's own code link, `APP_URL/c/CX-…`, which opens the code's card
  once the person is signed in; "Get the app" for everyone else. A paid
  code says the owner can share a new one.

## Proven

- Database: 92_web_code_link 17 of 17; the whole suite 2,653.
- Unit: 501 tests, 99.1% lines.
- Phone and desktop (Android and desktop engines, against a real test
  database with codes made the app's way): a one-payment code shows "Chidi
  is asking for a payment.", the alias and Verified, at both addresses,
  never ₦, the amount, the purpose or the Cyber X ID; a retired code says
  cancelled; a code whose hours ran out says expired; four non-codes are
  not real links and aren't indexed; the four preview states; the whole
  suite 285 passed, 3 skipped, twice.

## Choices to confirm (mine, not in the design)

- **A code's link is the request link.** If you want the app to share
  requests to named people as links too, that is an app change (M7) and the
  page already handles "Sent to".
- **No limit per visitor** on opening links: a code's reference is random
  (over 16 billion), the page shows only a public alias and a first name,
  and links are meant to be opened by many people.
- **"Open in the Cyber X app"** points at the app's `/c/<code>`, which signs
  the person in first. On a phone without the app that lands on the app's
  sign-in page; "Get the app" sits right under it.

## Still to do on the app side (needs your Mac)

- The app's `/c/<code>` should send a visitor who isn't signed in to the
  website's `/c/<code>` (as `/check-payment` now does for checks), and keep
  working as it does for someone signed in. I need the app's session cookie
  name to write it; it is a small change to `src/app/c/[ref]/page.tsx`.

## Your steps

1. In Codebase: `npm run db:push`, then commit the new migration, its test
   and the changed break-in test, and push.
2. On your phone: make a payment code in the app ("Pay me"), copy its link
   and open it in a private window, then on the website with `/r/` instead
   of `/c/`. Retire a code and open its link again.
