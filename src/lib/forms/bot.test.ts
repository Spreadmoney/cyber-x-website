import { describe, expect, it } from "vitest";

import {
  HONEYPOT_FIELD,
  MAX_SECONDS,
  MIN_SECONDS,
  STAMP_FIELD,
  botVerdict,
  makeStamp,
} from "./bot";

const ENV = { BOT_CHECK_SECRET: "test-secret" };
const now = 1_764_300_000_000;
const form = (stamp: string, honey = "") => {
  const data = new FormData();
  data.set(HONEYPOT_FIELD, honey);
  data.set(STAMP_FIELD, stamp);
  return data;
};

describe("the quiet bot check", () => {
  it("passes a person who read the form", () => {
    const served = makeStamp(ENV, now - 30_000);
    expect(botVerdict(form(served), ENV, now)).toBe("person");
    expect(botVerdict(form(makeStamp(ENV, now - MIN_SECONDS * 1000)), ENV, now)).toBe("person");
  });

  it("turns away a form sent back too fast or with the hidden field filled", () => {
    expect(botVerdict(form(makeStamp(ENV, now)), ENV, now)).toBe("bot");
    expect(botVerdict(form(makeStamp(ENV, now - 60_000), "http://x"), ENV, now)).toBe("bot");
    const missing = new FormData();
    missing.set(STAMP_FIELD, makeStamp(ENV, now - 60_000));
    expect(botVerdict(missing, ENV, now)).toBe("bot");
  });

  it("asks for a fresh form when the stamp is stale, missing or not ours", () => {
    expect(botVerdict(form(makeStamp(ENV, now - (MAX_SECONDS + 1) * 1000)), ENV, now)).toBe(
      "stale",
    );
    expect(botVerdict(form(makeStamp(ENV, now + 5 * 60_000)), ENV, now)).toBe("stale");
    expect(botVerdict(form(""), ENV, now)).toBe("stale");
    expect(botVerdict(form("abc"), ENV, now)).toBe("stale");
    expect(botVerdict(form("12345.notasignature"), ENV, now)).toBe("stale");
    expect(botVerdict(form(makeStamp({ BOT_CHECK_SECRET: "other" }, now - 60_000)), ENV, now)).toBe(
      "stale",
    );
    const long = new FormData();
    long.set(HONEYPOT_FIELD, "");
    long.set(STAMP_FIELD, "1".repeat(200));
    expect(botVerdict(long, ENV, now)).toBe("stale");
    const notText = new FormData();
    notText.set(HONEYPOT_FIELD, "");
    notText.set(STAMP_FIELD, new Blob(["x"]));
    expect(botVerdict(notText, ENV, now)).toBe("stale");
  });

  it("signs with the database address when no secret is set, and passes everyone with neither", () => {
    const derived = { DATABASE_URL: "postgres://cyberx_website:pw@db/app" };
    expect(botVerdict(form(makeStamp(derived, now - 10_000)), derived, now)).toBe("person");
    expect(botVerdict(form(makeStamp(ENV, now - 10_000)), derived, now)).toBe("stale");
    expect(makeStamp({}, now)).toBe("");
    expect(botVerdict(form(""), {}, now)).toBe("person");
    expect(botVerdict(form("", "spam"), {}, now)).toBe("bot");
  });
});
