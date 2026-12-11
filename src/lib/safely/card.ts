/**
 * The card step of Pay by card (W6), standing in for the payment partner's
 * page until one is connected (decision 3, 24 Nov 2026: simulated, labelled
 * Test). As a partner's page would, the browser turns the card into a token
 * and keeps the number: only the token and the last 4 digits reach Cyber X.
 *
 * Only test cards work. A real card number is refused here and never sent
 * anywhere. The app keeps its own list (Codebase, `src/lib/bank/rules.ts`);
 * this one is the website's until the two are made one shared file.
 */
export type TestOutcome = "ok" | "decline";

export const TEST_CARDS: readonly { number: string; outcome: TestOutcome; label: string }[] = [
  { number: "4111111111111111", outcome: "ok", label: "pays" },
  { number: "4000000000000002", outcome: "decline", label: "is declined" },
];

export const digitsOnly = (value: string): string => value.replace(/\D/g, "");

/** "4111 1111 1111 1111" */
export function formatCardNumber(value: string): string {
  return (
    digitsOnly(value)
      .slice(0, 19)
      .match(/.{1,4}/g)
      ?.join(" ") ?? ""
  );
}

/** "MM/YY", while typing. */
export function formatExpiry(value: string): string {
  const digits = digitsOnly(value).slice(0, 4);
  return digits.length > 2 ? `${digits.slice(0, 2)}/${digits.slice(2)}` : digits;
}

export type Brand = "visa" | "mastercard" | "verve" | "unknown";

export function cardBrand(digits: string): Brand {
  if (/^4/.test(digits)) return "visa";
  if (/^(5[1-5]|2[2-7])/.test(digits)) return "mastercard";
  if (/^(506[01]|507[89]|6500)/.test(digits)) return "verve";
  return "unknown";
}

/** Luhn: every real card number passes it; a typo rarely does. */
export function luhnOk(digits: string): boolean {
  let sum = 0;
  let double = false;
  for (let i = digits.length - 1; i >= 0; i--) {
    let n = Number(digits[i]);
    if (double) {
      n *= 2;
      if (n > 9) n -= 9;
    }
    sum += n;
    double = !double;
  }
  return digits.length > 0 && sum % 10 === 0;
}

/** What's wrong with a card number, or null. Said only once 16 digits are in. */
export function cardNumberProblem(value: string): string | null {
  const digits = digitsOnly(value);
  if (digits.length < 16) return null;
  if (digits.length > 19 || !luhnOk(digits)) return "Check the card number.";
  if (!TEST_CARDS.some((card) => card.number === digits)) {
    return "Only test cards work until our payment partner is connected. Your card wasn’t sent anywhere.";
  }
  return null;
}

/** "MM/YY" in the future, or what's wrong. */
export function expiryProblem(value: string, now: Date = new Date()): string | null {
  const parts = /^(\d{2})\/(\d{2})$/.exec(value);
  if (!parts) return "Enter the expiry as MM/YY.";
  const month = Number(parts[1]);
  const year = 2000 + Number(parts[2]);
  if (month < 1 || month > 12) return "Enter the expiry as MM/YY.";
  const thisMonth = now.getUTCFullYear() * 12 + now.getUTCMonth();
  if (year * 12 + (month - 1) < thisMonth) return "This card has expired.";
  return null;
}

export function securityCodeProblem(value: string): string | null {
  return /^\d{3,4}$/.test(value) ? null : "The 3 digits on the back of the card.";
}

/** The characters a token is made of (the app's `tok_test_…` form). */
const TOKEN_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789";

function randomToken(): string {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => TOKEN_CHARS[b % TOKEN_CHARS.length]).join("");
}

/**
 * The token for a test card, as the partner's page would make one: the
 * number stays in the browser. Null for anything that isn't a test card.
 */
export function testCardToken(value: string): string | null {
  const digits = digitsOnly(value);
  const card = TEST_CARDS.find((test) => test.number === digits);
  return card ? `tok_test_${card.outcome}_${randomToken()}` : null;
}

export const TOKEN = /^tok_test_(ok|decline)_[a-z0-9]{16}$/;

/** What the token says the partner decided. */
export function tokenOutcome(token: unknown): TestOutcome | null {
  const parts = typeof token === "string" ? TOKEN.exec(token) : null;
  return parts ? (parts[1] as TestOutcome) : null;
}
