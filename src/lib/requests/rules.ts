/**
 * Payment request links (W5). Built ahead on 17 Nov 2026; switched on 28 Nov
 * 2026 with the app's M7.
 *
 * What the app shares is a payment code (RCV 2): "Pay me" with a QR and a
 * link, /c/CX-7K2B-1509. Opened by someone without the app, the website
 * shows who is asking and whether the code is still open, never the amount
 * or what it's for: links get forwarded. The app shows the rest once it
 * knows who is signed in.
 *
 * The website answers at /r/<code> (the design's address) and at /c/<code>
 * (the address the app prints), with or without the dashes.
 */
export const REQUESTS_LIVE = true;

/** A code as receipts and QR codes print it: CX-7K2B-1509. */
const CODE = /^CX-[0-9A-Z]{4}-[0-9]{4}$/;

/**
 * The code as the database stores it, or null when what was opened can't
 * be a code of ours (then it isn't a real link, and nothing is looked up).
 */
export function normaliseCode(input: unknown): string | null {
  if (typeof input !== "string" || input.length > 40) return null;
  const bare = input
    .trim()
    .toUpperCase()
    .replace(/[\s-]+/g, "");
  const parts = /^CX([0-9A-Z]{4})([0-9]{4})$/.exec(bare);
  if (!parts) return null;
  const code = `CX-${parts[1]}-${parts[2]}`;
  return CODE.test(code) ? code : null;
}

export const isRequestCode = (code: unknown): code is string => normaliseCode(code) !== null;

export interface Requester {
  name: string;
  alias: string;
}

export type RequestView =
  | {
      state: "open" | "paid" | "expired" | "cancelled";
      code: string;
      from: Requester;
      /** Who a request was addressed to, when it was (a code is for anyone). */
      sentTo?: string;
    }
  | { state: "not_real" };

/** First name, for "Chidi sent you a request." */
export const firstName = (name: string): string => name.trim().split(/\s+/)[0] ?? name;

/** "CE" for Chidi Eze. */
export function initials(name: string): string {
  const words = name.trim().split(/\s+/).filter(Boolean);
  const first = words[0]?.[0] ?? "";
  const last = words.length > 1 ? (words.at(-1)?.[0] ?? "") : "";
  return (first + last).toUpperCase();
}

/** "Someone on Cyber X" where an account has no name on it. */
export const shownName = (name: string | null): string => name ?? "Someone on Cyber X";

/**
 * Where "Open in the Cyber X app" goes: the app's own code link, which opens
 * the code's card once the person is signed in (M7, /c/{reference}).
 */
export const appRequestUrl = (appUrl: string, code: string): string =>
  `${appUrl}/c/${encodeURIComponent(code)}`;

const EXAMPLE = {
  code: "CX-7K2B-1509",
  from: { name: "Chidi Eze", alias: "chidi.eze" },
};

/** The Figma examples, shown only where PAGE_PREVIEWS=on (never on the live site). */
export const REQUEST_PREVIEWS: Record<RequestView["state"], RequestView> = {
  open: { state: "open", ...EXAMPLE, sentTo: "ayora" },
  paid: { state: "paid", ...EXAMPLE, sentTo: "ayora" },
  expired: { state: "expired", ...EXAMPLE },
  cancelled: { state: "cancelled", ...EXAMPLE },
  not_real: { state: "not_real" },
};

export function requestPreview(asked: unknown, previews: string | undefined): RequestView | null {
  if (previews !== "on" || typeof asked !== "string") return null;
  return Object.hasOwn(REQUEST_PREVIEWS, asked)
    ? REQUEST_PREVIEWS[asked as RequestView["state"]]
    : null;
}

/** What the database says about a code (lib/requests/store). */
export interface CodeLink {
  outcome: "open" | "paid" | "expired" | "cancelled" | "not_real";
  ownerName: string | null;
  ownerAlias: string | null;
}

/** Turns the database's answer into what the page shows. */
export function viewOf(code: string, link: CodeLink): RequestView {
  if (link.outcome === "not_real" || !link.ownerAlias) return { state: "not_real" };
  return {
    state: link.outcome,
    code,
    from: { name: shownName(link.ownerName), alias: link.ownerAlias },
  };
}
