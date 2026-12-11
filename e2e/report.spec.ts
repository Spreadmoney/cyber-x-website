import { expect, test } from "@playwright/test";

import { hasDatabase, storedMessage } from "./helpers/accounts";
import { noViolations } from "./helpers/axe";
import { expectNoSidewaysScroll } from "./helpers/site";
import { arriveAsNewVisitor, readTheForm } from "./helpers/visitor";

/**
 * W7 · Report a scam. Built ahead of the app on 17 Nov 2026; live since
 * 28 Nov 2026: a report is stored for the team's Admin with a reference.
 */
test.describe("Report a scam (W7)", () => {
  test("asks what happened, shows what to fix, and keeps what was typed", async ({ page }) => {
    await page.goto("/report");
    await expect(page.getByRole("heading", { level: 1, name: "Report a scam." })).toBeVisible();
    await expect(page.getByText(/nothing sent here reaches our team/)).toHaveCount(0);
    await expect(page.getByRole("link", { name: "Freeze my account" })).toBeVisible();
    await expectNoSidewaysScroll(page);
    await noViolations(page);
    await page.getByLabel("Tell us what happened").fill("Short");
    await page.getByRole("button", { name: "Send report" }).click();
    await expect(page.locator("main").getByRole("alert")).toContainText("Three things need fixing");
    await expect(page.getByLabel("Tell us what happened")).toHaveValue("Short");
    await noViolations(page);
  });

  test("a form sent back at once is a script: turned back, nothing lost", async ({ page }) => {
    await page.goto("/report");
    await page.getByText("A fake payment link or receipt").click();
    await page.getByLabel("When did it happen?").fill("2026-11-10");
    await page.getByLabel("Tell us what happened").fill("A receipt for a payment that never came.");
    // A stamp served this instant, as a script that fetched the form and
    // posted it straight back would carry.
    const fresh = /name="served" value="([^"]+)"/.exec(
      await (await page.request.get("/report")).text(),
    );
    await page.locator('input[name="served"]').evaluate((el, value) => {
      (el as HTMLInputElement).value = value;
    }, fresh![1]!);
    await page.getByRole("button", { name: "Send report" }).click();
    await expect(page.getByRole("status")).toHaveText(/That was quick/);
    await expect(page.getByLabel("Tell us what happened")).toHaveValue(
      "A receipt for a payment that never came.",
    );
  });

  test.describe("against the app's database", () => {
    test.skip(!hasDatabase, "needs the throwaway test database");

    test("a report is stored for the team, with a reference the person keeps", async ({ page }) => {
      await arriveAsNewVisitor(page);
      await page.goto("/report");
      await page.getByText("Someone pretending to be Cyber X").click();
      await page.getByLabel("Alias, Cyber X ID or reference (optional)").fill("@kemi.fabrics");
      await page.getByLabel("When did it happen?").fill("2026-11-10");
      await page
        .getByLabel("Tell us what happened")
        .fill("They called saying they were Cyber X support and asked for a code.");
      await page.getByLabel("How can we reply? (optional)").fill("ada@example.com");
      await readTheForm(page);
      await page.getByRole("button", { name: "Send report" }).click();
      await expect(page.getByRole("heading", { level: 1, name: "Report sent." })).toBeVisible();
      const reference = (await page.getByText(/^SCM-[2-9A-HJ-NP-Z]{4}-\d{4}$/).textContent())!;
      await noViolations(page);

      expect(await storedMessage(reference)).toEqual({
        kind: "scam_report",
        name: null,
        reply: "ada@example.com",
        who: "@kemi.fabrics",
        body: "They called saying they were Cyber X support and asked for a code.",
        details: { what: "impostor", when: "2026-11-10" },
        status: "open",
        resolveBy: null,
      });
    });
  });

  test("sent: the Figma state, for review", async ({ page }) => {
    await page.goto("/report?preview=sent");
    await expect(page.getByRole("heading", { level: 1, name: "Report sent." })).toBeVisible();
    await noViolations(page);
  });
});
