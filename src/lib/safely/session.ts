import "server-only";

import { cookies } from "next/headers";

import { cookieOptions } from "@/lib/auth/session";
import { hashSecret, isSecret, newSecret } from "@/lib/auth/secrets";

/**
 * The buyer's order, open in this browser (W6): a secret in a cookie of its
 * own, kept as a hash in the app's database for 2 hours. One order at a
 * time, as a buyer has.
 */
export const ORDER_COOKIE = "cx_web_order";
export const ORDER_LIFE = 2 * 60 * 60;

export async function orderSessionHash(): Promise<Buffer | null> {
  const secret = (await cookies()).get(ORDER_COOKIE)?.value;
  return isSecret(secret) ? hashSecret(secret) : null;
}

/** A new secret for an order about to be opened; its hash goes to the database. */
export const newOrderSession = (): { secret: string; hash: Buffer } => {
  const secret = newSecret();
  return { secret, hash: hashSecret(secret) };
};

export async function setOrderCookie(secret: string): Promise<void> {
  (await cookies()).set(ORDER_COOKIE, secret, cookieOptions(ORDER_LIFE));
}
