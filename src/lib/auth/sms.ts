import "server-only";

import { deliverSignupCode, deliverSmsNotice, smsSimulated } from "@/lib/services/sms";
import { plainText } from "@/lib/sms/rules";

import { readWho } from "./identity";

/**
 * Texting a code (sign-in, W2; opening an order, W6) and a notice (an
 * order's link, W6). The sending is the app's (`lib/services/sms`, shared):
 * real texts go through Sendchamp, Africa's Talking or Termii once that
 * provider's settings are in the website's Vercel project and .env.local,
 * the same names as the app's (see docs/DEMO_INTEGRATIONS.md there).
 *
 * Until then nothing is sent, and a code shows on the screen only for the
 * test numbers below, so a stranger who knows someone's alias or number
 * can't sign in as them (Ayora, 17 Nov 2026). Those numbers keep getting
 * their code on the screen after a provider is set up, so the phone and
 * desktop tests never send a real text.
 */

/** True while no provider is set up: no real text is sent to anyone. */
export const textsOff = (): boolean => smsSimulated();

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

export interface CodeDelivery {
  /** No real text went: texts are off, or this is a test number. */
  simulated: boolean;
  /** Only ever set when no real text was sent: the code, for the screen. */
  showOnScreen?: string;
  /** A real text was tried and the provider didn't take it (the server's log says why). */
  failed?: boolean;
}

export async function deliverCode(phone: string, code: string): Promise<CodeDelivery> {
  if (isTestNumber(phone, readTestNumbers(process.env.SMS_TEST_NUMBERS)))
    return { simulated: true, showOnScreen: code };
  if (smsSimulated()) return { simulated: true };
  const sent = await deliverSignupCode(phone, code);
  return {
    simulated: sent.simulated,
    ...(sent.showOnScreen ? { showOnScreen: sent.showOnScreen } : {}),
    ...(sent.failed ? { failed: true } : {}),
  };
}

/**
 * The buyer's order link, by text, once a card payment is held (W6). Best
 * effort: the page shows the link too, so a text that doesn't go loses
 * nothing. Returns whether a real text went.
 */
export async function textOrderLink(phone: string, link: string): Promise<boolean> {
  if (smsSimulated() || isTestNumber(phone, readTestNumbers(process.env.SMS_TEST_NUMBERS)))
    return false;
  const sent = await deliverSmsNotice(
    phone,
    plainText(
      `Your Cyber X order: ${link} . Open it to follow your order, and tap "It arrived" when it does. Cyber X never asks for a PIN or a code by text.`,
    ),
  );
  return !sent.simulated;
}
