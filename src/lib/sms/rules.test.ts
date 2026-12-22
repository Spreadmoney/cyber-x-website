// Copied from Codebase (src/lib/sms/rules.test.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

import { describe, expect, it } from "vitest";

import { getCountryPack } from "@/config/countries";

import {
  type AfricasTalkingConfig,
  type SendchampConfig,
  type TermiiConfig,
  codeMessage,
  isTestNumber,
  nationalDigits,
  plainText,
  smsAnswer,
  smsRequest,
  smsSetup,
} from "./rules";

const pack = getCountryPack();
const termii = {
  TERMII_API_KEY: "TLtestkey",
  TERMII_BASE_URL: "https://v3.api.termii.com/",
  TERMII_SENDER_ID: "CyberX",
};
const africasTalking = {
  AFRICASTALKING_API_KEY: "atsk_testkey",
  AFRICASTALKING_USERNAME: "cyberx",
};

const sendchamp = { SENDCHAMP_API_KEY: "sendchamp_live_testkey" };

describe("Texts: the provider's settings", () => {
  it("is test mode with no key, with nothing to complain about", () => {
    expect(smsSetup({})).toEqual({ config: null, problem: null });
    expect(
      smsSetup({ TERMII_API_KEY: "  ", AFRICASTALKING_API_KEY: " ", SENDCHAMP_API_KEY: "" }),
    ).toEqual({
      config: null,
      problem: null,
    });
    // The other settings alone turn nothing on.
    expect(
      smsSetup({
        TERMII_BASE_URL: "https://v3.api.termii.com",
        TERMII_SENDER_ID: "CyberX",
        AFRICASTALKING_USERNAME: "cyberx",
      }),
    ).toEqual({ config: null, problem: null });
  });

  it("Africa's Talking: a key and a username; a sender name if there is one", () => {
    expect(smsSetup(africasTalking)).toEqual({
      config: {
        provider: "africastalking",
        apiKey: "atsk_testkey",
        username: "cyberx",
        sender: null,
        testNumbers: [],
      },
      problem: null,
    });
    const named = smsSetup({ ...africasTalking, AFRICASTALKING_SENDER_ID: "CyberX" });
    expect((named.config as AfricasTalkingConfig).sender).toBe("CyberX");
    // Half set up: test mode, and why.
    for (const username of [undefined, "", "x", "two words"]) {
      const setup = smsSetup({ ...africasTalking, AFRICASTALKING_USERNAME: username });
      expect(setup.config, String(username)).toBeNull();
      expect(setup.problem, String(username)).toContain("AFRICASTALKING_USERNAME");
    }
    const bad = smsSetup({ ...africasTalking, AFRICASTALKING_SENDER_ID: "CyberXPayments" });
    expect(bad.config).toBeNull();
    expect(bad.problem).toContain("AFRICASTALKING_SENDER_ID");
    expect(bad.problem).not.toContain("atsk_testkey");
  });

  it("Termii: the key, the address and the sender name, all three", () => {
    expect(smsSetup(termii)).toEqual({
      config: {
        provider: "termii",
        apiKey: "TLtestkey",
        baseUrl: "https://v3.api.termii.com",
        sender: "CyberX",
        channel: "dnd",
        testNumbers: [],
      },
      problem: null,
    });
    const config = (env: Record<string, string | undefined>) =>
      smsSetup(env).config as TermiiConfig | null;
    // The address without "https://" is the same address.
    expect(config({ ...termii, TERMII_BASE_URL: "v3.api.termii.com" })?.baseUrl).toBe(
      "https://v3.api.termii.com",
    );
    expect(config({ ...termii, TERMII_CHANNEL: "Generic" })?.channel).toBe("generic");
    expect(config({ ...termii, TERMII_CHANNEL: "whatsapp" })?.channel).toBe("dnd");
    for (const address of [
      undefined,
      "",
      "http://v3.api.termii.com",
      "https://",
      "not an address",
      "https://v3.api.termii.com/api/sms/send",
    ]) {
      const setup = smsSetup({ ...termii, TERMII_BASE_URL: address });
      expect(setup.config, String(address)).toBeNull();
      expect(setup.problem, String(address)).toContain("TERMII_BASE_URL");
    }
    for (const sender of [undefined, "CX", "CyberXPayments", "Cyber-X"]) {
      const setup = smsSetup({ ...termii, TERMII_SENDER_ID: sender });
      expect(setup.config, String(sender)).toBeNull();
      expect(setup.problem, String(sender)).toContain("TERMII_SENDER_ID");
    }
    // A reason never holds the key.
    expect(smsSetup({ ...termii, TERMII_SENDER_ID: "x" }).problem).not.toContain("TLtestkey");
  });

  it("Sendchamp: a key is enough; it sends as Sendchamp on the dnd route", () => {
    expect(smsSetup(sendchamp)).toEqual({
      config: {
        provider: "sendchamp",
        apiKey: "sendchamp_live_testkey",
        sender: "Sendchamp",
        route: "dnd",
        testNumbers: [],
      },
      problem: null,
    });
    // A name of your own once it's approved, and the other routes by name.
    const own = smsSetup({
      ...sendchamp,
      SENDCHAMP_SENDER_NAME: " CyberX ",
      SENDCHAMP_ROUTE: "NON_DND",
    }).config as SendchampConfig;
    expect([own.sender, own.route]).toEqual(["CyberX", "non_dnd"]);
    expect(
      (smsSetup({ ...sendchamp, SENDCHAMP_ROUTE: "international" }).config as SendchampConfig)
        .route,
    ).toBe("international");
    // Something wrong: test mode, and why, without the key.
    for (const wrong of [{ SENDCHAMP_SENDER_NAME: "x" }, { SENDCHAMP_ROUTE: "fast" }]) {
      const setup = smsSetup({ ...sendchamp, ...wrong });
      expect(setup.config).toBeNull();
      expect(setup.problem).toMatch(/^SENDCHAMP_(SENDER_NAME|ROUTE) isn't /);
      expect(setup.problem).not.toContain("sendchamp_live_testkey");
    }
    // The other settings alone turn nothing on.
    expect(smsSetup({ SENDCHAMP_SENDER_NAME: "CyberX", SENDCHAMP_ROUTE: "dnd" })).toEqual({
      config: null,
      problem: null,
    });
  });

  it("uses Sendchamp first, then Africa's Talking, then Termii", () => {
    expect(smsSetup({ ...termii, ...africasTalking, ...sendchamp }).config?.provider).toBe(
      "sendchamp",
    );
    expect(smsSetup({ ...termii, ...africasTalking }).config?.provider).toBe("africastalking");
    expect(smsSetup(termii).config?.provider).toBe("termii");
  });

  it("keeps a list of numbers that never get a real text", () => {
    const { config } = smsSetup({
      ...africasTalking,
      SMS_TEST_NUMBERS: "0803 123 4567, +2348031234568,,12, 8031234569",
    });
    expect(config?.testNumbers).toEqual(["08031234567", "2348031234568", "8031234569"]);
    expect(smsSetup({ ...termii, SMS_TEST_NUMBERS: "08031234567" }).config?.testNumbers).toEqual([
      "08031234567",
    ]);
    const list = config!.testNumbers;
    // However the number is written when the code is sent.
    expect(isTestNumber("+2348031234567", list, pack)).toBe(true);
    expect(isTestNumber("08031234568", list, pack)).toBe(true);
    expect(isTestNumber("+234 803 123 4569", list, pack)).toBe(true);
    expect(isTestNumber("+2348031234560", list, pack)).toBe(false);
    expect(isTestNumber("4567", list, pack)).toBe(false);
    expect(isTestNumber("+2348031234567", [], pack)).toBe(false);
    expect(nationalDigits("+234 803 123 4567", pack)).toBe("8031234567");
  });
});

describe("Texts: what is sent", () => {
  it("words a code in plain letters, in one page", () => {
    const text = codeMessage("482913");
    expect(text).toBe(
      "Your Cyber X code is 482913. Never share it. Cyber X will never call or message you to ask for it.",
    );
    expect(text.length).toBeLessThanOrEqual(160);
    // Characters that would cut a page to 70.
    expect(text).not.toMatch(/[;/^{}\\[\]~|€'’”]/);
  });

  it("makes a notice plain", () => {
    expect(
      plainText("Your Cyber X number was changed. If this wasn’t you, freeze your account now."),
    ).toBe("Your Cyber X number was changed. If this wasn't you, freeze your account now.");
    expect(plainText("  “Quoted” –  twice\n over ")).toBe('"Quoted" - twice over');
    expect(plainText("x".repeat(400))).toHaveLength(300);
  });

  it("asks Sendchamp the way its documentation says: the key as a bearer token", () => {
    const request = smsRequest(smsSetup(sendchamp).config!, "+234 803 123 4567", "Hello there");
    expect(request.url).toBe("https://api.sendchamp.com/api/v1/sms/send");
    expect(request.headers).toEqual({
      authorization: "Bearer sendchamp_live_testkey",
      accept: "application/json",
      "content-type": "application/json",
    });
    expect(JSON.parse(request.body)).toEqual({
      to: ["2348031234567"],
      message: "Hello there",
      sender_name: "Sendchamp",
      route: "dnd",
    });
    // The key is never in the body.
    expect(request.body).not.toContain("sendchamp_live_testkey");
  });

  it("reads Sendchamp's answer: on its way, or why not", () => {
    const sc = { provider: "sendchamp" as const };
    // The three answers are the examples in Sendchamp's own documentation.
    expect(
      smsAnswer(
        sc,
        200,
        JSON.stringify({
          code: 200,
          data: {
            id: "MN-SMS-ad51fcd1",
            phone_number: "2348134844186",
            reference: "MN-SMS-ad51fcd1",
            status: "processing",
          },
          errors: null,
          message: "processing",
          status: "success",
        }),
      ),
    ).toEqual({ sent: true, why: "status 200: processing" });
    expect(
      smsAnswer(
        sc,
        400,
        JSON.stringify({
          code: 400,
          data: null,
          errors: "Message required",
          message: "Message required",
          status: "failed",
        }),
      ),
    ).toEqual({ sent: false, why: "status 400: Message required" });
    // Their example of this one isn't valid JSON: the reason is still read.
    expect(
      smsAnswer(sc, 403, '{"code":403 "error": " insufficient funds","status": "error"}'),
    ).toEqual({
      sent: false,
      why: "status 403: insufficient funds",
    });
    expect(smsAnswer(sc, 403, JSON.stringify({ code: 403, error: "insufficient funds" }))).toEqual({
      sent: false,
      why: "status 403: insufficient funds",
    });
    // A 200 that says it failed isn't sent; nor is an answer with no body.
    expect(
      smsAnswer(sc, 200, JSON.stringify({ status: "failed", message: "Invalid route" })).sent,
    ).toBe(false);
    expect(smsAnswer(sc, 401, "")).toEqual({ sent: false, why: "status 401" });
    // No number reaches the log.
    expect(
      smsAnswer(sc, 400, JSON.stringify({ status: "failed", message: "2348031234567 is invalid" }))
        .why,
    ).toBe("status 400: … is invalid");
  });

  it("asks Africa's Talking with a form, the key in a header, the number with its +", () => {
    const { config } = smsSetup({ ...africasTalking, AFRICASTALKING_SENDER_ID: "CyberX" });
    const request = smsRequest(config!, "+234 803 123 4567", "Hello there");
    expect(request.url).toBe("https://api.africastalking.com/version1/messaging");
    expect(request.headers).toEqual({
      apiKey: "atsk_testkey",
      accept: "application/json",
      "content-type": "application/x-www-form-urlencoded",
    });
    expect(Object.fromEntries(new URLSearchParams(request.body))).toEqual({
      username: "cyberx",
      to: "+2348031234567",
      message: "Hello there",
      from: "CyberX",
    });
    // The key is never in the body, and no sender name means none is sent.
    expect(request.body).not.toContain("atsk_testkey");
    const plain = smsRequest(smsSetup(africasTalking).config!, "2348031234567", "Hi");
    expect(new URLSearchParams(plain.body).has("from")).toBe(false);
    // Their simulator has its own address.
    const sandbox = smsSetup({ ...africasTalking, AFRICASTALKING_USERNAME: "sandbox" }).config!;
    expect(smsRequest(sandbox, "+2348031234567", "Hi").url).toBe(
      "https://api.sandbox.africastalking.com/version1/messaging",
    );
  });

  it("asks Termii the way its documentation says", () => {
    const { config } = smsSetup(termii);
    const request = smsRequest(config!, "+234 803 123 4567", "Hello");
    expect(request.url).toBe("https://v3.api.termii.com/api/sms/send");
    expect(request.headers).toEqual({ "content-type": "application/json" });
    expect(JSON.parse(request.body)).toEqual({
      api_key: "TLtestkey",
      to: "2348031234567",
      from: "CyberX",
      sms: "Hello",
      type: "plain",
      channel: "dnd",
    });
  });

  it("reads Africa's Talking's answer: on its way, or why not", () => {
    const at = { provider: "africastalking" as const };
    const answer = (statusCode: number, status: string) =>
      JSON.stringify({
        SMSMessageData: {
          Message: "Sent to 1/1 Total Cost: NGN 4.0000",
          Recipients: [{ statusCode, status, number: "+2348031234567", messageId: "ATXid_1" }],
        },
      });
    expect(smsAnswer(at, 201, answer(101, "Success"))).toEqual({
      sent: true,
      why: "status 201: Success",
    });
    expect(smsAnswer(at, 201, answer(100, "Processed")).sent).toBe(true);
    expect(smsAnswer(at, 201, answer(102, "Queued")).sent).toBe(true);
    // Taken by Africa's Talking but not sent on: a reason a person can act on.
    expect(smsAnswer(at, 201, answer(402, "InvalidSenderId"))).toEqual({
      sent: false,
      why: "status 201: InvalidSenderId",
    });
    expect(smsAnswer(at, 201, answer(405, "InsufficientBalance")).sent).toBe(false);
    expect(smsAnswer(at, 201, answer(406, "UserInBlacklist")).why).toBe(
      "status 201: UserInBlacklist",
    );
    // Nobody to send to: its own summary line.
    expect(
      smsAnswer(
        at,
        201,
        JSON.stringify({ SMSMessageData: { Message: "Sent to 0/1", Recipients: [] } }),
      ),
    ).toEqual({ sent: false, why: "status 201: Sent to 0/1" });
    // A refused key comes back as plain words, not JSON.
    expect(smsAnswer(at, 401, "The supplied authentication is invalid")).toEqual({
      sent: false,
      why: "status 401: The supplied authentication is invalid",
    });
    expect(smsAnswer(at, 500, "").why).toBe("status 500");
  });

  it("reads Termii's answer, and logs a reason with no number in it", () => {
    const tm = { provider: "termii" as const };
    expect(
      smsAnswer(
        tm,
        200,
        JSON.stringify({ code: "ok", message: "Successfully Sent", message_id: "30175" }),
      ),
    ).toEqual({ sent: true, why: "status 200: Successfully Sent" });
    expect(smsAnswer(tm, 400, JSON.stringify({ message: "Invalid Sender Id" }))).toEqual({
      sent: false,
      why: "status 400: Invalid Sender Id",
    });
    expect(smsAnswer(tm, 401, "")).toEqual({ sent: false, why: "status 401" });
    expect(
      smsAnswer(tm, 200, JSON.stringify({ code: "error", message: "Insufficient balance" })).sent,
    ).toBe(false);
    expect(
      smsAnswer(tm, 422, JSON.stringify({ message: "The number 2348031234567 is not valid" })).why,
    ).toBe("status 422: The number … is not valid");
    expect(smsAnswer(tm, 500, "<html>").why).toBe("status 500");
  });
});

describe("Texts: the line over a code box", () => {
  it("says where the code went", async () => {
    const { CODE_BY_EMAIL, CODE_NOT_SENT, codeLead, isCodeMark } = await import("./rules");
    expect(codeLead(undefined)).toBe("We sent a 6-digit code to");
    expect(codeLead("123456")).toBe("We sent a 6-digit code to");
    expect(codeLead(CODE_BY_EMAIL)).toBe("We emailed a 6-digit code for");
    expect(codeLead(CODE_NOT_SENT)).toBe("Enter the 6-digit code for");
    expect(codeLead(CODE_NOT_SENT)).not.toMatch(/sent|emailed/);
    expect(isCodeMark(CODE_BY_EMAIL)).toBe(true);
    expect(isCodeMark("123456")).toBe(false);
  });
});
