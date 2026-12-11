import "server-only";

import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";

/**
 * A quiet bot check for public forms (W4.3, later W7.3). No puzzle for
 * people; two things a script rarely gets right:
 *
 * 1. A honeypot: a field people never see (hidden from sight and from screen
 *    readers, outside the Tab order). A form that fills it is a script.
 * 2. Time: the form carries a signed stamp of when it was served. One sent
 *    back inside two seconds was not read by a person; one older than an
 *    hour is stale and gets a fresh form.
 *
 * The stamp is signed with BOT_CHECK_SECRET or, where that isn't set, a
 * secret derived from the database address, so every server behind the
 * website signs the same way and nothing is kept in memory.
 */

import { HONEYPOT_FIELD, ONCE_FIELD, STAMP_FIELD } from "./fields";

export { HONEYPOT_FIELD, ONCE_FIELD, STAMP_FIELD };

/** Fastest a person can read the form and type two fields. */
export const MIN_SECONDS = 2;
/** After this the form is treated as stale. */
export const MAX_SECONDS = 60 * 60;

export type BotVerdict = "person" | "bot" | "stale";

function secretFrom(env: Readonly<Record<string, string | undefined>>): string | null {
  const given = env.BOT_CHECK_SECRET?.trim();
  if (given) return given;
  const database = env.DATABASE_URL?.trim();
  return database ? `derived:${database}` : null;
}

const sign = (secret: string, issued: number) =>
  createHmac("sha256", secret).update(`cyberx-form:${issued}`).digest("base64url");

/** The stamp to put in the form, or "" when no secret is set (the check then passes everyone). */
export function makeStamp(
  env: Readonly<Record<string, string | undefined>> = process.env,
  now: number = Date.now(),
): string {
  const secret = secretFrom(env);
  if (!secret) return "";
  const issued = Math.floor(now / 1000);
  return `${issued}.${sign(secret, issued)}`;
}

/** Reads the honeypot and the stamp from a submitted form. */
export function botVerdict(
  form: FormData,
  env: Readonly<Record<string, string | undefined>> = process.env,
  now: number = Date.now(),
): BotVerdict {
  const honey = form.get(HONEYPOT_FIELD);
  if (typeof honey !== "string" || honey !== "") return "bot";
  const secret = secretFrom(env);
  if (!secret) return "person";
  const stamp = form.get(STAMP_FIELD);
  if (typeof stamp !== "string" || stamp.length > 120) return "stale";
  const dot = stamp.indexOf(".");
  if (dot <= 0) return "stale";
  const issued = Number(stamp.slice(0, dot));
  const given = stamp.slice(dot + 1);
  if (!Number.isInteger(issued) || issued <= 0) return "stale";
  const expected = sign(secret, issued);
  if (
    given.length !== expected.length ||
    !timingSafeEqual(Buffer.from(given), Buffer.from(expected))
  )
    return "stale";
  const age = now / 1000 - issued;
  if (age > MAX_SECONDS || age < -60) return "stale";
  if (age < MIN_SECONDS) return "bot";
  return "person";
}

/**
 * A token for one serving of a form (W7). Sent back with the form, it makes
 * a form sent twice (a double tap, a retried request) one message with one
 * reference rather than two.
 */
export const makeOnce = (): string => randomBytes(16).toString("hex");

/** The token as it came back, or null when missing or not one of ours. */
export function readOnce(form: FormData): string | null {
  const once = form.get(ONCE_FIELD);
  return typeof once === "string" && /^[0-9a-f]{32}$/.test(once) ? once : null;
}
