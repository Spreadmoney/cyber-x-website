// Copied from Codebase (src/lib/services/sms.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

import "server-only";

import { getCountryPack } from "@/config/countries";
import {
  type SmsConfig,
  codeMessage,
  isTestNumber,
  plainText,
  smsAnswer,
  smsRequest,
  smsSetup,
} from "@/lib/sms/rules";

/**
 * Sending a code, or a security notice, by text.
 *
 * Real texts go through Sendchamp, Africa's Talking or Termii once its
 * settings are in .env.local and Vercel (see docs/DEMO_INTEGRATIONS.md).
 * Until then, and always for the numbers in SMS_TEST_NUMBERS, nothing is
 * sent: the code is handed back to the screen, which shows it under a
 * "Test mode" label (M1, 14 Nov 2026).
 *
 * A code that goes by text is never handed to the screen.
 */

let warned = false;

function config(): SmsConfig | null {
  const setup = smsSetup(process.env);
  if (setup.problem && !warned) {
    warned = true;
    console.warn(`Texts: still in test mode. ${setup.problem}`);
  }
  return setup.config;
}

/** While true, no real text is sent to anyone, and test-only screens may show. */
export function smsSimulated(): boolean {
  return config() === null;
}

export interface CodeDelivery {
  /** True when no real text was sent (test mode, or a test number). The screen says so. */
  simulated: boolean;
  /** Only ever set when no real text was sent. */
  showOnScreen?: string;
  /** A real text was tried and the provider didn't take it (the server's log says why). */
  failed?: boolean;
}

/** One text through the provider: once more after a dropped line or a provider fault, then given up. */
async function send(settings: SmsConfig, phone: string, text: string): Promise<boolean> {
  const { url, headers, body } = smsRequest(settings, phone, text);
  let why = "unreachable";
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const response = await fetch(url, {
        method: "POST",
        headers,
        body,
        signal: AbortSignal.timeout(10_000),
      });
      const answer = smsAnswer(settings, response.status, await response.text().catch(() => ""));
      if (answer.sent) return true;
      why = answer.why;
      // Refused (a wrong key, the sender name, the balance): asking again won't help.
      if (response.status < 500) break;
    } catch (error) {
      why = (error as { name?: string }).name === "TimeoutError" ? "timed out" : "unreachable";
    }
  }
  // Why, for whoever reads the server's log: never the number or the words.
  console.warn(`Texts: one was not sent (${why}).`);
  return false;
}

export async function deliverSignupCode(phone: string, code: string): Promise<CodeDelivery> {
  const settings = config();
  if (!settings || isTestNumber(phone, settings.testNumbers, getCountryPack())) {
    return { simulated: true, showOnScreen: code };
  }
  const sent = await send(settings, phone, codeMessage(code));
  return sent ? { simulated: false } : { simulated: false, failed: true };
}

/** A notice by text (a security change, such as the number moving). */
export async function deliverSmsNotice(
  phone: string,
  text: string,
): Promise<{ simulated: boolean }> {
  const settings = config();
  if (!settings || isTestNumber(phone, settings.testNumbers, getCountryPack())) {
    return { simulated: true };
  }
  await send(settings, phone, plainText(text));
  return { simulated: false };
}
