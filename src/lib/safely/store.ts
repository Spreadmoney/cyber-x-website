import "server-only";

import { asWebsite } from "@/lib/db";

import type { LinkRow, OrderRow } from "./rules";

/**
 * Pay me safely, through the web functions only (W6): the seller's link,
 * paying by card, and the buyer's order. The website never holds a card
 * number (only a test card's token and the last 4 digits reach here), and
 * the database keeps the limits.
 */
const date = (value: unknown): Date | null => (value instanceof Date ? value : null);
const num = (value: unknown): number | null =>
  value == null ? null : typeof value === "number" ? value : Number(value);

export async function readLink(code: string): Promise<LinkRow> {
  const [row] = await asWebsite((sql) => sql`select * from web.safe_link(${code})`);
  return {
    outcome: (row?.outcome ?? "not_real") as LinkRow["outcome"],
    reference: (row?.reference as string | null) ?? null,
    item: (row?.item as string | null) ?? null,
    price: num(row?.price),
    sendDays: num(row?.send_days),
    sellerName: (row?.seller_name as string | null) ?? null,
    sellerAlias: (row?.seller_alias as string | null) ?? null,
    verified: (row?.verified as boolean | null) ?? null,
    joinedAt: date(row?.joined_at),
    protectedSales: num(row?.protected_sales),
    reports: num(row?.reports),
  };
}

export interface Paid {
  outcome: "held" | "closed" | "invalid";
  reference: string | null;
  orderCode: string | null;
  shipBy: Date | null;
}

export async function payInDatabase(
  code: string,
  buyer: { name: string; phone: string; last4: string },
  key: string,
): Promise<Paid> {
  const [row] = await asWebsite(
    (sql) =>
      sql`select * from web.safe_pay(${code}, ${buyer.name}, ${buyer.phone}, ${buyer.last4}, ${key})`,
  );
  return {
    outcome: (row?.outcome ?? "invalid") as Paid["outcome"],
    reference: (row?.reference as string | null) ?? null,
    orderCode: (row?.order_code as string | null) ?? null,
    shipBy: date(row?.ship_by),
  };
}

export interface CodeSent {
  outcome: "sent" | "too_soon" | "paused" | "not_found";
  phone: string | null;
  resendAt: Date | null;
}

export async function askOrderCode(
  visitor: Buffer,
  orderCode: string,
  codeHash: Buffer,
): Promise<CodeSent> {
  const [row] = await asWebsite(
    (sql) => sql`select * from web.safe_order_code(${visitor}, ${orderCode}, ${codeHash})`,
  );
  return {
    outcome: (row?.outcome ?? "not_found") as CodeSent["outcome"],
    phone: (row?.phone as string | null) ?? null,
    resendAt: date(row?.resend_at),
  };
}

export type Opened = "opened" | "wrong" | "expired" | "burned" | "not_found";

export async function openInDatabase(
  orderCode: string,
  tryHash: Buffer,
  sessionHash: Buffer,
): Promise<Opened> {
  const [row] = await asWebsite(
    (sql) => sql`select web.safe_order_open(${orderCode}, ${tryHash}, ${sessionHash}) as outcome`,
  );
  return (row?.outcome ?? "not_found") as Opened;
}

/** The browser that paid has the order open at once. */
export async function sessionFromPayment(
  orderCode: string,
  key: string,
  sessionHash: Buffer,
): Promise<boolean> {
  const [row] = await asWebsite(
    (sql) => sql`select web.safe_order_session(${orderCode}, ${key}, ${sessionHash}) as ok`,
  );
  return row?.ok === true;
}

export async function readOrder(sessionHash: Buffer): Promise<OrderRow | null> {
  const [row] = await asWebsite((sql) => sql`select * from web.safe_order(${sessionHash})`);
  if (!row) return null;
  return {
    orderCode: row.order_code as string,
    reference: row.reference as string,
    item: row.item as string,
    price: num(row.price) ?? 0,
    buyerName: row.buyer_name as string,
    phone: row.phone as string,
    cardLast4: row.card_last4 as string,
    sellerName: (row.seller_name as string | null) ?? null,
    sellerAlias: (row.seller_alias as string | null) ?? null,
    status: row.status as OrderRow["status"],
    settled: (row.settled as string | null) ?? null,
    paidAt: date(row.paid_at),
    shipBy: date(row.ship_by),
    sentAt: date(row.sent_at),
    sentHow: (row.sent_how as string | null) ?? null,
    confirmBy: date(row.confirm_by),
  };
}

export type Acted = "returned" | "released" | "reported" | "not_allowed" | "not_found";

export async function actInDatabase(
  sessionHash: Buffer,
  what: "cancel" | "confirm" | "problem",
  problem: string | null,
  words: string | null,
): Promise<Acted> {
  const [row] = await asWebsite(
    (sql) =>
      sql`select web.safe_order_act(${sessionHash}, ${what}, ${problem}, ${words}) as outcome`,
  );
  return (row?.outcome ?? "not_found") as Acted;
}
