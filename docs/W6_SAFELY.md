# W6 · Pay me safely without the app: live

Built ahead on 17 Nov 2026 (the 12 buyer screens, for review); switched on
28 Nov 2026 with the app's M9 (Pay me safely) and M18 (WEB 2, the guest
functions). The website owns the public pages (your call, 28 Nov): a
seller's link opened by someone without the app, paying by card, and the
buyer's order afterwards. Done when (roadmap): the link shows who's
selling and the price; a card payment is held and the buyer gets their
order; the texted code opens it; cancel returns the money, It arrived
pays the seller; nothing moves money but the app's database.

## The pages

| Address                  | What it is                                                                                                      |
| ------------------------ | --------------------------------------------------------------------------------------------------------------- |
| `/s/<code>`, `/p/<code>` | The seller's link (the app prints `/p/K7M2`): seller, item, price, how it's held; Pay with the app, Pay by card |
| `/s/<code>/card`         | Your name and number, then the card (the partner simulated: test cards only)                                    |
| `/o/<order>`             | Your order, from the texted link: Open your order, then the order's screen                                      |

The order's screens follow its state: Payment held (just paid), Your order
(waiting, with Cancel), Cancel your order?, Order cancelled (or "Your money
is on its way back" when the seller missed the send-by day), On its way
(with It arrived and Something's wrong), Did your order arrive?, Kemi has
been paid, What's wrong?, We've got your report.

## What was built

**Database (new file for Codebase: `supabase/migrations/20261207090000_web_safely.sql`;
`supabase/tests/database/94_web_safely.sql`, 35 checks; `90_web_breakin.sql`
now expects 23 web functions).**

- Seven doors for the website's role, each over M18's guest function:
  `web.safe_link` (open | closed | not_real, with the seller's name, alias,
  Verified, since when, protected sales and scam reports: never a phone,
  Cyber X ID or account), `web.safe_pay`, `web.safe_order_code`,
  `web.safe_order_open`, `web.safe_order_session`, `web.safe_order`,
  `web.safe_order_act`. M18's own functions stay as they were for the app.
- A limit on texted codes per visitor (`web.safe_rules`, `web.safe_visitors`):
  10 asks an hour, then an hour's pause, found or not, so a stranger can't
  run through four-letter order codes. The app's own limits still apply: a
  code every 45 seconds per order, 5 tries, 10 minutes.
- **A fix the app needed:** the ledger's end-of-transaction check (M4,
  `ledger_entry_balances`) ran at commit as whoever opened the transaction.
  From the website that's `cyberx_website`, which can't read the ledger, so
  a card payment was held and then refused at the very end. The check now
  runs with its owner's rights. Nothing changes for the app.

**The website.**

- `src/lib/safely/rules.ts`: SAFELY_LIVE true; codes as the app makes them
  (four letters; anything else is never looked up); the link and order as
  the pages show them, in Lagos time; which screen an order's state calls
  for; the problem choices as the app stores them.
- `src/lib/safely/card.ts`: the card step standing in for the partner's
  page. The number stays in the browser; only a test card's token and the
  last 4 digits are posted. The card fields have no `name`, so a number
  can't be posted by mistake (a test checks every value posted).
- `src/lib/safely/actions.ts`: Pay by card (the quiet bot check, then
  `web.safe_pay`, then this browser has the order open at once), Open your
  order ("Text me a code", then the code; texts are simulated as in
  sign-in, so for Cyber X test numbers the code shows on the screen),
  and Cancel / It arrived / Something's wrong. The order lives in a cookie
  of its own (`cx_web_order`, 2 hours).
- `src/lib/safely/store.ts`, `session.ts`, `read.ts`; the screens in
  `src/components/safely/` (LinkScreens, CardPay, OpenOrder, OrderScreens).
  "We can't reach Cyber X right now" wherever the database is down, never
  "not a real link".

## Proven

- Database: 94_web_safely 35 of 35; the whole suite 2,716.
- Unit: 528 tests, 99.0% lines.
- Phone and desktop (Android and desktop engines, against a real test
  database with sales made the app's way): the link at both addresses,
  never the seller's phone or ID; a closed link takes nothing; the test
  card pays, the payment is held, the order opens at once, Cancel returns
  the money and the link closes; the declined test card charges nothing and
  a real card number is refused in the browser and never posted; sent, then
  the texted code (wrong once, then right) opens the order on another
  phone, Not yet, then It arrived pays the seller ₦3,000.00 into her wallet;
  Something's wrong keeps the money held; a guessed order code gives
  nothing away until a code is asked for; the whole suite 277 passed, 3
  skipped, twice.

## Choices to confirm (mine, not in the design)

- **Test cards.** The website's card step has its own two numbers, 4111
  1111 1111 1111 (pays) and 4000 0000 0000 0002 (declined), the usual
  sandbox numbers. The app keeps its own list in `src/lib/bank/rules.ts`,
  which I don't have here. When you're at your Mac, either add that file to
  the shared list (then both use the app's numbers) or tell me its numbers
  and I'll put them in `src/lib/safely/card.ts`. One file either way. The
  app's third card (the bank's code page) isn't offered on the website.
- **"Text me a code" is a button,** not sent on opening the page, so a link
  opened by a crawler or a preview doesn't text the buyer. The design's
  "We just texted a 6-digit code to 0812 ••• 6789" is the screen after it.
- **Photos on What's wrong aren't taken** (the design shows "Up to 5 photos").
  That needs file storage, as the scam report's screenshot does; the words
  (up to 280 characters) go through. The report shows the order's reference,
  not a separate report reference, because the app has none.
- **No texted receipt.** The design says "We've texted you a receipt" on
  Kemi has been paid; texts are simulated, so the page says "Your order is
  complete" and shows the reference instead.
- **The order cookie holds one order,** the last one opened in this
  browser, as a buyer has. Opening another order's link asks for its code.
- **A guessed order code shows Open your order**, the same as a real one,
  and says "We can't find an order for this link" only after Text me a code
  (counted against the visitor's 10 an hour).

## Still to do on the app side (needs your Mac)

- The app's `/p/<code>` (signed out) and `/o/<code>` should send the person
  to the website's pages, as `/check-payment` now does for checks; signed
  in, `/p/<code>` keeps working as it does. The app's own guest pages can
  then go, or stay as a fallback.
- The shared card list (above).

## Your steps

1. In Codebase: `npm run db:push`, then commit the new migration, its test
   and the changed break-in test, and push.
2. On your phone, in the app: make a Pay me safely link ("Pay me safely"),
   copy it, and open it in a private window on the website. Pay with 4111
   1111 1111 1111 and your own number (a test number shows the code on the
   screen). Mark it sent in the app, then on the website say it arrived and
   watch your wallet.
