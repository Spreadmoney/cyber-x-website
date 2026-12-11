import "server-only";

import { asWebsite } from "@/lib/db";

/**
 * Check a payment, through the web function only (W4.1). What comes back is
 * what the page may show: the amount the visitor typed (confirmed), when it
 * was paid, and first names with an initial. Never a full name, an alias, a
 * Cyber X ID, an account number or a balance.
 */

export type CheckOutcome = "real" | "not_found" | "paused";

export interface Checked {
  outcome: CheckOutcome;
  /** When checks from this visitor start again (outcome "paused"). */
  pausedUntil: Date | null;
  paidAt: Date | null;
  /** "Maryam B."; null when the account has no name on it. */
  from: string | null;
  to: string | null;
}

export async function checkInDatabase(
  visitor: Buffer,
  reference: string,
  amount: number,
): Promise<Checked> {
  const [row] = await asWebsite(
    (sql) => sql`select * from web.check_payment(${visitor}, ${reference}, ${amount})`,
  );
  const date = (value: unknown): Date | null => (value instanceof Date ? value : null);
  return {
    outcome: (row?.outcome ?? "not_found") as CheckOutcome,
    pausedUntil: date(row?.paused_until),
    paidAt: date(row?.done_at),
    from: (row?.from_name as string | null) ?? null,
    to: (row?.to_name as string | null) ?? null,
  };
}
