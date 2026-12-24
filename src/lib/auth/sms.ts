import "server-only";

import { createHash } from "node:crypto";

import { getCountryPack } from "@/config/countries";
import {
  codeEmail,
  emailAnswer,
  emailRequest,
  emailSetup,
  isTestAddress,
  type EmailConfig,
  type EmailMessage,
} from "@/lib/email/rules";
import {
  codeMessage,
  isTestNumber as isProviderTestNumber,
  plainText,
  smsAnswer,
  smsRequest,
  smsSetup,
  type SmsConfig,
} from "@/lib/sms/rules";

import { readWho } from "./identity";

/**
 * Sending a code (sign-in, W2; opening an order, W6) and a notice (an
 * order's link, W6). The providers' rules are the app's, shared
 * (`lib/sms/rules`, `lib/email/rules`): the same settings in the website's
 * Vercel project turn the same providers on. The sending is the website's
 * own, because the app's sender reads its database as the server.
 *
 * Where a code goes (the app's rule, 14 and 17 Dec 2026):
 *   1. texts on (Sendchamp, Africa's Talking or Termii): by text, except a
 *      test number, whose code shows on the screen;
 *   2. texts off, email on (Resend): by email to the account's verified
 *      email, and never on the screen, test number or not; an account with
 *      no email gets none, and the screen says so;
 *   3. neither set up (test mode): on the screen for a test number only,
 *      so a stranger who knows an alias can't sign in; nowhere for anyone
 *      else.
 */

let warnedTexts = false;
let warnedEmail = false;

function texts(): SmsConfig | null {
  const setup = smsSetup(process.env);
  if (setup.problem && !warnedTexts) {
    warnedTexts = true;
    console.warn(`Texts: still in test mode. ${setup.problem}`);
  }
  return setup.config;
}

function email(): EmailConfig | null {
  const setup = emailSetup(process.env);
  if (setup.problem && !warnedEmail) {
    warnedEmail = true;
    console.warn(`Email: still in test mode. ${setup.problem}`);
  }
  return setup.config;
}

/** True while no text provider is set up: no real text is sent to anyone. */
export const textsOff = (): boolean => texts() === null;

/** True while Resend isn't set up: no real email is sent to anyone. */
export const emailOff = (): boolean => email() === null;

/**
 * The test numbers. Set in Vercel as SMS_TEST_NUMBERS: numbers written any
 * way the sign-in box accepts, with commas between. A number start followed
 * by * covers every number that begins with it ("+23480*").
 */
export interface TestNumbers {
  exact: Set<string>;
  prefixes: string[];
}

const PREFIX = /^\+\d{4,14}\*$/;

export function readTestNumbers(list: string | undefined): TestNumbers {
  const numbers: TestNumbers = { exact: new Set(), prefixes: [] };
  for (const raw of (list ?? "").split(/[,;\n]/)) {
    const entry = raw.trim().replace(/[\s().-]/g, "");
    if (!entry) continue;
    if (PREFIX.test(entry)) {
      numbers.prefixes.push(entry.slice(0, -1));
      continue;
    }
    const who = readWho(entry);
    if (who?.kind === "phone") numbers.exact.add(who.value);
  }
  return numbers;
}

export function isTestNumber(phone: string, numbers: TestNumbers): boolean {
  return numbers.exact.has(phone) || numbers.prefixes.some((start) => phone.startsWith(start));
}

const testNumber = (phone: string): boolean =>
  isTestNumber(phone, readTestNumbers(process.env.SMS_TEST_NUMBERS)) ||
  (texts() !== null && isProviderTestNumber(phone, texts()!.testNumbers, getCountryPack()));

/** One request to a provider: once more after a dropped line or a busy moment, then given up. */
async function post(
  kind: "Texts" | "Email",
  request: { url: string; headers: Record<string, string>; body: string },
  judge: (status: number, body: string) => { sent: boolean; again: boolean; why: string },
): Promise<boolean> {
  let why = "unreachable";
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const response = await fetch(request.url, {
        method: "POST",
        headers: request.headers,
        body: request.body,
        signal: AbortSignal.timeout(10_000),
      });
      const answer = judge(response.status, await response.text().catch(() => ""));
      if (answer.sent) return true;
      why = answer.why;
      if (!answer.again) break;
    } catch (error) {
      why = (error as { name?: string }).name === "TimeoutError" ? "timed out" : "unreachable";
    }
  }
  // Why, for whoever reads the server's log: never the number, the address or the words.
  console.warn(`${kind}: one was not sent (${why}).`);
  return false;
}

const sendText = (settings: SmsConfig, phone: string, text: string) =>
  post("Texts", smsRequest(settings, phone, text), (status, body) => {
    const answer = smsAnswer(settings, status, body);
    // Refused (a wrong key, the sender name, the balance): asking again won't help.
    return { ...answer, again: status >= 500 };
  });

const sendEmail = (settings: EmailConfig, to: string, message: EmailMessage, once: string) =>
  post("Email", emailRequest(settings, to, message, once), emailAnswer);

export interface CodeDelivery {
  /**
   * Where the code went: by text, by email, on the screen (a test number
   * while email doesn't carry codes), to no email (the account has none
   * while email carries codes), or nowhere (test mode, not a test number).
   */
  went: "text" | "email" | "screen" | "no_email" | "nowhere";
  /** Only ever set when no real text or email was sent: the code, for the screen. */
  showOnScreen?: string;
  /** A real text or email was tried and the provider didn't take it. */
  failed?: boolean;
}

/**
 * A code for this number. `email` is the account's verified email, when the
 * caller has one to offer (a sign-in past its password).
 */
export async function deliverCode(
  phone: string,
  code: string,
  options: { email?: string | null } = {},
): Promise<CodeDelivery> {
  const byText = texts();
  if (byText) {
    if (testNumber(phone)) return { went: "screen", showOnScreen: code };
    const sent = await sendText(byText, phone, codeMessage(code));
    return sent ? { went: "text" } : { went: "text", failed: true };
  }
  const byEmail = email();
  if (byEmail) {
    const to = options.email?.trim() ?? "";
    if (!to || isTestAddress(to, byEmail.testAddresses)) return { went: "no_email" };
    // Named after the address and the code, so asking again can't send it twice.
    const once = `code-${createHash("sha256").update(`${to}:${code}`).digest("hex").slice(0, 40)}`;
    const sent = await sendEmail(byEmail, to, codeEmail(code), once);
    return sent ? { went: "email" } : { went: "email", failed: true };
  }
  if (testNumber(phone)) return { went: "screen", showOnScreen: code };
  return { went: "nowhere" };
}

/**
 * The buyer's order link, by text, once a card payment is held (W6). Best
 * effort: the page shows the link too, so a text that doesn't go loses
 * nothing. Returns whether a real text went.
 */
export async function textOrderLink(phone: string, link: string): Promise<boolean> {
  const byText = texts();
  if (!byText || testNumber(phone)) return false;
  return sendText(
    byText,
    phone,
    plainText(
      `Your Cyber X order: ${link} . Open it to follow your order, and tap "It arrived" when it does. Cyber X never asks for a PIN or a code by text.`,
    ),
  );
}
