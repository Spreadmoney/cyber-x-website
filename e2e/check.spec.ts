import { expect, test } from "@playwright/test";

import { createSentPayment, hasDatabase } from "./helpers/accounts";
import { noViolations } from "./helpers/axe";
import { expectNoSidewaysScroll } from "./helpers/site";

/**
 * W4 · Check a payment, live (28 Nov 2026). A payment made the app's way
 * checks as real; a changed amount or reference doesn't; the Figma states
 * can also be reviewed through previews (PAGE_PREVIEWS=on, never live).
 *
 * The form carries a stamp of when it was served: a person needs two seconds
 * to read it, so each check waits that long before pressing the button.
 */
async function check(page: import("@playwright/test").Page, reference: string, amount: string) {
  await page.goto("/check");
  await page.getByLabel("Reference").fill(reference);
  await page.getByLabel("Amount").fill(amount);
  await page.waitForTimeout(2_200);
  await page.getByRole("button", { name: "Check payment" }).click();
}

test.describe("Check a payment (W4)", () => {
  test("asks for the reference and amount, and says what to fix", async ({ page }) => {
    await page.goto("/check");
    await expect(page.getByRole("heading", { level: 1, name: "Check a payment." })).toBeVisible();
    await expect(page.getByText(/go live/)).toHaveCount(0);
    await expectNoSidewaysScroll(page);
    await noViolations(page);
    await page.getByRole("button", { name: "Check payment" }).click();
    await expect(page.getByLabel("Reference")).toHaveAttribute("aria-invalid", "true");
    await expect(
      page.getByText("Enter the amount from the receipt, like ₦25,000.00."),
    ).toBeVisible();
    await noViolations(page);
  });

  test("a form sent back at once is asked to try again, keeping what was typed", async ({
    page,
  }) => {
    await page.goto("/check");
    await page.getByLabel("Reference").fill("DX-7741-0912");
    await page.getByLabel("Amount").fill("25,000");
    // A stamp served this instant, as a script that fetched the form and
    // posted it straight back would carry.
    const fresh = /name="served" value="([^"]+)"/.exec(
      await (await page.request.get("/check")).text(),
    );
    await page.locator('input[name="served"]').evaluate((el, value) => {
      (el as HTMLInputElement).value = value;
    }, fresh![1]!);
    await page.getByRole("button", { name: "Check payment" }).click();
    await expect(page.getByRole("status")).toHaveText(/That was quick/);
    await expect(page.getByLabel("Reference")).toHaveValue("DX-7741-0912");
  });

  test.describe("against the app's database", () => {
    test.skip(!hasDatabase, "needs the throwaway test database");

    test("a payment made in the app checks as real; a changed amount or reference fails", async ({
      page,
    }) => {
      const paid = await createSentPayment();
      await check(page, paid.reference.toLowerCase(), "25000");
      await expect(
        page.getByRole("heading", { level: 1, name: "This payment is real." }),
      ).toBeVisible();
      await expect(page.getByText("Ayora O.")).toBeVisible();
      await expect(page.getByText("Maryam B.")).toBeVisible();
      await expect(page.getByText("₦25,000.00")).toBeVisible();
      // Never the full names, aliases, IDs or numbers.
      const text = await page.locator("main").innerText();
      for (const secret of [
        "Okafor",
        "Bello",
        paid.payer.alias,
        paid.payee.alias,
        paid.payer.cyberxId,
        paid.payee.cyberxId,
      ]) {
        expect(text).not.toContain(secret);
      }
      await noViolations(page);

      await check(page, paid.reference, "25,001");
      await expect(
        page.getByRole("heading", { level: 1, name: "We can’t find this payment." }),
      ).toBeVisible();
      await expect(page.getByText(/this receipt may be fake/)).toBeVisible();
      await expect(page.getByText("Ayora O.")).toHaveCount(0);
      await noViolations(page);

      await check(page, "DX-0000-0000", "25,000");
      await expect(
        page.getByRole("heading", { level: 1, name: "We can’t find this payment." }),
      ).toBeVisible();

      // A held payment isn't finished: not found yet.
      await check(page, paid.heldReference, "1,200");
      await expect(
        page.getByRole("heading", { level: 1, name: "We can’t find this payment." }),
      ).toBeVisible();
      await page.getByRole("button", { name: "Check again" }).click();
      await expect(page.getByLabel("Reference")).toHaveValue(paid.heldReference);
    });
  });

  for (const [preview, title] of [
    ["real", "This payment is real."],
    ["not_found", "We can’t find this payment."],
    ["paused", "Too many checks for now."],
  ] as const) {
    test(`${preview}: the Figma state, for review`, async ({ page }) => {
      await page.goto(`/check?preview=${preview}`);
      await expect(page.getByRole("heading", { level: 1, name: title })).toBeVisible();
      await expectNoSidewaysScroll(page);
      await noViolations(page);
    });
  }

  test("Security and the help articles link here", async ({ page }) => {
    await page.goto("/help/is-this-payment-real");
    const link = page.locator("main a[href='/check']").first();
    await expect(link).toBeVisible();
  });
});
