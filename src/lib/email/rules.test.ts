// Copied from Codebase (src/lib/email/rules.test.ts) by `npm run sync:shared`. Change it there, then sync. Never edit it here.

import { describe, expect, it } from "vitest";

import {
  EMAIL_FOOTER,
  RESEND_URL,
  codeEmail,
  emailAnswer,
  emailRequest,
  emailSetup,
  fromLine,
  isTestAddress,
  linkEmail,
  noticeEmail,
} from "./rules";

const ready = { RESEND_API_KEY: "re_testkey", EMAIL_FROM: "no-reply@mail.cyberx.example" };

describe("Email: set up, off, or half done", () => {
  it("is off with nothing set, and says nothing", () => {
    expect(emailSetup({})).toEqual({ config: null, problem: null });
    expect(emailSetup({ RESEND_API_KEY: " ", EMAIL_FROM: "" })).toEqual({
      config: null,
      problem: null,
    });
  });

  it("is on with a key and an address, and puts Cyber X's name beside the address", () => {
    expect(emailSetup(ready)).toEqual({
      config: {
        apiKey: "re_testkey",
        from: "Cyber X <no-reply@mail.cyberx.example>",
        testAddresses: [],
      },
      problem: null,
    });
    expect(
      emailSetup({ ...ready, EMAIL_FROM: " Cyber X Alerts <alerts@mail.cyberx.example> " }).config
        ?.from,
    ).toBe("Cyber X Alerts <alerts@mail.cyberx.example>");
  });

  it("stays off when half set up, and says which half", () => {
    expect(emailSetup({ RESEND_API_KEY: "re_testkey" }).problem).toMatch(/EMAIL_FROM is not/);
    expect(emailSetup({ EMAIL_FROM: ready.EMAIL_FROM }).problem).toMatch(/RESEND_API_KEY is not/);
    expect(emailSetup({ ...ready, RESEND_API_KEY: "sk_live_wrong" }).problem).toMatch(/re_/);
    expect(emailSetup({ ...ready, EMAIL_FROM: "mail.cyberx.example" }).problem).toMatch(
      /should be an address/,
    );
    for (const half of [
      { RESEND_API_KEY: "re_testkey" },
      { ...ready, EMAIL_FROM: "Cyber X <not an address>" },
    ])
      expect(emailSetup(half).config).toBeNull();
    // A problem never repeats the key.
    expect(emailSetup({ ...ready, EMAIL_FROM: "x" }).problem).not.toContain("re_testkey");
  });

  it("reads the from line two ways, and nothing else", () => {
    expect(fromLine("a@b.co")).toBe("Cyber X <a@b.co>");
    expect(fromLine("Team <a@b.co>")).toBe("Team <a@b.co>");
    for (const wrong of ["", "a@b", "Team <a@b>", "<a@b.co>", 'Te"am <a@b.co>', "a@b.co, c@d.co"])
      expect(fromLine(wrong), wrong).toBeNull();
  });

  it("keeps the team's own test addresses", () => {
    expect(
      emailSetup({ ...ready, EMAIL_TEST_ADDRESSES: " Demo@Cyberx.example , nonsense, b@c.io " })
        .config?.testAddresses,
    ).toEqual(["demo@cyberx.example", "b@c.io"]);
  });
});

describe("Email: who never gets a real one", () => {
  it("made-up addresses, and the ones the team lists", () => {
    for (const made of [
      "ada@example.com",
      "ADA@Example.org",
      "x@mail.example.net",
      "x@cyberx.test",
      "x@nowhere.invalid",
      "x@shop.example",
      "x@localhost",
    ])
      expect(isTestAddress(made, []), made).toBe(true);
    expect(isTestAddress("Demo@Team.io", ["demo@team.io"])).toBe(true);
    for (const real of ["ada@gmail.com", "x@examplecompany.com", "x@contest.ng", "x@myexample.com"])
      expect(isTestAddress(real, ["demo@team.io"]), real).toBe(false);
  });
});

