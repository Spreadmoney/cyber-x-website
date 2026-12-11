import { beforeEach, describe, expect, it, vi } from "vitest";

const jar = vi.hoisted(() => new Map<string, string>());
vi.mock("next/headers", () => ({
  cookies: async () => ({
    get: (name: string) => (jar.has(name) ? { value: jar.get(name) } : undefined),
    set: (name: string, value: string) => jar.set(name, value),
    delete: (name: string) => jar.delete(name),
  }),
  headers: async () => new Headers({ "x-forwarded-for": "1.2.3.4" }),
}));
vi.mock("next/navigation", () => ({
  redirect: (to: string) => {
    throw new Error(`REDIRECT ${to}`);
  },
}));
const store = vi.hoisted(() => ({
  payInDatabase: vi.fn(),
  sessionFromPayment: vi.fn(),
  askOrderCode: vi.fn(),
  openInDatabase: vi.fn(),
  actInDatabase: vi.fn(),
  readLink: vi.fn(),
  readOrder: vi.fn(),
}));
vi.mock("./store", () => store);
vi.mock("@/lib/db", () => ({ CantReachError: class CantReachError extends Error {} }));

import { CantReachError } from "@/lib/db";
import { HONEYPOT_FIELD, ONCE_FIELD, STAMP_FIELD, makeStamp } from "@/lib/forms/bot";

import { actOnOrder, openOrder, payByCard } from "./actions";
import { OPEN_NOTICES, PAY_PROBLEMS } from "./rules";
import { ORDER_COOKIE } from "./session";

const ENV = { DATABASE_URL: "postgres://x" };
const form = (fields: Record<string, string>, servedSecondsAgo = 30) => {
  const data = new FormData();
  data.set(HONEYPOT_FIELD, "");
  data.set(STAMP_FIELD, makeStamp(ENV, Date.now() - servedSecondsAgo * 1000));
  data.set(ONCE_FIELD, "0123456789abcdef0123456789abcdef");
  for (const [key, value] of Object.entries(fields)) data.set(key, value);
  return data;
};
const buyer = {
  link: "K7M2",
  name: "Bisi Adewale",
  phone: "0812 345 6789",
  token: "tok_test_ok_abcdefghij123456",
  last4: "1111",
  key: "11111111-2222-3333-4444-555555555555",
};

beforeEach(() => {
  vi.stubEnv("DATABASE_URL", ENV.DATABASE_URL);
  vi.stubEnv("BOT_CHECK_SECRET", "");
  vi.stubEnv("SMS_TEST_NUMBERS", "+23480*");
  jar.clear();
  for (const fn of Object.values(store)) fn.mockReset();
});

