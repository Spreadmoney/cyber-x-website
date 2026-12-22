// Copied from Codebase (src/lib/sms/rules.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

import type { CountryPack } from "@/config/countries/types";

/**
 * Text messages (codes and security notices): the rules, with no network.
 *
 * Real texts go through a provider: Sendchamp, Africa's Talking or Termii.
 * Termii was decided on 14 Nov 2026; Africa's Talking was added on 9 Dec
 * 2026, when Termii's own site wouldn't let Ayora in; Sendchamp on 11 Dec
 * 2026, when Africa's Talking said the networks register no new sender
 * names until 11 Jan 2027: Sendchamp's documentation gives a sender name
 * every account may use at once ("Sendchamp"). Which provider serves a
 * country is the country's business (rule 7): this file knows their
 * requests, nothing else does.
 *
 * Until a provider's settings are in .env.local and Vercel, nothing is sent
 * and the code is shown on the screen under "Test mode", as before.
 */

interface Shared {
  /** Numbers that never get a real text: their code shows on the screen. */
  testNumbers: readonly string[];
}

export interface TermiiConfig extends Shared {
  provider: "termii";
  /** "https://…": each Termii account has its own, shown on its dashboard. */
  baseUrl: string;
  apiKey: string;
  /** The approved sender name people see: 3 to 11 letters or digits. */
  sender: string;
  /** "dnd" reaches numbers with Do Not Disturb on (codes must); "generic" doesn't. */
  channel: "dnd" | "generic";
}

export interface AfricasTalkingConfig extends Shared {
  provider: "africastalking";
  /** The account's username; "sandbox" is their simulator, which reaches no real phone. */
  username: string;
  apiKey: string;
  /** The approved sender name, or null to send from Africa's Talking's own. */
  sender: string | null;
}

export interface SendchampConfig extends Shared {
  provider: "sendchamp";
  /** The account's public access key. */
  apiKey: string;
  /** "Sendchamp" (theirs, usable at once) until a name of your own is approved. */
  sender: string;
  /** "dnd" reaches numbers with Do Not Disturb on (codes must); "non_dnd" doesn't. */
  route: "dnd" | "non_dnd" | "international";
}

export type SmsConfig = SendchampConfig | TermiiConfig | AfricasTalkingConfig;

export type SmsSetup =
  | { config: SmsConfig; problem: null }
  /** Not set up (test mode), and why if it was half set up. */
  | { config: null; problem: string | null };

type Env = Record<string, string | undefined>;

const SENDER = /^[A-Za-z0-9 ]{3,11}$/;

function testNumbersFrom(env: Env): string[] {
  return (env.SMS_TEST_NUMBERS ?? "")
    .split(",")
    .map((one) => one.replace(/\D/g, ""))
    .filter((digits) => digits.length >= 7);
}

/** The sender name every Sendchamp account may use without asking for one. */
export const SENDCHAMP_DEFAULT_SENDER = "Sendchamp";

function sendchampSetup(env: Env): SmsSetup {
  const apiKey = env.SENDCHAMP_API_KEY?.trim() ?? "";
  const sender = env.SENDCHAMP_SENDER_NAME?.trim() || SENDCHAMP_DEFAULT_SENDER;
  if (!SENDER.test(sender)) {
    return {
      config: null,
      problem:
        "SENDCHAMP_SENDER_NAME isn't a sender name of 3 to 11 letters or digits (leave it out to send as Sendchamp).",
    };
  }
  const asked = env.SENDCHAMP_ROUTE?.trim().toLowerCase() ?? "";
  if (asked && asked !== "dnd" && asked !== "non_dnd" && asked !== "international") {
    return {
      config: null,
      problem: "SENDCHAMP_ROUTE isn't dnd, non_dnd or international (leave it out for dnd).",
    };
  }
  return {
    config: {
      provider: "sendchamp",
      apiKey,
      sender,
      route: asked === "non_dnd" || asked === "international" ? asked : "dnd",
      testNumbers: testNumbersFrom(env),
    },
    problem: null,
  };
}

function africasTalkingSetup(env: Env): SmsSetup {
  const apiKey = env.AFRICASTALKING_API_KEY?.trim() ?? "";
  const username = env.AFRICASTALKING_USERNAME?.trim() ?? "";
  if (!/^[A-Za-z0-9_.-]{2,60}$/.test(username)) {
    return {
      config: null,
      problem:
        "AFRICASTALKING_API_KEY is set but AFRICASTALKING_USERNAME isn't your Africa's Talking username.",
    };
  }
  const sender = env.AFRICASTALKING_SENDER_ID?.trim() ?? "";
  if (sender && !SENDER.test(sender)) {
    return {
      config: null,
      problem:
        "AFRICASTALKING_SENDER_ID isn't a sender name of 3 to 11 letters or digits (leave it out to send without one).",
    };
  }
  return {
    config: {
      provider: "africastalking",
      username,
      apiKey,
      sender: sender || null,
      testNumbers: testNumbersFrom(env),
    },
    problem: null,
  };
}

