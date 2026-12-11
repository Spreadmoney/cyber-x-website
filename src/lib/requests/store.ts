import "server-only";

import { asWebsite } from "@/lib/db";

import type { CodeLink } from "./rules";

/**
 * A payment code's link, through the web function only (W5.1): who is
 * asking and the state. The amount and the purpose are never asked for, so
 * they can't reach the page.
 */
export async function readCodeLink(code: string): Promise<CodeLink> {
  const [row] = await asWebsite((sql) => sql`select * from web.code_link(${code})`);
  return {
    outcome: (row?.outcome ?? "not_real") as CodeLink["outcome"],
    ownerName: (row?.owner_name as string | null) ?? null,
    ownerAlias: (row?.owner_alias as string | null) ?? null,
  };
}
