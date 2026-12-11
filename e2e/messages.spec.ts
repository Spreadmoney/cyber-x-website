import { expect, test } from "@playwright/test";

import { hasDatabase, storedMessage } from "./helpers/accounts";
import { noViolations } from "./helpers/axe";
import { expectNoSidewaysScroll } from "./helpers/site";
import { arriveAsNewVisitor, readTheForm } from "./helpers/visitor";

/**
 * W7 · Contact us, Complaints, Careers. Built ahead of the app on 17 Nov
 * 2026; live since 28 Nov 2026: each message is stored for the team's Admin
 * with a reference, a complaint with the day it should be resolved by.
 */
for (const [path, title, form, button] of [
  ["/contact", "Contact us.", "Send us a message", "Send message"],
  ["/complaints", "Complaints.", "Make a complaint", "Send complaint"],
  ["/careers", "Build a new financial system with us.", "No open roles right now.", "Send"],
] as const) {
  test.describe(path, () => {
    test("opens, and shows what to fix", async ({ page }) => {
      await page.goto(path);
      await expect(page.getByRole("heading", { level: 1, name: title })).toBeVisible();
      await expect(page.getByText(/open when Cyber X launches/)).toHaveCount(0);
      await expectNoSidewaysScroll(page);
      await noViolations(page);
      await page
        .getByRole("form", { name: form })
        .getByRole("button", { name: button, exact: true })
        .click();
      await expect(page.locator("main").getByRole("alert")).toContainText("need fixing");
      await noViolations(page);
    });

    test("sent: the Figma state, for review", async ({ page }) => {
      await page.goto(`${path}?preview=sent`);
      await expect(page.getByText(/^(CT|CMP|CR)-/)).toBeVisible();
      await noViolations(page);
    });
  });
}

async function fillContact(page: import("@playwright/test").Page, message: string) {
  await page.goto("/contact");
  await page.getByLabel("Your name").fill("Ada Obi");
  await page.getByLabel("Email or phone number").fill("ada@example.com");
  await page.getByLabel("What’s it about?").selectOption("payment");
  await page.getByLabel("Your message").fill(message);
}

test.describe("against the app's database", () => {
  test.skip(!hasDatabase, "needs the throwaway test database");

  test("a message is stored with its topic, and a reference the person keeps", async ({ page }) => {
    await arriveAsNewVisitor(page);
    await fillContact(page, "My payment is waiting. Why?");
    await readTheForm(page);
    await page.getByRole("button", { name: "Send message" }).click();
    await expect(page.getByRole("heading", { level: 1, name: "Message sent." })).toBeVisible();
    const reference = (await page.getByText(/^CT-[2-9A-HJ-NP-Z]{4}-\d{4}$/).textContent())!;
    await noViolations(page);
    expect(await storedMessage(reference)).toMatchObject({
      kind: "contact",
      name: "Ada Obi",
      reply: "ada@example.com",
      who: null,
      body: "My payment is waiting. Why?",
      details: { topic: "payment" },
      status: "open",
    });
  });

  test("a complaint: the reference, who it's from, and the day it should be resolved by", async ({
    page,
  }) => {
    await arriveAsNewVisitor(page);
    await page.goto("/complaints");
    await page.getByLabel("Your name").fill("Ada Obi");
    await page.getByLabel("Your alias or Cyber X ID").fill("@ada.obi");
    await page.getByLabel("Email or phone number").fill("0801 234 5678");
    await page.getByLabel("Reference (optional)").fill("DX-7741-0912");
    await page.getByLabel("What went wrong?").fill("I was charged twice for one transfer.");
    await readTheForm(page);
    await page.getByRole("button", { name: "Send complaint" }).click();
    await expect(
      page.getByRole("heading", { level: 1, name: "Complaint received." }),
    ).toBeVisible();
    await expect(page.getByText("We’ll reply within 3 days.")).toBeVisible();
    const reference = (await page.getByText(/^CMP-[2-9A-HJ-NP-Z]{4}-\d{4}$/).textContent())!;
    const shownDay = await page
      .getByText("We aim to resolve it by")
      .locator("xpath=following-sibling::*[1]")
      .textContent();
    await noViolations(page);

    const stored = await storedMessage(reference);
    expect(stored).toMatchObject({
      kind: "complaint",
      name: "Ada Obi",
      reply: "0801 234 5678",
      who: "@ada.obi",
      body: "I was charged twice for one transfer.",
      details: { reference: "DX-7741-0912" },
    });
    // 14 days, the country's complaint window, shown as a day in Lagos.
    const days = (stored!.resolveBy!.getTime() - Date.now()) / 86_400_000;
    expect(days).toBeGreaterThan(13.9);
    expect(days).toBeLessThanOrEqual(14);
    expect(shownDay).toBe(
      new Intl.DateTimeFormat("en-GB", {
        day: "numeric",
        month: "short",
        year: "numeric",
        timeZone: "Africa/Lagos",
      })
        .format(stored!.resolveBy!)
        .replace(/,/g, ""),
    );
  });

  test("an introduction is stored with its link", async ({ page }) => {
    await arriveAsNewVisitor(page);
    await page.goto("/careers");
    await page.getByLabel("Your name").fill("Ada Obi");
    await page.getByLabel("Email", { exact: true }).fill("ada@example.com");
    await page.getByLabel("What would you work on?").fill("Risk and fraud models for payments.");
    await page.getByLabel("A link to your work (optional)").fill("https://github.com/ada");
    await readTheForm(page);
    await page.getByRole("button", { name: "Send", exact: true }).click();
    await expect(
      page.getByRole("heading", { level: 1, name: "Thanks for introducing yourself." }),
    ).toBeVisible();
    const reference = (await page.getByText(/^CR-[2-9A-HJ-NP-Z]{4}-\d{4}$/).textContent())!;
    expect(await storedMessage(reference)).toMatchObject({
      kind: "careers",
      body: "Risk and fraud models for payments.",
      details: { link: "https://github.com/ada" },
    });
  });

  test("a sixth message in an hour from one visitor is paused, with what was typed kept", async ({
    page,
  }) => {
    test.slow();
    await arriveAsNewVisitor(page);
    for (let n = 1; n <= 5; n++) {
      await fillContact(page, `Message number ${n} from the same visitor.`);
      await readTheForm(page);
      await page.getByRole("button", { name: "Send message" }).click();
      await expect(page.getByRole("heading", { level: 1, name: "Message sent." })).toBeVisible();
    }
    await fillContact(page, "Message number 6 from the same visitor.");
    await readTheForm(page);
    await page.getByRole("button", { name: "Send message" }).click();
    await expect(page.getByRole("status")).toHaveText(
      /You’ve sent a few messages in a short time\. Please try again (at|on) /,
    );
    await expect(page.getByLabel("Your message")).toHaveValue(
      "Message number 6 from the same visitor.",
    );
    await noViolations(page);
  });
});