function termiiSetup(env: Env): SmsSetup {
  const apiKey = env.TERMII_API_KEY?.trim() ?? "";
  const address = (env.TERMII_BASE_URL?.trim() ?? "").replace(/\/+$/, "");
  const baseUrl = /^https:\/\//.test(address) ? address : address ? `https://${address}` : "";
  let host = "";
  try {
    host = baseUrl && !/^https:\/\/http/i.test(baseUrl) ? new URL(baseUrl).host : "";
  } catch {
    host = "";
  }
  if (!host || !/^[a-z0-9.-]+\.[a-z]{2,}$/i.test(host) || new URL(baseUrl).pathname !== "/") {
    return {
      config: null,
      problem:
        "TERMII_API_KEY is set but TERMII_BASE_URL isn't your Termii address (https://…, from the dashboard).",
    };
  }
  const sender = env.TERMII_SENDER_ID?.trim() ?? "";
  if (!SENDER.test(sender)) {
    return {
      config: null,
      problem:
        "TERMII_API_KEY is set but TERMII_SENDER_ID isn't a sender name of 3 to 11 letters or digits.",
    };
  }
  const channel = env.TERMII_CHANNEL?.trim().toLowerCase() === "generic" ? "generic" : "dnd";
  return {
    config: {
      provider: "termii",
      baseUrl,
      apiKey,
      sender,
      channel,
      testNumbers: testNumbersFrom(env),
    },
    problem: null,
  };
}

/**
 * The provider's settings from the environment: Sendchamp if its key is
 * there, otherwise Africa's Talking, otherwise Termii. Everything a provider
 * needs, or nothing: with a part wrong or missing, texts stay in test mode
 * and the reason is given, so a half-finished setup is never mistaken for a
 * working one.
 */
export function smsSetup(env: Env): SmsSetup {
  if (env.SENDCHAMP_API_KEY?.trim()) return sendchampSetup(env);
  if (env.AFRICASTALKING_API_KEY?.trim()) return africasTalkingSetup(env);
  if (env.TERMII_API_KEY?.trim()) return termiiSetup(env);
  return { config: null, problem: null };
}

/** A number's own digits, however it was written: "+234 803…", "0803…", "803…". */
export function nationalDigits(phone: string, pack: Pick<CountryPack, "phone">): string {
  return phone.replace(/\D/g, "").slice(-pack.phone.nationalNumberLength);
}

/** One of the numbers that get their code on the screen instead of by text. */
export function isTestNumber(
  phone: string,
  testNumbers: readonly string[],
  pack: Pick<CountryPack, "phone">,
): boolean {
  const mine = nationalDigits(phone, pack);
  return (
    mine.length === pack.phone.nationalNumberLength &&
    testNumbers.some((one) => nationalDigits(one, pack) === mine)
  );
}

/**
 * The words of a code's text. Plain letters only: an apostrophe or a curly
 * quote makes the networks count 70 characters a page instead of 160.
 */
export function codeMessage(code: string): string {
  return `Your Cyber X code is ${code}. Never share it. Cyber X will never call or message you to ask for it.`;
}

/**
 * What a code screen is handed in place of a code when the code didn't go
 * by text (Ayora, 14 Dec 2026: until texts are on, codes go to the
 * account's verified email). The screen says where to look; it never shows
 * a code that was emailed.
 */
export const CODE_BY_EMAIL = "cx:by-email";
export const CODE_NOT_SENT = "cx:not-sent";

/** True for one of the two marks above: not a code to show. */
export function isCodeMark(value: string | null | undefined): boolean {
  return value === CODE_BY_EMAIL || value === CODE_NOT_SENT;
}

export const CODE_MARK_WORDS = {
  [CODE_BY_EMAIL]:
    "Texts aren’t on yet, so this code went to the email on this account. Check your inbox.",
  [CODE_NOT_SENT]: "We couldn’t email your code just now. Ask for a new one in a moment.",
} as const;

/** The line over a code box: where the code went (Ayora, 14 Dec 2026). */
export function codeLead(mark: string | null | undefined): string {
  if (mark === CODE_BY_EMAIL) return "We emailed a 6-digit code for";
  if (mark === CODE_NOT_SENT) return "Enter the 6-digit code for";
  return "We sent a 6-digit code to";
}

/** A notice's words, made safe for one plain text: no curly quotes, 300 characters at most. */
export function plainText(words: string): string {
  return words
    .replace(/[‘’]/g, "'")
    .replace(/[“”]/g, '"')
    .replace(/[–—]/g, "-")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 300);
}

