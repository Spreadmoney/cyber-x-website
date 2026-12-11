# W9 · Testing and sign-off: the four live modules (28 Nov 2026)

The early W9 checks (16–17 Nov: secrets, break-ins, the OWASP read-through,
accessibility, speed) covered the website as it stood then. This pass covers
what went live on 28 Nov against the app at M19: W4 Check a payment, W5
Payment request link, W6 Pay me safely without the app, W7 Reports and
forms. Website commits 144a54e (W4), 6438bf8 (W5), 319beac (W7), a801500
(W6), and this one.

## What was checked

**Regression.** Database 2,728 checks (the app's suite with the website's
four new migrations and 91–94). Unit 528 tests, 99.0% lines, 93% branches.
Phone and desktop (Android and desktop engines, against a real test
database built from every app migration): 277 passed, 3 skipped, twice in
a row after W6, and again after the last change. The iPhone WebKit run
happens in GitHub CI once the commits are pushed.

**Break-ins (`90_web_breakin.sql`, now 41 checks).** As the website's own
login: it can read or write none of the tables behind the new doors
(`web.check_visitors`, `web.message_visitors`, `web.messages`,
`web.safe_visitors`) nor the app's (`safe_guests`, `safe_sales`, `sends`,
`pay_codes`, the ledger, `profiles`, `audit_log`); messages sent through
the website can't be read back by it; the app's own guest functions
(`safe_guest_pay` and friends) are shut, only the `web.safe_*` doors
answer; exactly the 23 web functions, no more. Odd input: a reference with
quotes is "not found", a wildcard "not a real code", anything but four
letters "not a real link"; a visitor hash of the wrong length is refused; a
message body over 2,000 characters, details over 2 KB and a kind the
website doesn't have are refused, not stored; a guessed order session
sees nothing and can't release or return money.

**Limits, each with a test.** Checks: 20 in 10 minutes per visitor, then a
15-minute pause (W4). Messages: 5 an hour, then an hour (W7). Texted order
codes: 10 an hour per visitor, then an hour; per order one every 45 seconds,
5 tries, 10 minutes (W6). Every form that reads well goes through the quiet
bot check (a hidden field and a signed stamp; under 2 seconds is a script).

**Money.** The website moves none. The one place money changes hands, Pay
me safely by card, goes through the app's own M9 rules: the card partner's
account to the holding account, released to the seller only on "It
arrived" or silence after the confirm-by day, returned on cancel or a
missed send-by day. The ledger balances after every test
(`ledger_check()`), and the end-of-transaction check now runs with its
owner's rights (the fix in W6; without it a website payment was refused at
commit).

**Private things stay private.** The link shows a seller's name, alias,
Verified, since when, protected sales and scam reports; never a phone,
Cyber X ID, legal name, account or balance (a test reads the function's
columns). The order shows the buyer's own number masked. A check shows
first names with an initial only. A code's link shows a first name and an
alias, never the amount. Messages store what the person typed and never
look an alias up, so none of the forms can tell whether an alias exists.
Every link page is `noindex`, `no-referrer`.

**Secrets and packages.** No keys in the repo (pattern search: only the
test fixtures in `guards.test.ts`). `npm audit`: 0 vulnerabilities, with
and without dev packages.

**Accessibility.** axe (best practices, heading order, one h1, one main
landmark) on every new screen in the phone and desktop runs, including the
turned-back and paused states; no sideways scroll; fields 16px on phones
(the iPhone zoom rule) on all six form pages; the honeypot is out of the
Tab order and hidden from screen readers; notices use `role="status"`,
field errors are tied to their fields. Lighthouse 13.6 on a production
build, mobile: Check, Report, Contact 99–100 performance, 100
accessibility, best practices and SEO; the three link pages 100/100/100
and SEO 63 only because they are `noindex` on purpose. LCP 0.7–1.0 s.

**Design.** The 19 live screens are in `website-live-screens-28nov.pdf`
(phone width, taken from the real flows, not previews) for a side-by-side
with Figma. One fix from looking at them: a disabled button (Pay before the
card is complete, a form while it sends) now looks disabled.

## Changes from the design, gathered (each explained in its stage's doc)

- W5: the "request link" is a payment code's link; no "Sent to" row;
  "Chidi is asking for a payment."
- W6: "Text me a code" is a button rather than sent on opening; photos on
  What's wrong aren't taken yet; no texted receipt; the card step has the
  website's two test numbers until it shares the app's list.
- W7: a turned-back form keeps the person on the form with a line above the
  button; the complaint day is 14 days (the app's rule for Nigeria); the
  scam report's screenshot stays in the browser; references are the
  database's (SCM-7Q4M-2811, CT-, CMP-, CR-).
- W4: the receipt's amount must match; "Paused" is a state of its own.

## Demo run-through (your phone, 15 minutes)

The website is live at its vercel.app address once you've pushed and
deployed; the app's Supabase project needs `npm run db:push` first (see
"Your steps"). Use a Cyber X test number for the buyer so texted codes show
on the screen.

1. **Check a payment.** In the app, send ₦1,000 to a friend's test account.
   On the website, Help › Check a payment: type the reference from the
   receipt and ₦1,000 → "This payment is real", first names only. Type
   ₦1,500 → "Not found". Type it 21 times quickly → "Paused".
2. **Payment request link.** In the app, Receive › Pay me (a code); copy its
   link and open it in a private window → "Kemi is asking for a payment."
   with Verified and no amount. "Open in the Cyber X app" signs you in and
   shows the code's card. Retire the code and open the link again →
   cancelled.
3. **Pay me safely.** In the app, Pay me safely: a thing, ₦2,000, 3 days.
   Open the link in a private window → the seller card. Pay by card with
   4111 1111 1111 1111, your test number → "Your payment is held" and the
   order. In the app, the sale says Payment secured; mark it sent. Back on
   the website, the order says "on its way" → It arrived → "Kemi has been
   paid"; your app wallet shows ₦2,000. Try the whole thing again with 4000
   0000 0000 0002 → declined, nothing charged. Open an order link on a
   second phone → Text me a code → the code shows (test number) → open.
4. **Forms.** Send a short Contact message and a Complaint; keep the two
   references. Once the Admin page exists, they are the first two in its
   inbox. Try a sixth message in an hour → paused, your words still in the
   box.

## Still open

- **Push.** The cloud can't push to GitHub (the repos aren't in this
  session's allowed set), so the four commits are in the patch and the
  full snapshot in the w6 folder; CI's iPhone run happens on push.
- **App side, needs your Mac:** `npm run db:push` and the commit of the
  seven SQL files (listed in each stage's doc); the Admin page for website
  messages; `/c/<code>`, `/p/<code>` and `/o/<code>` forwarding to the
  website for someone not signed in; the shared card list.
- **Before strangers get the link** (unchanged from the early checks):
  real SMS or the test-number allowlist in both projects; a lawyer for the
  legal pages; the partner bank and licence wording; real team photos.
