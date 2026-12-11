import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("next/headers", () => ({
  headers: async () => new Headers({ "x-forwarded-for": "1.2.3.4, 10.0.0.1" }),
}));
const lookup = vi.hoisted(() => vi.fn());
vi.mock("./store", () => ({ checkInDatabase: lookup }));
vi.mock("@/lib/db", () => ({
  CantReachError: class CantReachError extends Error {},
}));

import { CantReachError } from "@/lib/db";
import { HONEYPOT_FIELD, STAMP_FIELD, makeStamp } from "@/lib/forms/bot";

import { checkPayment } from "./actions";
import {
  CHECK_MESSAGES,
  CHECK_NOTICES,
  PREVIEWS,
  normaliseReference,
  previewOf,
  readCheck,
  shownName,
} from "./rules";

const ENV = { DATABASE_URL: "postgres://x" };
/** A form served a while ago by a person, with the two fields. */
const form = (fields: Record<string, string>, servedSecondsAgo = 30) => {
  const data = new FormData();
  data.set(HONEYPOT_FIELD, "");
  data.set(STAMP_FIELD, makeStamp(ENV, Date.now() - servedSecondsAgo * 1000));
  for (const [key, value] of Object.entries(fields)) data.set(key, value);
  return data;
};
beforeEach(() => {
  vi.stubEnv("DATABASE_URL", ENV.DATABASE_URL);
  vi.stubEnv("BOT_CHECK_SECRET", "");
  lookup.mockReset();
});
describe("reading a check", () => {
  it("takes a reference as receipts print it, and the amount in naira", () => {
    expect(readCheck(" dx-7741-0912 ", "₦25,000.00")).toEqual({
      ok: true,
      input: { reference: "DX-7741-0912", amount: 2_500_000 },
    });
    expect(readCheck("DX 7741 0912", "25000")).toMatchObject({
      ok: true,
      input: { reference: "DX-7741-0912", amount: 2_500_000 },
    });
    expect(normaliseReference("dx77410912")).toBe("DX-7741-0912");
    expect(normaliseReference("AB-1234-5678")).toBe("AB-1234-5678");
  });

  it("says what to fix in each field", () => {
    expect(readCheck("", "")).toEqual({
      ok: false,
      errors: { reference: CHECK_MESSAGES.reference, amount: CHECK_MESSAGES.amount },
    });
    expect(readCheck("ABCDEFGH", "25,000")).toMatchObject({
      errors: { reference: expect.any(String) },
    });
    expect(readCheck("DX-7741-0912-", "25,000")).toMatchObject({
      ok: true,
      input: { reference: "DX-7741-0912" },
    });
    expect(readCheck("-DX-7741-091Z-", "25,000")).toMatchObject({
      errors: { reference: expect.any(String) },
    });
    expect(readCheck("DX-77", "25,000")).toMatchObject({
      errors: { reference: expect.any(String) },
    });
    for (const amount of ["0", "-5", "12,50", "₦1,000,000,000.00", "x".repeat(40), "1.234"]) {
      expect(readCheck("DX-7741-0912", amount)).toMatchObject({
        errors: { amount: CHECK_MESSAGES.amount },
      });
    }
  });

  it("refuses anything but text", () => {
    expect(normaliseReference(42)).toBe("");
    expect(readCheck(["DX-7741-0912"], 25000)).toMatchObject({ ok: false });
  });
});

