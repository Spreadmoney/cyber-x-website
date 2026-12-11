import { beforeEach, describe, expect, it, vi } from "vitest";

const deliver = vi.hoisted(() => vi.fn());
vi.mock("@/lib/forms/send", () => ({ deliver }));

import { sendReport } from "./actions";
import { readReport } from "./rules";

const form = (fields: Record<string, string>) => {
  const data = new FormData();
  for (const [key, value] of Object.entries(fields)) data.set(key, value);
  return data;
};
const good = {
  kind: "fake_link",
  who: "@kemi.fabrics",
  when: "2026-11-10",
  message: "A receipt for a payment that never arrived.",
  reply: "",
};
const today = new Date("2026-11-17T12:00:00Z");

beforeEach(() => deliver.mockReset());

describe("Report a scam (W7)", () => {
  it("reads a report", () => {
    expect(readReport(form(good), today)).toEqual({ ok: true, report: good });
  });

  it("says what needs fixing, keeping what was typed", () => {
    const read = readReport(form({ message: "Short", reply: "nope" }), today);
    expect(read).toMatchObject({
      ok: false,
      state: {
        step: "form",
        summary:
          "Four things need fixing: choose what happened, say when it happened, tell us a little about it, and check how we can reply.",
        values: { message: "Short", reply: "nope" },
      },
    });
    expect(readReport(form({ ...good, kind: "toString" }), today)).toMatchObject({
      state: { errors: { kind: "Choose what happened." } },
    });
    expect(readReport(form({ ...good, who: "x".repeat(61) }), today)).toMatchObject({
      state: { errors: { who: "Up to 60 characters." } },
    });
    expect(
      readReport(form({ ...good, reply: `${"a".repeat(120)}@example.com` }), today),
    ).toMatchObject({
      state: { errors: { reply: expect.any(String) } },
    });
  });

  it("stores a report that reads well as a scam report, with its reference", async () => {
    deliver.mockResolvedValue({ outcome: "sent", reference: "SCM-7Q4M-2811" });
    const sent = form({ ...good, when: "2026-11-01", reply: "ada@example.com" });
    expect(await sendReport({ step: "form" }, sent)).toEqual({
      step: "sent",
      reference: "SCM-7Q4M-2811",
    });
    expect(deliver).toHaveBeenCalledWith(sent, {
      kind: "scam_report",
      name: "",
      reply: "ada@example.com",
      who: "@kemi.fabrics",
      body: "A receipt for a payment that never arrived.",
      details: { what: "fake_link", when: "2026-11-01" },
    });
  });

  it("puts a turned-back report back in the form, with everything typed", async () => {
    deliver.mockResolvedValue({ outcome: "notice", notice: "That was quick." });
    expect(await sendReport({ step: "form" }, form({ ...good, when: "2026-11-01" }))).toEqual({
      step: "form",
      values: { ...good, when: "2026-11-01" },
      notice: "That was quick.",
    });
    deliver.mockResolvedValue({ outcome: "not_live" });
    expect(await sendReport({ step: "form" }, form({ ...good, when: "2026-11-01" }))).toEqual({
      step: "not_live",
    });
  });

  it("sends nothing that doesn't read well", async () => {
    expect(await sendReport({ step: "form" }, form({}))).toMatchObject({ step: "form" });
    expect(deliver).not.toHaveBeenCalled();
  });
});
