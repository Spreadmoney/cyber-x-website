import { getCountryPack } from "@/config/countries";
import { FORM_NOTICES } from "@/lib/forms/rules";
import { formatMoney } from "@/lib/money";

/**
 * Pay me safely without the app (W6). Built ahead on 17 Nov 2026; switched
 * on 28 Nov 2026 with the app's M9 and M18 (WEB 2). The website owns the
 * public pages (Ayora, 28 Nov):
 *
 *   /s/<code>, /p/<code>   the seller's link (the app prints /p/K7M2): who's
 *                          selling, what, the price, how the money is held;
 *                          Pay with the app, or Pay by card
 *   /s/<code>/card         your name and number, then the card (the partner
 *                          simulated: test cards only, labelled Test)
 *   /o/<order>             your order, opened with a 6-digit code texted to
 *                          the number that paid, or at once in the browser
 *                          that paid: cancel until it's sent, It arrived,
 *                          Something's wrong
 *
 * Only the app's database moves money (M9's rules); the website asks it
 * through the web functions and never holds a card number or a partner key.
 * SAFELY_LIVE false turns every link into "This isn't a real Cyber X link".
 */
export const SAFELY_LIVE = true;

/** A seller's link or an order's code as the app makes them: four letters. */
const CODE = /^[0-9A-Z]{4}$/;

/** The code as the database stores it, or null when it can't be one of ours. */
export function normaliseCode(input: unknown): string | null {
  if (typeof input !== "string" || input.length > 12) return null;
  const code = input.trim().toUpperCase();
  return CODE.test(code) ? code : null;
}

export interface Seller {
  name: string;
  first: string;
  alias: string | null;
  verified: boolean;
  /** "March 2026" */
  since: string;
  sales: number;
  reports: number;
}

/** The seller's link, as the page shows it. */
export type LinkView =
  | {
      state: "open";
      code: string;
      reference: string;
      item: string;
      /** In kobo. */
      price: number;
      amount: string;
      sendDays: number;
      seller: Seller;
    }
  | { state: "closed" }
  | { state: "not_real" };

/** What the database says about a link (lib/safely/store). */
export interface LinkRow {
  outcome: "open" | "closed" | "not_real";
  reference: string | null;
  item: string | null;
  price: number | null;
  sendDays: number | null;
  sellerName: string | null;
  sellerAlias: string | null;
  verified: boolean | null;
  joinedAt: Date | null;
  protectedSales: number | null;
  reports: number | null;
}

export const shownName = (name: string | null, alias: string | null): string =>
  name ?? (alias ? `@${alias}` : "A Cyber X seller");

export const firstName = (name: string): string =>
  name.startsWith("@") ? name : (name.trim().split(/\s+/)[0] ?? name);

/** "March 2026" */
export const monthYear = (when: Date, timeZone: string): string =>
  new Intl.DateTimeFormat("en-GB", { month: "long", year: "numeric", timeZone }).format(when);

/** "18 Nov" */
export const shortDay = (when: Date, timeZone: string): string =>
  new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", timeZone }).format(when);

/** "15 Nov, 10:05" */
export function shortWhen(when: Date, timeZone: string): string {
  const day = shortDay(when, timeZone);
  const time = new Intl.DateTimeFormat("en-GB", {
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
    timeZone,
  }).format(when);
  return `${day}, ${time}`;
}

/** Turns the database's answer about a link into what the page shows. */
export function linkView(code: string, row: LinkRow): LinkView {
  if (row.outcome === "not_real") return { state: "not_real" };
  if (row.outcome === "closed" || !row.reference || !row.item || row.price == null)
    return { state: "closed" };
  const pack = getCountryPack();
  const name = shownName(row.sellerName, row.sellerAlias);
  return {
    state: "open",
    code,
    reference: row.reference,
    item: row.item,
    price: row.price,
    amount: formatMoney(row.price, pack.currency),
    sendDays: row.sendDays ?? 1,
    seller: {
      name,
      first: firstName(name),
      alias: row.sellerAlias,
      verified: row.verified ?? false,
      since: row.joinedAt ? monthYear(row.joinedAt, pack.timeZone) : "this year",
      sales: row.protectedSales ?? 0,
      reports: row.reports ?? 0,
    },
  };
}

/** "within 3 days" / "within a day" */
export const dayWords = (days: number): string =>
  days === 1 ? "within a day" : `within ${days} days`;

/** What the database says about an order (lib/safely/store). */
export interface OrderRow {
  orderCode: string;
  reference: string;
  item: string;
  price: number;
  buyerName: string;
  phone: string;
  cardLast4: string;
  sellerName: string | null;
  sellerAlias: string | null;
  status: "paid" | "sent" | "problem" | "released" | "returned";
  settled: string | null;
  paidAt: Date | null;
  shipBy: Date | null;
  sentAt: Date | null;
  sentHow: string | null;
  confirmBy: Date | null;
}

