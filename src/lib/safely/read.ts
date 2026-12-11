import "server-only";

import { maskedNumber } from "@/lib/auth/identity";
import { CantReachError } from "@/lib/db";

import {
  SAFELY_LIVE,
  linkView,
  normaliseCode,
  orderView,
  type LinkView,
  type OrderView,
} from "./rules";
import { orderSessionHash } from "./session";
import { readLink, readOrder } from "./store";

/**
 * Reads a seller's link for the page. Anything that can't be a code of ours
 * is not a real link and is never looked up. When the database can't be
 * reached the page says so rather than calling a real link fake.
 */
export async function readLinkPage(
  code: unknown,
): Promise<{ view: LinkView; cantReach?: boolean }> {
  const normalised = normaliseCode(code);
  if (!normalised || !SAFELY_LIVE) return { view: { state: "not_real" } };
  try {
    return { view: linkView(normalised, await readLink(normalised)) };
  } catch (error) {
    if (error instanceof CantReachError) return { view: { state: "not_real" }, cantReach: true };
    throw error;
  }
}

/**
 * The order open in this browser, if it is this one. Null means the page
 * asks for the texted code.
 */
export async function readOrderPage(
  code: string,
): Promise<{ view: OrderView | null; cantReach?: boolean }> {
  const hash = await orderSessionHash();
  if (!hash) return { view: null };
  try {
    const row = await readOrder(hash);
    if (!row || row.orderCode !== code) return { view: null };
    return { view: orderView(row, maskedNumber(row.phone) ?? "your number") };
  } catch (error) {
    if (error instanceof CantReachError) return { view: null, cantReach: true };
    throw error;
  }
}
