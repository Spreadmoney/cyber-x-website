import "server-only";

import { asWebsite } from "@/lib/db";

/**
 * Stores one message from a website form, through the web function only
 * (W7: `web.message_send`). The database keeps the message for the team's
 * Admin (M19), the per-visitor limit (5 in an hour) and the reference the
 * person keeps. The website never reads messages back.
 */

export type MessageKind = "scam_report" | "contact" | "complaint" | "careers";

export interface OutgoingMessage {
  kind: MessageKind;
  /** The person, as they gave themselves; "" where the form has no such field. */
  name: string;
  reply: string;
  /** Their alias or Cyber X ID, if they typed one. */
  who: string;
  body: string;
  /** The form's other fields (a report's kind and day, a topic, a reference, a link). */
  details: Record<string, string>;
  /** The same key twice is the same message (a form sent again). */
  key: string;
}

export type SendOutcome = "sent" | "paused" | "invalid";

export interface Sent {
  outcome: SendOutcome;
  /** SCM-7Q4M-2811, CT-…, CMP-… or CR-… (outcome "sent"). */
  reference: string | null;
  /** A complaint: the day the team aims to resolve it by. */
  resolveBy: Date | null;
  /** When messages from this visitor are taken again (outcome "paused"). */
  pausedUntil: Date | null;
}

export async function sendMessage(visitor: Buffer, message: OutgoingMessage): Promise<Sent> {
  const [row] = await asWebsite(
    (sql) =>
      sql`select * from web.message_send(
        ${visitor}, ${message.kind}, ${message.name || null}, ${message.reply || null},
        ${message.who || null}, ${message.body}, ${sql.json(message.details)}, ${message.key}
      )`,
  );
  const date = (value: unknown): Date | null => (value instanceof Date ? value : null);
  return {
    outcome: (row?.outcome ?? "invalid") as SendOutcome,
    reference: (row?.reference as string | null) ?? null,
    resolveBy: date(row?.resolve_by),
    pausedUntil: date(row?.paused_until),
  };
}
