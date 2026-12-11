import "server-only";

import { headers } from "next/headers";

import { visitorHash } from "@/lib/auth/secrets";

/**
 * Who is at the form, as far as the website knows: a hash of the browser's
 * network address (the first one the proxy passes on). It keys the
 * per-visitor limits in the database (W4 checks, W7 messages) and is never
 * stored with anything that names a person.
 */
export async function visitorFromHeaders(): Promise<Buffer> {
  const list = await headers();
  const address =
    list.get("x-forwarded-for")?.split(",")[0]?.trim() || list.get("x-real-ip") || "local";
  return visitorHash(address);
}