describe("paying by card (W6)", () => {
  it("holds the payment, opens the order in this browser and goes to it", async () => {
    store.payInDatabase.mockResolvedValue({
      outcome: "held",
      reference: "CX-K7M2-1509",
      orderCode: "8QK3",
      shipBy: new Date(),
    });
    store.sessionFromPayment.mockResolvedValue(true);
    await expect(payByCard(form(buyer))).rejects.toThrow("REDIRECT /o/8QK3?paid=1");
    expect(store.payInDatabase).toHaveBeenCalledWith(
      "K7M2",
      { name: "Bisi Adewale", phone: "+2348123456789", last4: "1111" },
      buyer.key,
    );
    const [code, key, hash] = store.sessionFromPayment.mock.calls[0]!;
    expect([code, key, Buffer.isBuffer(hash) && hash.length]).toEqual(["8QK3", buyer.key, 32]);
    expect(jar.get(ORDER_COOKIE)).toMatch(/^[A-Za-z0-9_-]{43}$/);
  });

  it("never posts a card number: a token that isn't a test card's, or a declined one, stops here", async () => {
    expect(await payByCard(form({ ...buyer, token: "5399831245671234" }))).toEqual({
      problem: PAY_PROBLEMS.card,
    });
    expect(await payByCard(form({ ...buyer, token: "tok_live_abcdefghij123456" }))).toEqual({
      problem: PAY_PROBLEMS.card,
    });
    expect(await payByCard(form({ ...buyer, token: "tok_test_decline_abcdefghij123456" }))).toEqual(
      {
        problem: PAY_PROBLEMS.declined,
      },
    );
    expect(store.payInDatabase).not.toHaveBeenCalled();
  });

  it("asks for a name and a number first, and turns a script back", async () => {
    expect(await payByCard(form({ ...buyer, name: "B" }))).toEqual({ problem: PAY_PROBLEMS.name });
    expect(await payByCard(form({ ...buyer, phone: "0812" }))).toEqual({
      problem: PAY_PROBLEMS.phone,
    });
    expect(await payByCard(form({ ...buyer, [HONEYPOT_FIELD]: "x" }))).toEqual({
      problem: PAY_PROBLEMS.bot,
    });
    expect(await payByCard(form(buyer, 2 * 60 * 60))).toEqual({ problem: PAY_PROBLEMS.stale });
    expect(await payByCard(form({ ...buyer, link: "no" }))).toEqual({
      problem: PAY_PROBLEMS.closed,
    });
  });

  it("says when the link has closed, and when Cyber X can't be reached", async () => {
    store.payInDatabase.mockResolvedValue({
      outcome: "closed",
      reference: null,
      orderCode: null,
      shipBy: null,
    });
    expect(await payByCard(form(buyer))).toEqual({ problem: PAY_PROBLEMS.closed });
    store.payInDatabase.mockRejectedValue(new CantReachError("down"));
    expect(await payByCard(form(buyer))).toEqual({ problem: PAY_PROBLEMS.cantReach });
  });
});

describe("opening the order (W6)", () => {
  const ask = (fields: Record<string, string>) => {
    const data = new FormData();
    for (const [key, value] of Object.entries(fields)) data.set(key, value);
    return data;
  };

  it("texts a code to the number that paid (shown on screen for a test number), then opens", async () => {
    store.askOrderCode.mockResolvedValue({
      outcome: "sent",
      phone: "+2348012345678",
      resendAt: new Date(Date.now() + 45_000),
    });
    const asked = await openOrder({ step: "ask" }, ask({ order: "8qk3", do: "text" }));
    expect(asked).toMatchObject({ step: "enter", masked: "+234 801 •••• 678" });
    expect(asked.testCode).toMatch(/^\d{6}$/);
    expect(asked.resendAt).toBeGreaterThan(Date.now());
    const [visitor, code, hash] = store.askOrderCode.mock.calls[0]!;
    expect([visitor.length, code, hash.length]).toEqual([32, "8QK3", 32]);

    store.openInDatabase.mockResolvedValue("opened");
    await expect(
      openOrder(asked, ask({ order: "8QK3", do: "open", digits: asked.testCode! })),
    ).rejects.toThrow("REDIRECT /o/8QK3");
    expect(store.openInDatabase.mock.calls[0]![2]).toEqual(expect.any(Buffer));
    expect(jar.get(ORDER_COOKIE)).toMatch(/^[A-Za-z0-9_-]{43}$/);
  });

  it("says what went wrong: no such order, too soon, paused, a wrong, expired or burned code", async () => {
    store.askOrderCode.mockResolvedValue({ outcome: "not_found", phone: null, resendAt: null });
    expect(await openOrder({ step: "ask" }, ask({ order: "ZZZZ", do: "text" }))).toEqual({
      step: "ask",
      notice: OPEN_NOTICES.notFound,
    });
    store.askOrderCode.mockResolvedValue({
      outcome: "too_soon",
      phone: "+2348012345678",
      resendAt: new Date(Date.now() + 30_000),
    });
    expect(await openOrder({ step: "ask" }, ask({ order: "8QK3", do: "text" }))).toMatchObject({
      step: "enter",
      notice: OPEN_NOTICES.tooSoon,
    });
    store.askOrderCode.mockResolvedValue({
      outcome: "paused",
      phone: null,
      resendAt: new Date(Date.now() + 60 * 60_000),
    });
    expect((await openOrder({ step: "ask" }, ask({ order: "8QK3", do: "text" }))).notice).toMatch(
      /Too many codes asked for/,
    );

    const entering = { step: "enter" as const, masked: "+234 801 •••• 678" };
    expect(await openOrder(entering, ask({ order: "8QK3", do: "open", digits: "12" }))).toEqual({
      ...entering,
      notice: OPEN_NOTICES.digits,
    });
    for (const [outcome, notice] of [
      ["wrong", OPEN_NOTICES.wrong],
      ["expired", OPEN_NOTICES.expired],
      ["burned", OPEN_NOTICES.burned],
    ] as const) {
      store.openInDatabase.mockResolvedValue(outcome);
      expect(
        await openOrder(entering, ask({ order: "8QK3", do: "open", digits: "123456" })),
      ).toEqual({ ...entering, notice });
    }
    store.openInDatabase.mockResolvedValue("not_found");
    expect(
      await openOrder(entering, ask({ order: "8QK3", do: "open", digits: "123456" })),
    ).toMatchObject({ step: "ask", notice: OPEN_NOTICES.notFound });
    expect(jar.has(ORDER_COOKIE)).toBe(false);
    store.openInDatabase.mockRejectedValue(new CantReachError("down"));
    expect(await openOrder(entering, ask({ order: "8QK3", do: "open", digits: "123456" }))).toEqual(
      { ...entering, notice: OPEN_NOTICES.cantReach },
    );
  });
});