describe("checking a payment", () => {
  it("answers real with first names and initials, never more", async () => {
    lookup.mockResolvedValue({
      outcome: "real",
      pausedUntil: null,
      paidAt: new Date("2026-11-28T09:41:00Z"),
      from: "Ayora O.",
      to: "Maryam B.",
    });
    expect(
      await checkPayment({ step: "form" }, form({ reference: "dx-7741-0912", amount: "25000" })),
    ).toEqual({
      step: "real",
      reference: "DX-7741-0912",
      amount: "₦25,000.00",
      from: "Ayora O.",
      to: "Maryam B.",
      paidAt: "28 Nov 2026, 10:41",
    });
    expect(lookup).toHaveBeenCalledWith(expect.any(Buffer), "DX-7741-0912", 2_500_000);
    expect(lookup.mock.calls[0]![0]).toHaveLength(32);
  });

  it("says not found for a wrong reference or amount, with what was typed", async () => {
    lookup.mockResolvedValue({
      outcome: "not_found",
      pausedUntil: null,
      paidAt: null,
      from: null,
      to: null,
    });
    expect(
      await checkPayment(
        { step: "form" },
        form({ reference: "DX-7741-0921", amount: "₦25,000.00" }),
      ),
    ).toEqual({ step: "not_found", reference: "DX-7741-0921", amount: "₦25,000.00" });
  });

  it("says when checks from this visitor start again", async () => {
    const until = new Date(Date.now() + 15 * 60_000);
    lookup.mockResolvedValue({
      outcome: "paused",
      pausedUntil: until,
      paidAt: null,
      from: null,
      to: null,
    });
    expect(
      await checkPayment({ step: "form" }, form({ reference: "DX-7741-0912", amount: "25000" })),
    ).toMatchObject({ step: "paused", until: expect.stringMatching(/^(at|on) /) });
  });

  it("names someone without a name on their account kindly", () => {
    expect(shownName(null)).toBe("Someone on Cyber X");
    expect(shownName("Bisi A.")).toBe("Bisi A.");
  });

  it("turns a script away without asking the database", async () => {
    const quick = form({ reference: "DX-7741-0912", amount: "25000" }, 0);
    expect(await checkPayment({ step: "form" }, quick)).toMatchObject({
      step: "form",
      notice: CHECK_NOTICES.bot,
    });
    const honey = form({ reference: "DX-7741-0912", amount: "25000" });
    honey.set(HONEYPOT_FIELD, "http://spam");
    expect(await checkPayment({ step: "form" }, honey)).toMatchObject({
      notice: CHECK_NOTICES.bot,
    });
    const stale = form({ reference: "DX-7741-0912", amount: "25000" }, 2 * 60 * 60);
    expect(await checkPayment({ step: "form" }, stale)).toMatchObject({
      step: "form",
      reference: "DX-7741-0912",
      notice: CHECK_NOTICES.stale,
    });
    expect(lookup).not.toHaveBeenCalled();
  });

  it("gives back what was typed, with what to fix, before any check", async () => {
    expect(await checkPayment({ step: "form" }, form({ reference: "nope", amount: "" }))).toEqual({
      step: "form",
      errors: { reference: CHECK_MESSAGES.reference, amount: CHECK_MESSAGES.amount },
      reference: "nope",
      amount: "",
    });
    expect(await checkPayment({ step: "form" }, new FormData())).toMatchObject({
      step: "form",
      reference: "",
      amount: "",
    });
    expect(lookup).not.toHaveBeenCalled();
  });

  it("says when Cyber X can't be reached, and keeps what was typed", async () => {
    lookup.mockRejectedValue(new CantReachError("down"));
    expect(
      await checkPayment({ step: "form" }, form({ reference: "DX-7741-0912", amount: "25000" })),
    ).toEqual({
      step: "form",
      reference: "DX-7741-0912",
      amount: "25000",
      notice: CHECK_NOTICES.cantReach,
    });
    lookup.mockRejectedValue(new Error("something else"));
    await expect(
      checkPayment({ step: "form" }, form({ reference: "DX-7741-0912", amount: "25000" })),
    ).rejects.toThrow("something else");
  });
});

describe("previews", () => {
  it("show the Figma examples only where previews are on", () => {
    expect(previewOf("real", "on")).toBe(PREVIEWS.real);
    expect(previewOf("not_found", "on")).toBe(PREVIEWS.not_found);
    expect(previewOf("paused", "on")).toBe(PREVIEWS.paused);
    expect(previewOf("real", undefined)).toBeNull();
    expect(previewOf("real", "off")).toBeNull();
    expect(previewOf("toString", "on")).toBeNull();
    expect(previewOf(["real"], "on")).toBeNull();
  });
});
