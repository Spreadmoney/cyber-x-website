import { describe, expect, it } from "vitest";

import {
  TEST_CARDS,
  cardBrand,
  cardNumberProblem,
  expiryProblem,
  formatCardNumber,
  formatExpiry,
  luhnOk,
  securityCodeProblem,
  testCardToken,
  tokenOutcome,
} from "./card";
import {
  OPEN_NOTICES,
  PAY_PROBLEMS,
  SAFELY_LIVE,
  appLinkUrl,
  cardPath,
  dayWords,
  isProblem,
  linkView,
  normaliseCode,
  orderPath,
  orderView,
  readDigits,
  screenFor,
  shortDay,
  shortWhen,
  type LinkRow,
  type OrderRow,
} from "./rules";

const LAGOS = "Africa/Lagos";

const openRow: LinkRow = {
  outcome: "open",
  reference: "CX-K7M2-1509",
  item: "Ankara fabric, 6 yards",
  price: 1_850_000,
  sendDays: 3,
  sellerName: "Kemi Adebayo",
  sellerAlias: "kemi.fabrics",
  verified: true,
  joinedAt: new Date("2026-03-04T10:00:00Z"),
  protectedSales: 31,
  reports: 0,
};

const orderRow: OrderRow = {
  orderCode: "8QK3",
  reference: "CX-K7M2-1509",
  item: "Ankara fabric, 6 yards",
  price: 1_850_000,
  buyerName: "Bisi Adewale",
  phone: "+2348123456789",
  cardLast4: "1111",
  sellerName: "Kemi Adebayo",
  sellerAlias: "kemi.fabrics",
  status: "paid",
  settled: null,
  paidAt: new Date("2026-11-15T09:05:00Z"),
  shipBy: new Date("2026-11-18T09:05:00Z"),
  sentAt: null,
  sentHow: null,
  confirmBy: null,
};

describe("Pay me safely links (W6)", () => {
  it("is live, and takes a link or order code as the app makes them", () => {
    expect(SAFELY_LIVE).toBe(true);
    expect(normaliseCode(" k7m2 ")).toBe("K7M2");
    expect(normaliseCode("K7M")).toBeNull();
    expect(normaliseCode("../K7M2")).toBeNull();
    expect(normaliseCode(42)).toBeNull();
    expect(cardPath("K7M2")).toBe("/s/K7M2/card");
    expect(orderPath("8QK3", "paid=1")).toBe("/o/8QK3?paid=1");
    expect(appLinkUrl("https://app.example", "K7M2")).toBe("https://app.example/p/K7M2");
  });

  it("shows who's selling, what and the price; never a phone or an ID", () => {
    const view = linkView("K7M2", openRow);
    expect(view).toMatchObject({
      state: "open",
      code: "K7M2",
      amount: "₦18,500.00",
      sendDays: 3,
      seller: {
        name: "Kemi Adebayo",
        first: "Kemi",
        alias: "kemi.fabrics",
        verified: true,
        since: "March 2026",
        sales: 31,
        reports: 0,
      },
    });
    expect(JSON.stringify(view)).not.toMatch(/phone|cyberx|account/i);
    expect(linkView("K7M2", { ...openRow, outcome: "closed" })).toEqual({ state: "closed" });
    expect(linkView("K7M2", { ...openRow, outcome: "not_real" })).toEqual({ state: "not_real" });
    expect(
      linkView("K7M2", { ...openRow, sellerName: null }).state === "open" &&
        (linkView("K7M2", { ...openRow, sellerName: null }) as { seller: { name: string } }).seller
          .name,
    ).toBe("@kemi.fabrics");
    expect(dayWords(1)).toBe("within a day");
    expect(dayWords(3)).toBe("within 3 days");
  });

  it("shows the order in the country's time, with the number masked", () => {
    const view = orderView(orderRow, "+234 812 •••• 789");
    expect(view).toMatchObject({
      code: "8QK3",
      amount: "₦18,500.00",
      buyerFirst: "Bisi",
      maskedPhone: "+234 812 •••• 789",
      cardLast4: "1111",
      seller: { first: "Kemi" },
      paidAt: "15 Nov, 10:05",
      shipBy: "18 Nov",
      sentAt: null,
    });
    expect(shortDay(new Date("2026-12-31T23:30:00Z"), LAGOS)).toBe("1 Jan");
    expect(shortWhen(new Date("2026-11-16T13:10:00Z"), LAGOS)).toBe("16 Nov, 14:10");
  });

  it("picks the screen from the order's state and the address", () => {
    const paid = orderView(orderRow, "");
    expect(screenFor(paid, { paid: "1" })).toBe("held");
    expect(screenFor(paid, {})).toBe("waiting");
    expect(screenFor(paid, { step: "cancel" })).toBe("cancel");
    expect(screenFor(paid, { step: "arrived" })).toBe("waiting");
    const sent = orderView({ ...orderRow, status: "sent", sentAt: new Date() }, "");
    expect(screenFor(sent, {})).toBe("sent");
    expect(screenFor(sent, { step: "arrived" })).toBe("did_it_arrive");
    expect(screenFor(sent, { step: "problem" })).toBe("whats_wrong");
    expect(screenFor(sent, { done: "released" })).toBe("paid");
    expect(screenFor(orderView({ ...orderRow, status: "released" }, ""), {})).toBe("paid");
    expect(screenFor(orderView({ ...orderRow, status: "returned" }, ""), {})).toBe("cancelled");
    expect(screenFor(orderView({ ...orderRow, status: "problem" }, ""), {})).toBe(
      "report_received",
    );
    expect(screenFor(paid, { done: "reported" })).toBe("report_received");
  });

  it("reads a problem and a texted code", () => {
    expect(isProblem("damaged")).toBe(true);
    expect(isProblem("toString")).toBe(false);
    expect(readDigits(" 482913 ")).toBe("482913");
    expect(readDigits("48291")).toBeNull();
    expect(OPEN_NOTICES.paused("at 14:52")).toMatch(/Try again at 14:52/);
    expect(PAY_PROBLEMS.declined).toMatch(/Nothing was charged/);
  });
});