describe("Email: what's written", () => {
  const link = "https://app.cyberx.example/profile/details/email/confirm?t=abc_DEF-123";

  it("the link that confirms an address", () => {
    const message = linkEmail(link);
    expect(message.subject).toBe("Confirm your email for Cyber X");
    expect(message.text).toContain(link);
    expect(message.text).toContain("It works once.");
    expect(message.text).toContain(EMAIL_FOOTER);
    expect(message.html).toContain(`href="${link}"`);
    expect(message.html).toContain("Confirm my email");
    // It never asks for anything but the tap.
    expect(message.text).not.toMatch(/PIN is|enter your/i);
  });

  it("a notice: its first sentence is the subject unless one is given", () => {
    const notice = noticeEmail(
      "France is being added to your trusted countries. If this wasn’t you, cancel it in Cyber X now.",
    );
    expect(notice.subject).toBe("France is being added to your trusted countries");
    expect(notice.text).toContain("If this wasn’t you, cancel it in Cyber X now.");
    expect(noticeEmail("Your Cyber X account is closed.").subject).toBe(
      "Your Cyber X account is closed",
    );
    expect(noticeEmail("Money from Tunde. ₦5,000.00", "Money from Tunde").subject).toBe(
      "Money from Tunde",
    );
    expect(noticeEmail("   ").subject).toBe("Cyber X");
  });

  it("a notice that says to do something can carry the button that does it", () => {
    const freeze = { words: "Freeze my account", link: "https://app.cyberx.example/freeze" };
    const alert = noticeEmail(
      "Signed in on iPhone. Not you? Freeze your account now.",
      "Signed in on iPhone",
      freeze,
    );
    expect(alert.subject).toBe("Signed in on iPhone");
    expect(alert.html).toContain('href="https://app.cyberx.example/freeze"');
    expect(alert.html).toContain(">Freeze my account</a>");
    expect(alert.text).toBe(
      [
        "Signed in on iPhone. Not you? Freeze your account now.",
        "Freeze my account: https://app.cyberx.example/freeze",
        EMAIL_FOOTER,
      ].join("\n\n"),
    );
    // Without one, nothing to tap is drawn.
    const plain = noticeEmail("Money from Tunde. ₦5,000.00", "Money from Tunde");
    expect(plain.html).not.toContain("<a ");
    expect(plain.text).not.toContain("http");
  });

  it("a code, while texts are off: the code in the words, not in the subject", () => {
    const message = codeEmail("482913");
    expect(message.subject).toBe("Your Cyber X code");
    expect(message.subject).not.toContain("482913");
    expect(message.text).toContain("Your Cyber X code is 482913.");
    expect(message.text).toContain("Never share it.");
    expect(message.text).toContain("Texts aren’t on yet");
    expect(message.html).toContain(">482913</strong>");
    expect(message.html).not.toContain("<a ");
  });

  it("what a person wrote stays words in the page, never markup", () => {
    const html = noticeEmail('Money from <b>Tunde</b> & "co". ₦5,000.00').html;
    expect(html).toContain("&lt;b&gt;Tunde&lt;/b&gt; &amp; &quot;co&quot;");
    expect(html).not.toContain("<b>Tunde");
    expect(linkEmail('https://x.example/?a=1&b="2"').html).toContain(
      'href="https://x.example/?a=1&amp;b=&quot;2&quot;"',
    );
  });
});

describe("Email: Resend's request and answer", () => {
  const config = emailSetup(ready).config!;

  it("asks for one email, named so it's sent once", () => {
    const request = emailRequest(
      config,
      " ada@gmail.com ",
      noticeEmail("Hello there."),
      "outbox-7",
    );
    expect(request.url).toBe(RESEND_URL);
    expect(request.headers).toEqual({
      Authorization: "Bearer re_testkey",
      "Content-Type": "application/json",
      "Idempotency-Key": "outbox-7",
    });
    const body = JSON.parse(request.body) as Record<string, unknown>;
    expect(body).toMatchObject({
      from: "Cyber X <no-reply@mail.cyberx.example>",
      to: ["ada@gmail.com"],
      subject: "Hello there",
    });
    expect(Object.keys(body).sort()).toEqual(["from", "html", "subject", "text", "to"]);
    // The key travels in the header only.
    expect(request.body).not.toContain("re_testkey");
    expect(
      emailRequest(config, "a@b.co", noticeEmail("x"), "k".repeat(400)).headers["Idempotency-Key"],
    ).toHaveLength(256);
  });

  it("knows sent from refused from busy", () => {
    expect(emailAnswer(200, '{"id":"49a3999c-0ce1-4ea6-ab68-afcd6dc2e794"}')).toEqual({
      sent: true,
      again: false,
      why: "status 200",
    });
    // 200 with no id is not "sent".
    expect(emailAnswer(200, "{}").sent).toBe(false);
    expect(
      emailAnswer(
        403,
        '{"statusCode":403,"name":"validation_error","message":"The mail.cyberx.example domain is not verified."}',
      ),
    ).toEqual({
      sent: false,
      again: false,
      why: "status 403: validation_error: The mail.cyberx.example domain is not verified.",
    });
    expect(
      emailAnswer(429, '{"name":"rate_limit_exceeded","message":"Too many requests."}'),
    ).toMatchObject({
      sent: false,
      again: true,
    });
    expect(emailAnswer(503, "<html>down</html>")).toEqual({
      sent: false,
      again: true,
      why: "status 503",
    });
    expect(emailAnswer(401, '{"message":"API key is invalid"}').again).toBe(false);
  });

  it("never writes an address or a key into the log's reason", () => {
    const why = emailAnswer(
      422,
      '{"name":"validation_error","message":"Invalid `to` field: ada@gmail.com (key re_abc123_DEF)"}',
    ).why;
    expect(why).not.toContain("ada@gmail.com");
    expect(why).not.toContain("re_abc123");
    expect(why).toContain("[address]");
  });
});
