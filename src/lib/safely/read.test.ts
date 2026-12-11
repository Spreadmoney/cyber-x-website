import { describe, expect, it, vi } from "vitest";

const jar = vi.hoisted(() => new Map<string, string>());
vi.mock("next/headers", () => ({
  cookies: async () => ({
    get: (name: string) => (jar.has(name) ? { value: jar.get(name) } : undefined),
    set: (name: string, value: string) => jar.set(name, value),
    delete: (name: string) => jar.delete(name),
  }),
}));
const store = vi.hoisted(() => ({ readLink: vi.fn(), readOrder: vi.fn() }));
vi.mock("./store", () => store);
vi.mock("@/lib/db", () => ({ CantReachError: class CantReachError extends Error {} }));

import { CantReachError } from "@/lib/db";

import { readLinkPage, readOrderPage } from "./read";
import { ORDER_COOKIE } from "./session";

const row = {
  outcome: "open",
  reference: "CX-K7M2-1509",
  item: "Gele",
  price: 300_000,
  sendDays: 2,
  sellerName: "Kemi Adebayo",
  sellerAlias: "kemi.fabrics",
  verified: true,
  joinedAt: new Date("2026-03-04T10:00:00Z"),
  protectedSales: 3,
  reports: 0,
};

describe("reading a link and an order for the page (W6)", () => {
  it("looks up a code of ours, never anything else, and says when Cyber X can't be reached", async () => {
    store.readLink.mockResolvedValue(row);
    expect(await readLinkPage("k7m2")).toMatchObject({ view: { state: "open", code: "K7M2" } });
    expect(store.readLink).toHaveBeenCalledWith("K7M2");
    store.readLink.mockClear();
    expect(await readLinkPage("kemi7Q2mX9")).toEqual({ view: { state: "not_real" } });
    expect(store.readLink).not.toHaveBeenCalled();
    store.readLink.mockRejectedValue(new CantReachError("down"));
    expect(await readLinkPage("K7M2")).toEqual({ view: { state: "not_real" }, cantReach: true });
    store.readLink.mockRejectedValue(new TypeError("else"));
    await expect(readLinkPage("K7M2")).rejects.toThrow("else");
  });

  it("shows the order only to the browser that opened this one", async () => {
    expect(await readOrderPage("8QK3")).toEqual({ view: null });
    expect(store.readOrder).not.toHaveBeenCalled();
    jar.set(ORDER_COOKIE, "s".repeat(43));
    store.readOrder.mockResolvedValue(null);
    expect(await readOrderPage("8QK3")).toEqual({ view: null });
    store.readOrder.mockResolvedValue({
      orderCode: "8QK3",
      reference: "CX-K7M2-1509",
      item: "Gele",
      price: 300_000,
      buyerName: "Bisi Adewale",
      phone: "+2348012345678",
      cardLast4: "1111",
      sellerName: "Kemi Adebayo",
      sellerAlias: "kemi.fabrics",
      status: "paid",
      settled: null,
      paidAt: new Date(),
      shipBy: new Date(),
      sentAt: null,
      sentHow: null,
      confirmBy: null,
    });
    expect(await readOrderPage("ZZZZ")).toEqual({ view: null });
    expect(await readOrderPage("8QK3")).toMatchObject({
      view: { code: "8QK3", maskedPhone: "+234 801 •••• 678" },
    });
    store.readOrder.mockRejectedValue(new CantReachError("down"));
    expect(await readOrderPage("8QK3")).toEqual({ view: null, cantReach: true });
  });
});
