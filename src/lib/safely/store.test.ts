import { beforeEach, describe, expect, it, vi } from "vitest";

const answers = vi.hoisted(() => ({ rows: [] as unknown[][], queries: [] as string[] }));
vi.mock("@/lib/db", () => ({
  asWebsite: async (work: (sql: unknown) => Promise<unknown>) => {
    const sql = (strings: TemplateStringsArray) => {
      answers.queries.push(strings.join("?"));
      return Promise.resolve(answers.rows.shift() ?? []);
    };
    return work(sql);
  },
}));

import * as store from "./store";

const buf = Buffer.alloc(32);
const at = new Date("2026-11-16T18:00:00Z");

beforeEach(() => {
  answers.rows = [];
  answers.queries = [];
});

describe("the Pay me safely web functions, as the pages see them (W6)", () => {
  it("reads a link, with numbers as numbers", async () => {
    answers.rows.push([
      {
        outcome: "open",
        reference: "CX-K7M2-1509",
        item: "Gele",
        price: "300000",
        send_days: 2,
        seller_name: "Kemi Adebayo",
        seller_alias: "kemi.fabrics",
        verified: true,
        joined_at: at,
        protected_sales: "3",
        reports: 0,
      },
    ]);
    expect(await store.readLink("K7M2")).toEqual({
      outcome: "open",
      reference: "CX-K7M2-1509",
      item: "Gele",
      price: 300_000,
      sendDays: 2,
      sellerName: "Kemi Adebayo",
      sellerAlias: "kemi.fabrics",
      verified: true,
      joinedAt: at,
      protectedSales: 3,
      reports: 0,
    });
    expect(answers.queries[0]).toContain("web.safe_link");
    answers.rows.push([]);
    expect(await store.readLink("ZZZZ")).toMatchObject({ outcome: "not_real", price: null });
  });

  it("pays, asks for a code, opens, and reads the order", async () => {
    answers.rows.push([
      { outcome: "held", reference: "CX-K7M2-1509", order_code: "8QK3", ship_by: at },
    ]);
    expect(
      await store.payInDatabase(
        "K7M2",
        { name: "Bisi", phone: "+2348012345678", last4: "1111" },
        "k",
      ),
    ).toEqual({ outcome: "held", reference: "CX-K7M2-1509", orderCode: "8QK3", shipBy: at });
    answers.rows.push([]);
    expect(
      await store.payInDatabase("K7M2", { name: "", phone: "", last4: "" }, "k"),
    ).toMatchObject({
      outcome: "invalid",
    });

    answers.rows.push([{ outcome: "sent", phone: "+2348012345678", resend_at: at }]);
    expect(await store.askOrderCode(buf, "8QK3", buf)).toEqual({
      outcome: "sent",
      phone: "+2348012345678",
      resendAt: at,
    });
    answers.rows.push([{ outcome: "opened" }]);
    expect(await store.openInDatabase("8QK3", buf, buf)).toBe("opened");
    answers.rows.push([]);
    expect(await store.openInDatabase("8QK3", buf, buf)).toBe("not_found");
    answers.rows.push([{ ok: true }]);
    expect(await store.sessionFromPayment("8QK3", "k", buf)).toBe(true);
    answers.rows.push([]);
    expect(await store.sessionFromPayment("8QK3", "k", buf)).toBe(false);

    answers.rows.push([
      {
        order_code: "8QK3",
        reference: "CX-K7M2-1509",
        item: "Gele",
        price: "300000",
        buyer_name: "Bisi Adewale",
        phone: "+2348012345678",
        card_last4: "1111",
        seller_name: null,
        seller_alias: "kemi.fabrics",
        status: "sent",
        settled: null,
        paid_at: at,
        ship_by: at,
        sent_at: at,
        sent_how: "Courier",
        sent_proof: "GIG-1",
        confirm_by: at,
      },
    ]);
    expect(await store.readOrder(buf)).toMatchObject({
      orderCode: "8QK3",
      price: 300_000,
      sellerName: null,
      status: "sent",
      sentHow: "Courier",
      confirmBy: at,
    });
    answers.rows.push([]);
    expect(await store.readOrder(buf)).toBeNull();

    answers.rows.push([{ outcome: "released" }]);
    expect(await store.actInDatabase(buf, "confirm", null, null)).toBe("released");
    answers.rows.push([]);
    expect(await store.actInDatabase(buf, "problem", "damaged", "Torn.")).toBe("not_found");
    expect(answers.queries.join("\n")).toMatch(
      /web\.safe_pay[\s\S]*web\.safe_order_code[\s\S]*web\.safe_order_open/,
    );
  });
});
