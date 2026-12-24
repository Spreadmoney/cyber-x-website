"use server";

import { redirect } from "next/navigation";

import { getCountryPack } from "@/config/countries";
import { maskedNumber, readWho } from "@/lib/auth/identity";
import { formatWhen } from "@/lib/auth/rules";
import { codeHash, newCode } from "@/lib/auth/secrets";
import { deliverCode, textOrderLink } from "@/lib/auth/sms";
import { CantReachError } from "@/lib/db";
import { botVerdict } from "@/lib/forms/bot";
import { readAddresses } from "@/lib/env/addresses";
import { visitorFromHeaders } from "@/lib/forms/visitor";

import { tokenOutcome } from "./card";
import {
  OPEN_NOTICES,
  PAY_PROBLEMS,
  SAFELY_LIVE,
  isProblem,
  normaliseCode,
  orderPath,
  readDigits,
  type OpenState,
} from "./rules";
import { newOrderSession, orderSessionHash, setOrderCookie } from "./session";
import {
  actInDatabase,
  askOrderCode,
  openInDatabase,
  payInDatabase,
  sessionFromPayment,
} from "./store";

const text = (value: FormDataEntryValue | null, longest: number): string =>
  typeof value === "string" ? value.trim().slice(0, longest) : "";

/**
 * Pay by card (W6; Figma Pay by card → Payment held). The browser sends the
 * test card's token and last 4 digits, never the number. The partner's
 * decision is the token's; a payment that goes is held by the app's
 * database, and this browser has the order open at once.
 */
export async function payByCard(form: FormData): Promise<{ problem: string }> {
  const code = normaliseCode(form.get("link"));
  const name = text(form.get("name"), 60);
  const phone = readWho(text(form.get("phone"), 40));
  const last4 = text(form.get("last4"), 4);
  const key = text(form.get("key"), 100);
  if (!code || !SAFELY_LIVE) return { problem: PAY_PROBLEMS.closed };
  if (name.length < 2) return { problem: PAY_PROBLEMS.name };
  if (phone?.kind !== "phone") return { problem: PAY_PROBLEMS.phone };
  const verdict = botVerdict(form);
  if (verdict !== "person") return { problem: PAY_PROBLEMS[verdict] };
  const decided = tokenOutcome(form.get("token"));
  if (!decided || !/^\d{4}$/.test(last4) || key.length < 8) return { problem: PAY_PROBLEMS.card };
  if (decided === "decline") return { problem: PAY_PROBLEMS.declined };

  let orderCode: string | null;
  try {
    const paid = await payInDatabase(code, { name, phone: phone.value, last4 }, key);
    if (paid.outcome !== "held" || !paid.orderCode) {
      return { problem: paid.outcome === "closed" ? PAY_PROBLEMS.closed : PAY_PROBLEMS.card };
    }
    orderCode = paid.orderCode;
    const session = newOrderSession();
    if (await sessionFromPayment(orderCode, key, session.hash))
      await setOrderCookie(session.secret);
  } catch (error) {
    if (error instanceof CantReachError) return { problem: PAY_PROBLEMS.cantReach };
    throw error;
  }
  // The order's link, by text (once a provider is set up). The page shows
  // the link too, so a text that doesn't go loses nothing.
  const texted = await textOrderLink(
    phone.value,
    `${readAddresses().websiteUrl}${orderPath(orderCode)}`,
  ).catch(() => false);
  redirect(orderPath(orderCode, texted ? "paid=1&texted=1" : "paid=1"));
}

/**
 * "Text me a code" and "Open my order": the code goes to the number that
 * paid (texts are simulated for now: for Cyber X test numbers it shows on
 * the screen), and the right one opens the order in this browser.
 */
export async function openOrder(previous: OpenState, form: FormData): Promise<OpenState> {
  const code = normaliseCode(form.get("order"));
  const wanted = form.get("do");
  if (!code || !SAFELY_LIVE) return { step: "ask", notice: OPEN_NOTICES.notFound };
  const timeZone = getCountryPack().timeZone;
  try {
    if (wanted === "text") {
      const digits = newCode();
      const sent = await askOrderCode(await visitorFromHeaders(), code, codeHash(code, digits));
      if (sent.outcome === "not_found") return { step: "ask", notice: OPEN_NOTICES.notFound };
      if (sent.outcome === "paused") {
        const now = new Date();
        const until = sent.resendAt ?? new Date(now.getTime() + 60 * 60_000);
        return { ...previous, notice: OPEN_NOTICES.paused(formatWhen(until, now, timeZone)) };
      }
      const masked = maskedNumber(sent.phone) ?? "your number";
      const resendAt = (sent.resendAt ?? new Date(Date.now() + 45_000)).getTime();
      if (sent.outcome === "too_soon") {
        return { step: "enter", masked, resendAt, notice: OPEN_NOTICES.tooSoon };
      }
      const delivery = await deliverCode(sent.phone!, digits);
      return {
        step: "enter",
        masked,
        resendAt,
        ...(delivery.showOnScreen ? { testCode: delivery.showOnScreen } : {}),
        ...(delivery.went === "nowhere" || delivery.went === "no_email"
          ? { notice: OPEN_NOTICES.noTexts }
          : {}),
        ...(delivery.failed ? { notice: OPEN_NOTICES.textFailed } : {}),
      };
    }
    const typed = readDigits(form.get("digits"));
    if (!typed) return { ...previous, step: "enter", notice: OPEN_NOTICES.digits };
    const session = newOrderSession();
    const opened = await openInDatabase(code, codeHash(code, typed), session.hash);
    if (opened === "opened") {
      await setOrderCookie(session.secret);
    } else {
      const notice =
        opened === "wrong"
          ? OPEN_NOTICES.wrong
          : opened === "burned"
            ? OPEN_NOTICES.burned
            : opened === "expired"
              ? OPEN_NOTICES.expired
              : OPEN_NOTICES.notFound;
      return { ...previous, step: opened === "not_found" ? "ask" : "enter", notice };
    }
  } catch (error) {
    if (error instanceof CantReachError) return { ...previous, notice: OPEN_NOTICES.cantReach };
    throw error;
  }
  redirect(orderPath(code));
}

/**
 * Cancel (until it's sent), It arrived, Something's wrong. Each lands on its
 * own page afterwards; a session that has gone lands on Open your order.
 */
export async function actOnOrder(form: FormData): Promise<void> {
  const code = normaliseCode(form.get("order"));
  const what = form.get("what");
  if (!code || (what !== "cancel" && what !== "confirm" && what !== "problem")) return;
  const hash = await orderSessionHash();
  if (!hash) redirect(orderPath(code));
  const problem = what === "problem" ? form.get("problem") : null;
  if (what === "problem" && !isProblem(problem)) redirect(orderPath(code, "step=problem"));
  const words = what === "problem" ? text(form.get("words"), 280) || null : null;
  let done: string;
  try {
    done = await actInDatabase(hash, what, isProblem(problem) ? problem : null, words);
  } catch (error) {
    if (error instanceof CantReachError) redirect(orderPath(code, "notice=cant_reach"));
    throw error;
  }
  redirect(
    done === "returned" || done === "released" || done === "reported"
      ? orderPath(code, `done=${done}`)
      : orderPath(code),
  );
}