/** The buyer's order, as the page shows it. */
export interface OrderView {
  code: string;
  reference: string;
  item: string;
  amount: string;
  buyerFirst: string;
  /** "+234 812 •••• 789" */
  maskedPhone: string;
  cardLast4: string;
  seller: { name: string; first: string; alias: string | null };
  status: OrderRow["status"];
  /** Why it was returned: the buyer cancelled, or it wasn't sent in time. */
  settled: string | null;
  paidAt: string;
  shipBy: string;
  sentAt: string | null;
  sentHow: string | null;
  confirmBy: string | null;
}

export function orderView(row: OrderRow, maskedPhone: string): OrderView {
  const pack = getCountryPack();
  const tz = pack.timeZone;
  const name = shownName(row.sellerName, row.sellerAlias);
  return {
    code: row.orderCode,
    reference: row.reference,
    item: row.item,
    amount: formatMoney(row.price, pack.currency),
    buyerFirst: firstName(row.buyerName),
    maskedPhone,
    cardLast4: row.cardLast4,
    seller: { name, first: firstName(name), alias: row.sellerAlias },
    status: row.status,
    settled: row.settled,
    paidAt: row.paidAt ? shortWhen(row.paidAt, tz) : "Paid",
    shipBy: row.shipBy ? shortDay(row.shipBy, tz) : "the send-by day",
    sentAt: row.sentAt ? shortWhen(row.sentAt, tz) : null,
    sentHow: row.sentHow,
    confirmBy: row.confirmBy ? shortDay(row.confirmBy, tz) : null,
  };
}

/** Something's wrong (Figma What's wrong?): the choices, as the app stores them. */
export const PROBLEMS = [
  ["not_arrived", "It didn’t arrive"],
  ["not_as_ordered", "Wrong item"],
  ["damaged", "Damaged"],
  ["part_only", "Only part of it"],
  ["other", "Something else"],
] as const;

export type Problem = (typeof PROBLEMS)[number][0];

export const isProblem = (value: unknown): value is Problem =>
  PROBLEMS.some(([code]) => code === value);

/** The texted code: six digits, as typed. */
export const readDigits = (value: unknown): string | null =>
  typeof value === "string" && /^\d{6}$/.test(value.trim()) ? value.trim() : null;

/** Where the pages live. */
export const linkPath = (code: string) => `/s/${encodeURIComponent(code)}`;
export const cardPath = (code: string) => `/s/${encodeURIComponent(code)}/card`;
export const orderPath = (code: string, query?: string) =>
  `/o/${encodeURIComponent(code)}${query ? `?${query}` : ""}`;
/** The app's own page for the link, which asks the person to sign in first. */
export const appLinkUrl = (appUrl: string, code: string) =>
  `${appUrl}/p/${encodeURIComponent(code)}`;

export const PAY_PROBLEMS = {
  name: "Enter your name, as the seller should know you.",
  phone: "Enter a phone number we can text.",
  card: "Only test cards work until our payment partner is connected. Your card wasn’t sent anywhere.",
  declined: "Your bank declined this card. Nothing was charged.",
  closed: "This link isn’t taking payments any more. Nothing was charged.",
  cantReach: FORM_NOTICES.cantReach,
  bot: FORM_NOTICES.bot,
  stale: FORM_NOTICES.stale,
} as const;

/** Open your order (Figma Open your order), a step at a time. */
export type OpenState = {
  step: "ask" | "enter";
  /** "+234 812 •••• 789", once a code has been texted. */
  masked?: string;
  /** Test mode only, and only for test numbers: the code, shown on the screen. */
  testCode?: string;
  /** When another code can be asked for (ms since the epoch). */
  resendAt?: number;
  notice?: string;
};

export const OPEN_NOTICES = {
  notFound: "We can’t find an order for this link. Check the link in your text message.",
  tooSoon: "We texted a code a moment ago. You can ask for another in a little while.",
  paused: (until: string) => `Too many codes asked for from this connection. Try again ${until}.`,
  digits: "Enter the 6 digits from the text message.",
  wrong: "That code isn’t right. Check the text message and try again.",
  expired: "That code has expired. Ask for a new one.",
  burned: "Too many wrong tries. Ask for a new code.",
  textFailed: "We couldn’t send the text just now. Ask for a new code in a moment.",
  noTexts:
    "Texts aren’t on yet, so no code can reach this number. Open your order in the browser you paid with.",
  cantReach: FORM_NOTICES.cantReach,
} as const;

/** Which screen an order's page shows, from its state and the address. */
export type OrderScreen =
  | "held"
  | "waiting"
  | "cancel"
  | "cancelled"
  | "sent"
  | "did_it_arrive"
  | "paid"
  | "whats_wrong"
  | "report_received";

export function screenFor(
  view: OrderView,
  query: { paid?: string; step?: string; done?: string },
): OrderScreen {
  if (query.done === "returned" || view.status === "returned") return "cancelled";
  if (query.done === "released" || view.status === "released") return "paid";
  if (query.done === "reported" || view.status === "problem") return "report_received";
  if (view.status === "paid") {
    if (query.paid === "1") return "held";
    return query.step === "cancel" ? "cancel" : "waiting";
  }
  if (query.step === "arrived") return "did_it_arrive";
  if (query.step === "problem") return "whats_wrong";
  return "sent";
}
