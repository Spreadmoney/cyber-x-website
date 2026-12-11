import { describe, expect, it } from "vitest";

import {
  REQUEST_PREVIEWS,
  appRequestUrl,
  firstName,
  initials,
  isRequestCode,
  normaliseCode,
  requestPreview,
  shownName,
  viewOf,
} from "./rules";

describe("payment request links (W5)", () => {
  it("knows a payment code when it sees one, however it was typed", () => {
    expect(normaliseCode("CX-7K2B-1509")).toBe("CX-7K2B-1509");
    expect(normaliseCode("cx7k2b1509")).toBe("CX-7K2B-1509");
    expect(normaliseCode(" cx 7k2b 1509 ")).toBe("CX-7K2B-1509");
    expect(isRequestCode("CX-7K2B-1509")).toBe(true);
    for (const wrong of [
      "k7Q2mX9pLw",
      "DX-7741-0912",
      "CX-7K2B-15O9",
      "CX-7K2B-150",
      "",
      "x",
      12345678,
      "a".repeat(41),
    ]) {
      expect(normaliseCode(wrong)).toBeNull();
      expect(isRequestCode(wrong)).toBe(false);
    }
  });

  it("turns the database's answer into the page, never with an amount", () => {
    expect(
      viewOf("CX-7K2B-1509", { outcome: "open", ownerName: "Chidi Eze", ownerAlias: "chidi.eze" }),
    ).toEqual({
      state: "open",
      code: "CX-7K2B-1509",
      from: { name: "Chidi Eze", alias: "chidi.eze" },
    });
    expect(
      viewOf("CX-7K2B-1509", { outcome: "paid", ownerName: null, ownerAlias: "chidi.eze" }),
    ).toEqual({
      state: "paid",
      code: "CX-7K2B-1509",
      from: { name: "Someone on Cyber X", alias: "chidi.eze" },
    });
    expect(
      viewOf("CX-7K2B-1509", { outcome: "not_real", ownerName: null, ownerAlias: null }),
    ).toEqual({ state: "not_real" });
    // An owner without an alias has no public handle to show: not a link we can vouch for.
    expect(
      viewOf("CX-7K2B-1509", { outcome: "open", ownerName: "Chidi Eze", ownerAlias: null }),
    ).toEqual({ state: "not_real" });
  });

  it("names people the way the page does", () => {
    expect(firstName("Chidi Eze")).toBe("Chidi");
    expect(initials("Chidi Eze")).toBe("CE");
    expect(initials("Maryam")).toBe("M");
    expect(initials("ada  lovelace byron")).toBe("AB");
    expect(shownName(null)).toBe("Someone on Cyber X");
  });

  it("opens the same code in the app, at the app's own code address", () => {
    expect(appRequestUrl("https://cyber-x-eosin.vercel.app", "CX-7K2B-1509")).toBe(
      "https://cyber-x-eosin.vercel.app/c/CX-7K2B-1509",
    );
  });

  it("shows the Figma examples only where previews are on", () => {
    expect(requestPreview("paid", "on")).toBe(REQUEST_PREVIEWS.paid);
    expect(requestPreview("paid", undefined)).toBeNull();
    expect(requestPreview("constructor", "on")).toBeNull();
    expect(requestPreview(["paid"], "on")).toBeNull();
  });
});
