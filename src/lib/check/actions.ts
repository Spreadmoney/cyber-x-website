"use server";

import { getCountryPack } from "@/config/countries";
import { formatMoment, formatWhen } from "@/lib/auth/rules";
import { CantReachError } from "@/lib/db";
import { botVerdict } from "@/lib/forms/bot";
import { visitorFromHeaders } from "@/lib/forms/visitor";

import { CHECK_NOTICES, amountText, readCheck, shownName, type CheckState } from "./rules";
import { checkInDatabase } from "./store";

/**
 * Check a payment (W4). Reads the two fields, runs the quiet bot check
 * (W4.3), then asks the app's database through the web function, which
 * also keeps the per-visitor limit (20 checks in 10 minutes). The answer is
 * Real, Not found or Paused; a wrong amount learns nothing.
 */
export async function checkPayment(_previous: CheckState, form: FormData): Promise<CheckState> {
  const reference = form.get("reference");
  const amount = form.get("amount");
  const typed = {
    reference: typeof reference === "string" ? reference.slice(0, 40) : "",
    amount: typeof amount === "string" ? amount.slice(0, 32) : "",
  };
  const read = readCheck(reference, amount);
  if (!read.ok) return { step: "form", errors: read.errors, ...typed };

  const verdict = botVerdict(form);
  if (verdict !== "person") return { step: "form", ...typed, notice: CHECK_NOTICES[verdict] };

  const shown = { reference: read.input.reference, amount: amountText(read.input.amount) };
  const timeZone = getCountryPack().timeZone;
  try {
    const found = await checkInDatabase(
      await visitorFromHeaders(),
      read.input.reference,
      read.input.amount,
    );
    if (found.outcome === "paused") {
      return {
        step: "paused",
        ...shown,
        until: formatWhen(
          found.pausedUntil ?? new Date(Date.now() + 15 * 60_000),
          new Date(),
          timeZone,
        ),
      };
    }
    if (found.outcome === "real") {
      return {
        step: "real",
        ...shown,
        from: shownName(found.from),
        to: shownName(found.to),
        paidAt: found.paidAt ? formatMoment(found.paidAt, timeZone) : "Completed",
      };
    }
    return { step: "not_found", ...shown };
  } catch (error) {
    if (error instanceof CantReachError)
      return { step: "form", ...typed, notice: CHECK_NOTICES.cantReach };
    throw error;
  }
}