describe("the card step, standing in for the partner (W6)", () => {
  it("formats while typing, and knows a brand", () => {
    expect(formatCardNumber("4111111111111111")).toBe("4111 1111 1111 1111");
    expect(formatCardNumber("4111-1111")).toBe("4111 1111");
    expect(formatExpiry("1229")).toBe("12/29");
    expect(formatExpiry("1")).toBe("1");
    expect(cardBrand("4111")).toBe("visa");
    expect(cardBrand("5399")).toBe("mastercard");
    expect(cardBrand("5061")).toBe("verve");
    expect(cardBrand("9999")).toBe("unknown");
  });

  it("takes only a test card; a real number is refused and never sent", () => {
    expect(luhnOk("4111111111111111")).toBe(true);
    expect(luhnOk("4111111111111112")).toBe(false);
    expect(cardNumberProblem("4111 1111 1111")).toBeNull();
    expect(cardNumberProblem("4111 1111 1111 1112")).toBe("Check the card number.");
    expect(cardNumberProblem("5555 5555 5555 4444")).toMatch(/Only test cards work/);
    expect(cardNumberProblem(TEST_CARDS[0]!.number)).toBeNull();
    expect(testCardToken("5555555555554444")).toBeNull();
    expect(testCardToken("4111 1111 1111 1111")).toMatch(/^tok_test_ok_[a-z0-9]{16}$/);
    expect(testCardToken("4000 0000 0000 0002")).toMatch(/^tok_test_decline_[a-z0-9]{16}$/);
    expect(tokenOutcome(testCardToken("4000000000000002"))).toBe("decline");
    expect(tokenOutcome("tok_live_abc")).toBeNull();
    expect(tokenOutcome(undefined)).toBeNull();
  });

  it("checks the expiry and the security code", () => {
    const now = new Date("2026-11-28T00:00:00Z");
    expect(expiryProblem("12/29", now)).toBeNull();
    expect(expiryProblem("11/26", now)).toBeNull();
    expect(expiryProblem("10/26", now)).toBe("This card has expired.");
    expect(expiryProblem("13/27", now)).toBe("Enter the expiry as MM/YY.");
    expect(expiryProblem("1227", now)).toBe("Enter the expiry as MM/YY.");
    expect(securityCodeProblem("123")).toBeNull();
    expect(securityCodeProblem("12")).toMatch(/3 digits/);
  });
});
