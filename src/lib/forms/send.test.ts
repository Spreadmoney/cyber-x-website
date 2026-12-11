import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("next/headers", () => ({
  headers: async () => new Headers({ "x-forwarded-for": "1.2.3.4, 10.0.0.1" }),
}));
const store = vi.hoisted(() => vi.fn());
vi.mock("./store", () => ({ sendMessage: store }));
vi.mock("@/lib/db", () => ({ CantReachError: class CantReachError extends Error {} }));

import { CantReachError } from "@/lib/db";

import { HONEYPOT_FIELD, ONCE_FIELD, STAMP_FIELD, makeOnce, makeStamp, readOnce } from "./bot";
import { FORM_NOTICES, formatDay } from "./rules";
import { deliver } from "./send";

const ENV = { DATABASE_URL: "postgres://x" };
const message = {
  kind: "contact" as const,
  name: "Ada Obi",
  reply: "ada@example.com",
  who: "",
  body: "My payment is waiting. Why?",
  details: { topic: "payment" },
};
/** A form served a while ago by a person. */
const form = (fields: Record<string, string> = {}, servedSecondsAgo = 30) => {
  const data = new FormData();
  data.set(HONEYPOT_FIELD, "");
  data.set(STAMP_FIELD, makeStamp(ENV, Date.now() - servedSecondsAgo * 1000));
  data.set(ONCE_FIELD, "0123456789abcdef0123456789abcdef");
  for (const [key, value] of Object.entries(fields)) data.set(key, value);
  return data;
};
const sent = (extra: Partial<Record<string, unknown>> = {}) => ({
  outcome: "sent",
  reference: "CT-7Q4M-2811",
  resolveBy: null,
  pausedUntil: null,
  ...extra,
});

beforeEach(() => {
  vi.stubEnv("DATABASE_URL", ENV.DATABASE_URL);
  vi.stubEnv("BOT_CHECK_SECRET", "");
  store.mockReset();
});

describe("sending a form (W7)", () => {
  it("stores a person's message, keyed by the form's token, and gives back the reference", async () => {
    store.mockResolvedValue(sent());
    expect(await deliver(form(), message)).toEqual({ outcome: "sent", reference: "CT-7Q4M-2811" });
    const [visitor, stored] = store.mock.calls[0]!;
    expect(Buffer.isBuffer(visitor) && visitor.length === 32).toBe(true);
    expect(stored).toEqual({ ...message, key: "once:0123456789abcdef0123456789abcdef" });
  });

  it("a complaint: the day the team aims to resolve it by, in Lagos", async () => {
    store.mockResolvedValue(
      sent({ reference: "CMP-5H2K-2811", resolveBy: new Date("2026-12-12T22:30:00Z") }),
    );
    expect(await deliver(form(), { ...message, kind: "complaint" })).toEqual({
      outcome: "sent",
      reference: "CMP-5H2K-2811",
      resolveBy: "12 Dec 2026",
    });
    expect(formatDay(new Date("2026-12-31T23:30:00Z"), "Africa/Lagos")).toBe("1 Jan 2027");
  });

  it("without the token, the same message from the same visitor keys the same", async () => {
    store.mockResolvedValue(sent());
    const bare = form();
    bare.delete(ONCE_FIELD);
    await deliver(bare, message);
    await deliver(bare, message);
    const keys = store.mock.calls.map(([, stored]) => stored.key);
    expect(keys[0]).toMatch(/^[0-9a-f]{48}$/);
    expect(keys[0]).toBe(keys[1]);
    expect(readOnce(bare)).toBeNull();
    expect(readOnce(form())).toBe("0123456789abcdef0123456789abcdef");
    expect(makeOnce()).toMatch(/^[0-9a-f]{32}$/);
  });

  it("turns back a script: the honeypot filled, or the form sent back at once", async () => {
    expect(await deliver(form({ [HONEYPOT_FIELD]: "x" }), message)).toEqual({
      outcome: "notice",
      notice: FORM_NOTICES.bot,
    });
    expect(await deliver(form({}, 0), message)).toEqual({
      outcome: "notice",
      notice: FORM_NOTICES.bot,
    });
    expect(await deliver(form({}, 2 * 60 * 60), message)).toEqual({
      outcome: "notice",
      notice: FORM_NOTICES.stale,
    });
    expect(store).not.toHaveBeenCalled();
  });

  it("says when a paused visitor can send again, and what the database refused", async () => {
    const until = new Date(Date.now() + 40 * 60_000);
    store.mockResolvedValue({
      outcome: "paused",
      reference: null,
      resolveBy: null,
      pausedUntil: until,
    });
    const paused = await deliver(form(), message);
    expect(paused).toMatchObject({ outcome: "notice" });
    expect((paused as { notice: string }).notice).toMatch(
      /^You’ve sent a few messages in a short time\. Please try again (at|on) /,
    );
    store.mockResolvedValue({
      outcome: "paused",
      reference: null,
      resolveBy: null,
      pausedUntil: null,
    });
    expect(await deliver(form(), message)).toMatchObject({ outcome: "notice" });
    store.mockResolvedValue({
      outcome: "invalid",
      reference: null,
      resolveBy: null,
      pausedUntil: null,
    });
    expect(await deliver(form(), message)).toEqual({
      outcome: "notice",
      notice: FORM_NOTICES.invalid,
    });
  });

  it("says when Cyber X can't be reached, and lets any other failure through", async () => {
    store.mockRejectedValueOnce(new CantReachError("down"));
    expect(await deliver(form(), message)).toEqual({
      outcome: "notice",
      notice: FORM_NOTICES.cantReach,
    });
    store.mockRejectedValueOnce(new TypeError("else"));
    await expect(deliver(form(), message)).rejects.toThrow("else");
  });
});
