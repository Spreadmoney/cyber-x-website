import "server-only";

import { CantReachError } from "@/lib/db";

import { normaliseCode, viewOf, type RequestView } from "./rules";
import { readCodeLink } from "./store";

/**
 * Reads a link for the page. Anything that can't be a code of ours is not
 * a real link, and is never looked up. When the database can't be reached
 * the page says so rather than calling a real link fake.
 */
export async function readRequest(
  code: unknown,
): Promise<{ view: RequestView; cantReach?: boolean }> {
  const normalised = normaliseCode(code);
  if (!normalised) return { view: { state: "not_real" } };
  try {
    return { view: viewOf(normalised, await readCodeLink(normalised)) };
  } catch (error) {
    if (error instanceof CantReachError) return { view: { state: "not_real" }, cantReach: true };
    throw error;
  }
}
