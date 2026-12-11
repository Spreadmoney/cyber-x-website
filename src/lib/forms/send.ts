import "server-only";

import { createHash } from "node:crypto";

import { getCountryPack } from "@/config/countries";
import { formatWhen } from "@/lib/auth/rules";
import { CantReachError } from "@/lib/db";

import { botVerdict, readOnce } from "./bot";
import { FORMS_LIVE, FORM_NOTICES, formatDay } from "./rules";
import { sendMessage, type OutgoingMessage } from "./store";
import { visitorFromHeaders } from "./visitor";

/**
 * What became of a form that read well (W7). Each form turns this into its
 * own state: "sent" is its Sent page; "notice" puts the form back with a
 * line above the button and everything still typed; "not_live" is the
 * "open soon" page while FORMS_LIVE is off.
 */
export type Delivery =
  | { outcome: "sent"; reference: string; resolveBy?: string }
  | { outcome: "notice"; notice: string }
  | { outcome: "not_live" };

/** One key per serving of the form, so a form sent twice is one message. */
function keyFor(form: FormData, visitor: Buffer, message: Omit<OutgoingMessage, "key">): string {
  const once = readOnce(form);
  if (once) return `once:${once}`;
  return createHash("sha256")
    .update(visitor)
    .update(`:${message.kind}:${message.name}:${message.reply}:${message.body}`)
    .digest("hex")
    .slice(0, 48);
}

/**
 * Runs the quiet bot check, then stores the message through the web
 * function, which keeps the per-visitor limit (5 in an hour, then an hour's
 * pause). Dates come back in the country's time.
 */
export async function deliver(
  form: FormData,
  message: Omit<OutgoingMessage, "key">,
): Promise<Delivery> {
  if (!FORMS_LIVE) return { outcome: "not_live" };
  const verdict = botVerdict(form);
  if (verdict !== "person") return { outcome: "notice", notice: FORM_NOTICES[verdict] };

  const visitor = await visitorFromHeaders();
  const timeZone = getCountryPack().timeZone;
  try {
    const sent = await sendMessage(visitor, { ...message, key: keyFor(form, visitor, message) });
    if (sent.outcome === "sent" && sent.reference) {
      return sent.resolveBy
        ? {
            outcome: "sent",
            reference: sent.reference,
            resolveBy: formatDay(sent.resolveBy, timeZone),
          }
        : { outcome: "sent", reference: sent.reference };
    }
    if (sent.outcome === "paused") {
      const now = new Date();
      const until = sent.pausedUntil ?? new Date(now.getTime() + 60 * 60_000);
      return { outcome: "notice", notice: FORM_NOTICES.paused(formatWhen(until, now, timeZone)) };
    }
    return { outcome: "notice", notice: FORM_NOTICES.invalid };
  } catch (error) {
    if (error instanceof CantReachError)
      return { outcome: "notice", notice: FORM_NOTICES.cantReach };
    throw error;
  }
}
