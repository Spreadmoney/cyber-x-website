import { getCountryPack } from "@/config/countries";
import { formatMoney, parseMoney, type MinorUnits } from "@/lib/money";

/**
 * Check a payment (W4). Built ahead on 17 Nov 2026, switched on 28 Nov once
 * the app could send payments (M6) and keep their history (M14): a check
 * now asks the app's database, through the website's own login, and answers
 * Real or Not found. Only a finished payment whose reference AND amount
 * match is real; the real amount is never told.
 */
export const CHECKS_LIVE = true;

/** What a receipt shows: letters, digits and dashes, like DX-7741-0912. */
const REFERENCE = /^[A-Z0-9](?:[A-Z0-9-]{4,22})[A-Z0-9]$/;

/** No single payment on a receipt is larger (₦100 million). */
const LARGEST: MinorUnits = 100_000_000_00;

export const CHECK_MESSAGES = {
  reference: "Enter the reference from the receipt, like DX-7741-0912.",
  amount: "Enter the amount from the receipt, like ₦25,000.00.",
} as const;

export interface CheckInput {
  reference: string;
  amount: MinorUnits;
}

export type CheckErrors = Partial<Record<keyof CheckInput, string>>;

/** The reference as receipts print it: capitals, no spaces. */
export function normaliseReference(input: unknown): string {
  if (typeof input !== "string") return "";
  const text = input.trim().toUpperCase().replace(/\s+/g, "").slice(0, 40);
  // A Cyber X reference typed without its dashes or with spaces: DX77410912
  // and "DX 7741 0912" are DX-7741-0912 (the form receipts print).
  const bare = text.replace(/-/g, "");
  const cyberx = /^DX([0-9A-Z]{4})([0-9]{4})$/.exec(bare);
  return cyberx ? `DX-${cyberx[1]}-${cyberx[2]}` : text;
}

/** Reads the two fields, or says what to fix in each. */
export function readCheck(
  reference: unknown,
  amount: unknown,
): { ok: true; input: CheckInput } | { ok: false; errors: CheckErrors } {
  const errors: CheckErrors = {};
  const ref = normaliseReference(reference);
  if (!REFERENCE.test(ref) || !/\d/.test(ref)) errors.reference = CHECK_MESSAGES.reference;
  const currency = getCountryPack().currency;
  const minor =
    typeof amount === "string" && amount.length <= 32
      ? parseMoney(amount.replace(/\s+/g, ""), currency)
      : null;
  if (minor === null || minor <= 0 || minor > LARGEST) errors.amount = CHECK_MESSAGES.amount;
  if (errors.reference || errors.amount) return { ok: false, errors };
  return { ok: true, input: { reference: ref, amount: minor! } };
}

/** "₦25,000.00", as on the receipt. */
export function amountText(amount: MinorUnits): string {
  return formatMoney(amount, getCountryPack().currency);
}

/** What the Check a payment page shows (Figma Check a payment, Real, Not found). */
export type CheckState =
  | { step: "form"; errors?: CheckErrors; reference?: string; amount?: string; notice?: string }
  /** Kept for the preview of the state shown before payments were live. */
  | { step: "not_live"; reference: string; amount: string }
  | { step: "not_found"; reference: string; amount: string }
  /** Too many checks from this visitor (W4.3): checks pause for a while. */
  | { step: "paused"; reference: string; amount: string; until: string }
  | {
      step: "real";
      reference: string;
      amount: string;
      /** First name and initial only, never a full name or account number. */
      from: string;
      to: string;
      paidAt: string;
    };

export const CHECK_NOTICES = {
  bot: "That was quick. Please check the two fields and try again.",
  stale: "This page had been open a while. Please try again.",
  cantReach: "We can’t reach Cyber X right now. Please try again in a moment.",
} as const;

/** "Someone on Cyber X" when an account has no name to show. */
export const shownName = (name: string | null): string => name ?? "Someone on Cyber X";

/**
 * The Figma examples, for reviewing the states before the app can send
 * payments. Shown only where PAGE_PREVIEWS=on (never on the live site): a
 * "real" result anyone could open would be a gift to fake-receipt scams.
 */
export const PREVIEWS: Record<"real" | "not_found" | "not_live" | "paused", CheckState> = {
  real: {
    step: "real",
    reference: "DX-7741-0912",
    amount: "₦25,000.00",
    from: "Maryam B.",
    to: "Ayora O.",
    paidAt: "15 Nov 2026, 08:12",
  },
  not_found: { step: "not_found", reference: "DX-7741-0921", amount: "₦25,000.00" },
  not_live: { step: "not_live", reference: "DX-7741-0912", amount: "₦25,000.00" },
  paused: { step: "paused", reference: "DX-7741-0912", amount: "₦25,000.00", until: "at 14:52" },
};

export function previewOf(asked: unknown, previews: string | undefined): CheckState | null {
  if (previews !== "on" || typeof asked !== "string") return null;
  return Object.hasOwn(PREVIEWS, asked) ? PREVIEWS[asked as keyof typeof PREVIEWS] : null;
}