export interface SmsRequest {
  url: string;
  headers: Record<string, string>;
  /** As it's sent: JSON for Sendchamp and Termii, a form for Africa's Talking. */
  body: string;
}

const AT_LIVE = "https://api.africastalking.com/version1/messaging";
const AT_SANDBOX = "https://api.sandbox.africastalking.com/version1/messaging";
const SENDCHAMP_SEND = "https://api.sendchamp.com/api/v1/sms/send";

/**
 * The provider's request for one text.
 *
 * Sendchamp: JSON, the key as a bearer token, the number in a list, as
 * digits with its country code and no "+".
 * Termii: JSON, the number the same way, the key in the body.
 * Africa's Talking: a form, the number with its "+", the key in a header.
 */
export function smsRequest(config: SmsConfig, phone: string, text: string): SmsRequest {
  const digits = phone.replace(/\D/g, "");
  if (config.provider === "sendchamp") {
    return {
      url: SENDCHAMP_SEND,
      headers: {
        authorization: `Bearer ${config.apiKey}`,
        accept: "application/json",
        "content-type": "application/json",
      },
      body: JSON.stringify({
        to: [digits],
        message: text,
        sender_name: config.sender,
        route: config.route,
      }),
    };
  }
  if (config.provider === "africastalking") {
    const form = new URLSearchParams({
      username: config.username,
      to: `+${digits}`,
      message: text,
    });
    if (config.sender) form.set("from", config.sender);
    return {
      url: config.username.toLowerCase() === "sandbox" ? AT_SANDBOX : AT_LIVE,
      headers: {
        apiKey: config.apiKey,
        accept: "application/json",
        "content-type": "application/x-www-form-urlencoded",
      },
      body: form.toString(),
    };
  }
  return {
    url: `${config.baseUrl}/api/sms/send`,
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      api_key: config.apiKey,
      to: digits,
      from: config.sender,
      sms: text,
      type: "plain",
      channel: config.channel,
    }),
  };
}

/** A provider's own short reason, safe for the log: no long runs of digits, 80 characters. */
function reasonFrom(said: unknown): string {
  return typeof said === "string"
    ? said
        .replace(/\d{5,}/g, "…")
        .replace(/\s+/g, " ")
        .trim()
        .slice(0, 80)
    : "";
}

/**
 * What the provider said, for the server's log: sent or not, and its own
 * short reason ("Invalid Sender Id", "InsufficientBalance",
 * "UserInBlacklist", "insufficient funds"). Never the number, the words or
 * the key. `body` is the answer as text: the providers answer in JSON when
 * they take the request; Africa's Talking answers in plain words when it
 * refuses the key, and Sendchamp's own example of a refusal isn't valid JSON.
 */
export function smsAnswer(
  config: Pick<SmsConfig, "provider">,
  status: number,
  body: string,
): { sent: boolean; why: string } {
  let parsed: unknown = null;
  try {
    parsed = JSON.parse(body);
  } catch {
    parsed = null;
  }
  const ok = status >= 200 && status < 300;
  if (config.provider === "sendchamp") {
    const said = parsed as {
      status?: unknown;
      message?: unknown;
      errors?: unknown;
      error?: unknown;
    } | null;
    // {"code":200,"status":"success","message":"processing",…} is on its way.
    const sent = ok && said?.status === "success";
    const reason =
      reasonFrom(said?.message) ||
      reasonFrom(said?.errors) ||
      reasonFrom(said?.error) ||
      (parsed ? "" : reasonFrom(/"(?:errors?|message)"\s*:\s*"([^"]*)"/.exec(body)?.[1]));
    return { sent, why: reason ? `status ${status}: ${reason}` : `status ${status}` };
  }
  if (config.provider === "africastalking") {
    const data = (parsed as { SMSMessageData?: { Message?: unknown; Recipients?: unknown } } | null)
      ?.SMSMessageData;
    const first = Array.isArray(data?.Recipients)
      ? (data.Recipients[0] as { statusCode?: unknown; status?: unknown } | undefined)
      : undefined;
    // 100 Processed, 101 Sent, 102 Queued: on its way. Anything else isn't.
    const code = Number(first?.statusCode);
    const sent = ok && (code === 100 || code === 101 || code === 102);
    const reason =
      reasonFrom(first?.status) || reasonFrom(data?.Message) || (parsed ? "" : reasonFrom(body));
    return { sent, why: reason ? `status ${status}: ${reason}` : `status ${status}` };
  }
  const reason = reasonFrom((parsed as { message?: unknown } | null)?.message);
  const sent = ok && (parsed as { code?: unknown } | null)?.code !== "error";
  return { sent, why: reason ? `status ${status}: ${reason}` : `status ${status}` };
}
