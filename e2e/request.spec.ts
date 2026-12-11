import { expect, test } from "@playwright/test";

import { createSharedCode, expireCode, hasDatabase, retireCode } from "./helpers/accounts";
import { noViolations } from "./helpers/axe";
import { expectNoSidewaysScroll } from "./helpers/site";

/**
 * W5 · Payment request links, live (28 Nov 2026). What the app shares is a
 * payment code's link (/c/CX-7K2B-1509); the website answers at /r/<code>
 * and /c/<code> with who is asking and the state, never the amount. The
 * Figma states can also be reviewed through previews (PAGE_PREVIEWS=on,
 * never live).
 */
test.describe("Payment request link (W5)", () => {
  for (const code of ["k7Q2mX9pLw", "not-a-code!", "x", "CX-ZZZZ-0000"]) {
    test(`${code}: isn't a real link, and isn't indexed`, async ({ page }) => {
      await page.goto(`/r/${encodeURIComponent(code)}`);
      await expect(
        page.getByRole("heading", { level: 1, name: "This isn’t a real Cyber X link." }),
      ).toBeVisible();
      await expect(page.locator("meta[name='robots']")).toHaveAttribute("content", /noindex/);
      await noViolations(page);
    });
  }

  test.describe("against the app's database", () => {
    test.skip(!hasDatabase, "needs the throwaway test database");

    test("a code made in the app shows who is asking, at both addresses, never the amount", async ({
      page,
    }) => {
      const code = await createSharedCode();
      for (const path of [`/c/${code.reference}`, `/r/${code.reference.toLowerCase()}`]) {
        await page.goto(path);
        await expect(
          page.getByRole("heading", { level: 1, name: "Chidi is asking for a payment." }),
        ).toBeVisible();
        await expect(page.getByText(`@${code.owner.alias} · Verified`)).toBeVisible();
        await expect(page.locator("main")).not.toContainText("₦");
        await expect(page.locator("main")).not.toContainText("500");
        await expect(page.locator("main")).not.toContainText("Market stall");
        await expect(page.locator("main")).not.toContainText(code.owner.cyberxId);
        await expect(page.getByText("Sent to")).toHaveCount(0);
      }
      const open = page.getByRole("link", { name: "Open in the Cyber X app" });
      await expect(open).toHaveAttribute("href", new RegExp(`/c/${code.reference}$`));
      await expect(page.locator("main").getByRole("link", { name: /Get the app/ })).toHaveAttribute(
        "href",
        "/get-the-app",
      );
      await expectNoSidewaysScroll(page);
      await noViolations(page);
    });

    test("cancelled and expired, from real codes", async ({ page }) => {
      const cancelled = await createSharedCode({ name: "Funke Bakare", lastsHours: 12 });
      await retireCode(cancelled);
      await page.goto(`/r/${cancelled.reference}`);
      await expect(
        page.getByRole("heading", { level: 1, name: "Funke cancelled this request." }),
      ).toBeVisible();
      await expect(page.locator("main")).not.toContainText("₦");
      await noViolations(page);

      const expired = await createSharedCode({ name: "Tunde Adeyemi", lastsHours: 1 });
      await expireCode(expired);
      await page.goto(`/r/${expired.reference}`);
      await expect(
        page.getByRole("heading", { level: 1, name: "This request has expired." }),
      ).toBeVisible();
      await expect(page.getByText("Tunde Adeyemi").first()).toBeVisible();
    });
  });

  for (const [preview, title] of [
    ["open", "Chidi sent you a request."],
    ["paid", "Paid in full."],
    ["expired", "This request has expired."],
    ["cancelled", "Chidi cancelled this request."],
  ] as const) {
    test(`${preview}: the Figma state, never with an amount`, async ({ page }) => {
      await page.goto(`/r/CX-7K2B-1509?preview=${preview}`);
      await expect(page.getByRole("heading", { level: 1, name: title })).toBeVisible();
      await expect(page.locator("main")).not.toContainText("₦");
      await expectNoSidewaysScroll(page);
      await noViolations(page);
    });
  }
});