describe("cancel, It arrived, Something's wrong (W6)", () => {
  const act = (fields: Record<string, string>) => {
    const data = new FormData();
    for (const [key, value] of Object.entries(fields)) data.set(key, value);
    return data;
  };

  it("acts for the order open in this browser and lands on the right page", async () => {
    jar.set(ORDER_COOKIE, "s".repeat(43));
    store.actInDatabase.mockResolvedValue("returned");
    await expect(actOnOrder(act({ order: "8QK3", what: "cancel" }))).rejects.toThrow(
      "REDIRECT /o/8QK3?done=returned",
    );
    expect(store.actInDatabase).toHaveBeenCalledWith(expect.any(Buffer), "cancel", null, null);
    store.actInDatabase.mockResolvedValue("released");
    await expect(actOnOrder(act({ order: "8QK3", what: "confirm" }))).rejects.toThrow(
      "REDIRECT /o/8QK3?done=released",
    );
    store.actInDatabase.mockResolvedValue("reported");
    await expect(
      actOnOrder(act({ order: "8QK3", what: "problem", problem: "damaged", words: " Torn. " })),
    ).rejects.toThrow("REDIRECT /o/8QK3?done=reported");
    expect(store.actInDatabase).toHaveBeenLastCalledWith(
      expect.any(Buffer),
      "problem",
      "damaged",
      "Torn.",
    );
    store.actInDatabase.mockResolvedValue("not_allowed");
    await expect(actOnOrder(act({ order: "8QK3", what: "confirm" }))).rejects.toThrow(
      "REDIRECT /o/8QK3",
    );
  });

  it("without the order open, or a problem to name, goes back to the order", async () => {
    await expect(actOnOrder(act({ order: "8QK3", what: "cancel" }))).rejects.toThrow(
      "REDIRECT /o/8QK3",
    );
    expect(store.actInDatabase).not.toHaveBeenCalled();
    jar.set(ORDER_COOKIE, "s".repeat(43));
    await expect(actOnOrder(act({ order: "8QK3", what: "problem", problem: "x" }))).rejects.toThrow(
      "REDIRECT /o/8QK3?step=problem",
    );
    expect(await actOnOrder(act({ order: "8QK3", what: "steal" }))).toBeUndefined();
    store.actInDatabase.mockRejectedValue(new CantReachError("down"));
    await expect(actOnOrder(act({ order: "8QK3", what: "cancel" }))).rejects.toThrow(
      "REDIRECT /o/8QK3?notice=cant_reach",
    );
  });
});
