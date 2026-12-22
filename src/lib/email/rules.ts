// Copied from Codebase (src/lib/email/rules.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

/**
 * Email (the link that confirms an address, and security notices): the
 * rules, with no network.
 *
 * Real email goes through Resend (Ayora's choice, 11 Dec 2026), from an
 * address on a domain she owns and has verified there. Until RESEND_API_KEY
 * and EMAIL_FROM are in .env.local and Vercel, nothing is sent and the link
 * shows on the screen under "Test mode", as before. This file knows
 * Resend's request; nothing else does.
 */

export interface EmailConfig {
  /** Resend's API key ("re_…"). */
  apiKey: string;
  /** "Cyber X <no-reply@mail.example.com>": the name and address people see. */
  from: string;
  /** Addresses that never get a real email: their link shows on the screen. */
  testAddresses: readonly string[];
}

export type EmailSetup =
  | { config: EmailConfig; problem: null }
  /** Not set up (test mode), and why if it was half set up. */
  | { config: null; problem: string | null };

type Env = Record<string, string | undefined>;

const ADDRESS = /^[^@\s<>"]+@[^@\s<>"]+\.[^@\s<>"]+$/;
/** The name beside the address when EMAIL_FROM gives an address alone. */
export const FROM_NAME = "Cyber X";

/** "Name <a@b.c>" or "a@b.c" as Resend wants it, or null if it's neither. */
export function fromLine(value: string): string | null {
  const typed = value.trim();
  if (ADDRESS.test(typed)) return `${FROM_NAME} <${typed}>`;
  const named = /^([^<>"]{1,60}?)\s*<([^<>\s]+)>$/.exec(typed);
  if (named && ADDRESS.test(named[2]!)) return `${named[1]!.trim()} <${named[2]}>`;
  return null;
}

/** What .env.local and Vercel say about email: ready, off, or half done. */
export function emailSetup(env: Env): EmailSetup {
  const apiKey = env.RESEND_API_KEY?.trim() ?? "";
  const typed = env.EMAIL_FROM?.trim() ?? "";
  if (!apiKey && !typed) return { config: null, problem: null };
  if (!apiKey) return { config: null, problem: "EMAIL_FROM is set but RESEND_API_KEY is not." };
  if (!apiKey.startsWith("re_")) {
    return { config: null, problem: 'RESEND_API_KEY should start with "re_".' };
  }
  if (!typed) return { config: null, problem: "RESEND_API_KEY is set but EMAIL_FROM is not." };
  const from = fromLine(typed);
  if (!from) {
    return {
      config: null,
      problem: "EMAIL_FROM should be an address, like no-reply@mail.example.com.",
    };
  }
  const testAddresses = (env.EMAIL_TEST_ADDRESSES ?? "")
    .split(",")
    .map((one) => one.trim().toLowerCase())
    .filter((one) => ADDRESS.test(one));
  return { config: { apiKey, from, testAddresses }, problem: null };
}

// Names kept for examples and tests (RFC 2606, RFC 6761): no inbox is there,
// and email sent to them only bounces, which counts against the sender.
const NOBODY_HOME = /(?:^|\.)(?:example\.(?:com|org|net)|example|test|invalid|localhost)$/;

/** An address that must never get a real email: made up, or one of the team's own. */
export function isTestAddress(email: string, testAddresses: readonly string[]): boolean {
  const address = email.trim().toLowerCase();
  const domain = address.slice(address.lastIndexOf("@") + 1);
  return NOBODY_HOME.test(domain) || testAddresses.includes(address);
}

export interface EmailMessage {
  subject: string;
  text: string;
  html: string;
}

const escape = (words: string) =>
  words.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Said under every email: prevention, not a promise (rule 8). */
export const EMAIL_FOOTER =
  "Cyber X never asks for your Payment PIN, a code or a password by email.";

function page(paragraphs: string[], button?: { words: string; link: string }): string {
  const p = (words: string, style = "") =>
    `<p style="margin:0 0 16px;font-size:16px;line-height:24px;color:#0A1338;${style}">${words}</p>`;
  return [
    '<div style="font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,Helvetica,Arial,sans-serif;max-width:480px;margin:0 auto;padding:24px 20px;">',
    p("<strong>Cyber X</strong>", "font-size:20px;"),
    ...paragraphs.map((words) => p(escape(words))),
    ...(button
      ? [
          `<p style="margin:0 0 16px;"><a href="${escape(button.link)}" style="display:inline-block;padding:12px 20px;border-radius:12px;background:#0A5CFF;color:#ffffff;font-size:16px;font-weight:600;text-decoration:none;">${escape(button.words)}</a></p>`,
          p(
            `Or open this link: <a href="${escape(button.link)}" style="color:#0A5CFF;word-break:break-all;">${escape(button.link)}</a>`,
            "font-size:14px;line-height:20px;",
          ),
        ]
      : []),
    p(escape(EMAIL_FOOTER), "font-size:13px;line-height:18px;color:#5B6270;margin-top:24px;"),
    "</div>",
  ].join("");
}

/** PRF 1.06: the link that confirms a new address. It works once, on the phone that asked. */
export function linkEmail(link: string): EmailMessage {
  const lines = [
    "Confirm this is your email address for Cyber X.",
    "Open the link on the phone where you’re signed in to Cyber X. It works once.",
    "If you didn’t ask for this, ignore this email: nothing changes.",
  ];
  return {
    subject: "Confirm your email for Cyber X",
    text: [lines[0], link, lines[1], lines[2], EMAIL_FOOTER].join("\n\n"),
    html: page(lines, { words: "Confirm my email", link }),
  };
}

/**
 * A code, while texts aren't on (Ayora, 14 Dec 2026). The same words a text
 * carries, and why it came by email. The subject doesn't carry the code:
 * subjects show on a locked screen.
 */
export function codeEmail(code: string): EmailMessage {
  const lines = [
    `Your Cyber X code is ${code}.`,
    "Never share it. Cyber X will never call or message you to ask for it.",
    "Texts aren’t on yet, so your codes come to this email for now.",
  ];
  return {
    subject: "Your Cyber X code",
    text: [...lines, EMAIL_FOOTER].join("\n\n"),
    html: page(lines).replace(
      escape(lines[0]!),
      `Your Cyber X code is <strong style="font-size:22px;letter-spacing:2px;">${escape(code)}</strong>.`,
    ),
  };
}

/** Something to tap under a notice: its words, and where it opens. */
export interface EmailButton {
  words: string;
  link: string;
}

/**
 * A notice (a security change, or an alert chosen in Notifications). With no
 * subject given, it's the notice's first sentence. A notice that tells the
 * person to do something can carry the button that does it (Ayora, 14 Dec
 * 2026: "Freeze your account now" gave nothing to tap).
 */
export function noticeEmail(text: string, subject?: string, button?: EmailButton): EmailMessage {
  const words = text.replace(/\s+/g, " ").trim();
  const first = /^(.*?[.!?])(?:\s|$)/.exec(words)?.[1] ?? words;
  const title = (subject ?? first).replace(/\s+/g, " ").trim().replace(/\.$/, "").slice(0, 120);
  return {
    subject: title || FROM_NAME,
    text: [words, ...(button ? [`${button.words}: ${button.link}`] : []), EMAIL_FOOTER].join(
      "\n\n",
    ),
    html: page([words], button),
  };
}

export const RESEND_URL = "https://api.resend.com/emails";

/**
 * The request Resend wants for one email. `once` names this email: asked
 * again with the same name within a day, Resend sends it once.
 */
export function emailRequest(
  config: EmailConfig,
  to: string,
  message: EmailMessage,
  once: string,
): { url: string; headers: Record<string, string>; body: string } {
  return {
    url: RESEND_URL,
    headers: {
      Authorization: `Bearer ${config.apiKey}`,
      "Content-Type": "application/json",
      "Idempotency-Key": once.slice(0, 256),
    },
    body: JSON.stringify({
      from: config.from,
      to: [to.trim()],
      subject: message.subject,
      text: message.text,
      html: message.html,
    }),
  };
}

/**
 * What Resend answered. Sent is a 2xx with the email's id. Worth asking
 * again: too many requests at once, or a fault on Resend's side. `why` is
 * for the server's log: a status and Resend's own short words, never the
 * key or an address.
 */
export function emailAnswer(
  status: number,
  body: string,
): { sent: boolean; again: boolean; why: string } {
  type Said = { id?: unknown; name?: unknown; message?: unknown } | null;
  const said = ((): Said => {
    try {
      return JSON.parse(body) as Said;
    } catch {
      return null;
    }
  })();
  const sent = status >= 200 && status < 300 && typeof said?.id === "string" && said.id !== "";
  const words = [said?.name, said?.message]
    .filter((one): one is string => typeof one === "string" && one.trim() !== "")
    .join(": ")
    .replace(/[^\s@<>]+@[^\s@<>]+/g, "[address]")
    .replace(/\bre_[A-Za-z0-9_]+/g, "[key]")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 160);
  return {
    sent,
    again: !sent && (status === 429 || status >= 500),
    why: words ? `status ${status}: ${words}` : `status ${status}`,
  };
}
