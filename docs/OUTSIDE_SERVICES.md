# What on the website depends on an outside service (11 Dec 2026)

Ayora couldn't sign in with her alias and password: after the password the
website texts a code, texts were off, and her number wasn't a test number,
so no code could reach her. She asked that this not be the only place
looked at. Everything on the website that leans on a service outside Cyber
X's own code, and where each stands.

| Where                                                | Service                           | Today                                                                                                                                                                                                                                                                                                     |
| ---------------------------------------------------- | --------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Sign in (password, then a code; or a code alone), W2 | Texts                             | **Fixed today.** Real texts through the same providers as the app (Sendchamp, Africa's Talking or Termii) once that provider's settings are in the website's Vercel project. Test numbers still get their code on the screen. Until set up: code on screen for test numbers only, and the screen says so. |
| Freeze my account when signed out, W2                | Texts (it is a sign-in)           | Same as sign in.                                                                                                                                                                                                                                                                                          |
| Open your order (the 6-digit code), W6               | Texts                             | Same as sign in; "We couldn't send the text just now" when the provider refuses.                                                                                                                                                                                                                          |
| "We've texted a link" after a card payment, W6       | Texts                             | **Fixed today.** The link is texted once a provider is set up; until then the page says "This page is your order's link. Keep it." and shows the address, instead of claiming a text went.                                                                                                                |
| Sign in with a passkey, W2                           | The app's `/.well-known/webauthn` | Working since 16 Nov (`WEBSITE_URL` on the app's Vercel). Nothing outside Cyber X.                                                                                                                                                                                                                        |
| Every live page                                      | Supabase (the app's database)     | Working: `DATABASE_URL` as `cyberx_website`. Down → "We can't reach Cyber X right now", never a wrong answer.                                                                                                                                                                                             |
| Pay by card, W6                                      | A card partner                    | Simulated by decision (24 Nov): test cards only, labelled Test. A real partner is a later stage and a licence question, not a setting.                                                                                                                                                                    |
| Contact, Complaints, Careers, Report a scam, W7      | None (stored for Admin)           | No email is sent to the person; the team replies by hand from Admin once that page exists.                                                                                                                                                                                                                |
| Get the app                                          | App Store / Google Play           | "Coming to the stores" sheet by decision; "Try the demo" opens the app's address.                                                                                                                                                                                                                         |
| The site itself                                      | Vercel, GitHub                    | Deploys from `Spreadmoney/cyber-x-website` main.                                                                                                                                                                                                                                                          |

Not on the website at all: Connect with Google, email, identity checks,
bills, USSD: those are the app's.

## 22 Dec: never on the screen while email carries the codes

The app's rule since 17 Dec, now the website's too: while texts are off and
Resend is on, a sign-in code goes to the account's verified email for
everyone, test numbers included, and is never shown on the screen. An
account with no email gets no code and the screen says to add one in the
app (Profile) or sign in with a passkey. `SMS_TEST_NUMBERS` now matters only
when texts are on (those numbers aren't texted; their code shows on the
screen) and in pure test mode (neither texts nor email set up).

## Turned on 17 Dec: codes by email

Add the app's `RESEND_API_KEY` and `EMAIL_FROM` to the website's Vercel
project and redeploy. Then anyone whose account has a verified email can
sign in on the website with alias and password, with no text provider and
without being a test number. Pay me safely's order code has no account
behind it, so it still needs texts (or the browser that paid).

## To turn real texts on for the website

In the website's Vercel project (Settings → Environment Variables), add the
same provider settings as the app's and redeploy:

- Sendchamp: `SENDCHAMP_API_KEY` (optional `SENDCHAMP_SENDER_NAME`,
  `SENDCHAMP_ROUTE`); or Africa's Talking: `AFRICASTALKING_API_KEY`,
  `AFRICASTALKING_USERNAME` (optional `AFRICASTALKING_SENDER_ID`); or
  Termii: `TERMII_API_KEY`, `TERMII_BASE_URL`, `TERMII_SENDER_ID`.
- Keep `SMS_TEST_NUMBERS` for numbers that should never get a real text
  (the phone tests use `+23480*`).

**One thing to know before pasting a Sendchamp key.** Sendchamp names its
keys `sendchamp_live_…`, and the website refuses to build or start with any
`*_KEY` setting whose value looks live (W0: "test keys only", meant for
payment platforms). I did not loosen that rule on my own (a safety check
also stopped the attempt): say the word and I'll let the three text
providers' keys through, since texts move no money, with a test proving
payment keys are still refused. Until then, a Sendchamp key that contains
"live" will stop the website's deployment; the quick way round for your own
sign-in is to add your number to the website's `SMS_TEST_NUMBERS`.

## Quick fix for your own sign-in today

Add your number to `SMS_TEST_NUMBERS` in the website's Vercel project
(e.g. `0801 234 5678`) and redeploy: your code then shows on the screen
under "Test mode", as it does in the app. Or sign in with your passkey.
