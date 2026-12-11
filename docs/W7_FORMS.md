# W7 · Reports and forms: live

Built ahead on 17 Nov 2026; switched on 28 Nov 2026 with the app's Admin
(M19). Done when (roadmap): a scam report, a message, a complaint and an
introduction are stored for the team with a reference the person keeps; a
complaint carries the day it should be resolved by; scripts are turned back
quietly; one visitor can't flood the inbox; nothing is promised that the team
can't do.

## What was built

**Database (new file for Codebase: `supabase/migrations/20261206090000_web_messages.sql`;
`supabase/tests/database/93_web_messages.sql`, 28 checks; `90_web_breakin.sql`
now expects 16 web functions).**

- `web.messages`: the four kinds (`scam_report`, `contact`, `complaint`,
  `careers`), the person as they gave themselves (name, how to reply, their
  alias or Cyber X ID if typed: never looked up, never linked to an account),
  the body (at most 2,000 characters) and the form's other fields in
  `details` (a report's kind and day, a topic, a reference, a link; at most
  2 KB). Owner only: the website never reads messages back.
- `web.message_send(visitor, kind, name, reply, who, body, details, key)`:
  the one function the website may call. It keeps the per-visitor limit
  (5 messages in an hour, then an hour's pause, from `web.message_rules()`),
  refuses anything over size (`invalid`), and answers `sent` with the
  reference. The same `key` twice is the same message (a form sent again).
- References: `SCM-7Q4M-2811`, `CT-…`, `CMP-…`, `CR-…`: four letters without
  0, 1, I and O, then the day and month in Lagos.
- A complaint's `resolve_by` is now + the country's `complaint_days` (14 for
  Nigeria, the same number as the app's own complaints, M16).
- For CYBER X Admin (M19): `public.staff_web_messages(token)` (the inbox,
  open and picked, oldest first), `public.staff_web_message(token, ref)`
  (one, with how to reply) and `public.staff_web_message_act(token, ref,
'pick' | 'done', note)`. All take a staff session like the rest of Admin
  and are granted to `service_role` only.
- Audit: `website.message_sent`, `website.message_paused`,
  `website.message_done`.

**The website.**

- `src/lib/forms/rules.ts`: `FORMS_LIVE` is true (false turns all four back
  into "open soon" pages that send nothing); `FORM_NOTICES` and `formatDay`.
- `src/lib/forms/send.ts`: one path for all four forms: the quiet bot check
  (W4's honeypot and signed stamp, now shared in `QuietFields`), the
  visitor's hash (`lib/forms/visitor.ts`, also used by Check a payment),
  the per-serving token (`once`) as the idempotency key, the call through
  `web.message_send` (`lib/forms/store.ts`), and the answer: Sent with the
  reference (a complaint with its day), or the form back with a line above
  the button and everything still typed: too quick, stale, paused until a
  time, too long, or "We can't reach Cyber X right now".
- `src/lib/report/actions.ts` and `src/lib/messages/actions.ts`: each form's
  fields mapped to the message (a report's kind and day, a topic, a
  reference, a link go in details).
- The four pages are made per visit (`force-dynamic`) because the form
  carries the stamp. The "nothing is sent yet" notes are gone while
  FORMS_LIVE is on. The Sent pages are as designed: the reference to keep;
  for a complaint, "We'll reply within 3 days" and "We aim to resolve it by
  12 Dec 2026".
- A screenshot on Report a scam is still checked in the browser (kind and
  size) and not sent: that needs file storage, and is noted below.

## Proven

- Database: 93_web_messages 28 of 28; the whole suite 2,681.
- Unit: 512 tests, 99.1% lines (the new `send.test.ts`, the actions'
  mapping, the forms' quiet fields and turned-back state).
- Phone and desktop (Android and desktop engines, against a real test
  database): a scam report, a contact message, a complaint and an
  introduction each land in `web.messages` with exactly the fields typed
  and nothing else; a complaint's day is 14 days out and shown in Lagos
  time; a form posted straight back is "That was quick" with nothing lost;
  a sixth message in an hour from one address is paused, with the message
  still in the box; the whole suite 293 passed, 3 skipped, twice.

## Choices to confirm (mine, not in the design)

- **Limit: 5 messages an hour per visitor, then an hour's pause.** Every
  message counts, including a report. Said in plain words on the form, with
  what was typed kept.
- **A turned-back form keeps the person on the form**, never a separate
  "paused" page: a 2,000-character complaint is not thrown away.
- **No account lookup.** A complaint asks for an alias or Cyber X ID, but it
  is stored as typed and never checked against accounts, so the form can't
  be used to find out whether an alias exists.
- **The complaint day is 14 days** (the app's `dispute_rules` for Nigeria)
  and "reply within 3 days" is the page's own promise (`reply_days` in
  `web.message_rules()`). Both are numbers you can change in one place.
- **Screenshots aren't sent.** Taking files from anyone on the internet
  needs storage, scanning and a size budget; until then the form says
  "Screenshot (optional)" and keeps it in the browser. If you want them,
  that is a W7 follow-up with the app's own storage rules.
- **"Not resolved by then? You can take it to the Central Bank of Nigeria."**
  is the existing copy on the complaint's Sent page. It describes the
  consumer-protection route in general terms and names no numbers.

## Still to do on the app side (needs your Mac)

- An Admin page (M19) that reads `staff_web_messages`, opens one with
  `staff_web_message`, and picks or closes it with `staff_web_message_act`.
  The functions and tests are done; the page follows the pattern of the
  other Admin lists.

## Your steps

1. In Codebase: `npm run db:push`, then commit the new migration, its test
   and the changed break-in test, and push.
2. On your phone: send a short message from Contact us and a complaint from
   Complaints; keep the references. Once the Admin page exists, they should
   be the first two in its inbox.
