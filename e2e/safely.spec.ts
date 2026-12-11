import { expect, test, type Page } from "@playwright/test";

import { createSale, hasDatabase, markSent, saleStatus, walletBalance } from "./helpers/accounts";
import { noViolations } from "./helpers/axe";
import { APP_URL, expectNoSidewaysScroll } from "./helpers/site";
import { arriveAsNewVisitor, readTheForm } from "./helpers/visitor";

/**
 * W6 · Pay me safely without the app. Built ahead on 17 Nov 2026; live
 * since 28 Nov 2026 with the app's M9 and M18: a seller's link opened by
 * someone without the app, paying by (test) card, and the buyer's order
 * from the texted link, against a real test database.
 */
const PAYS = "4111 1111 1111 1111";
const DECLINED = "4000 0000 0000 0002";

/** Pays a link by card on the website, as a buyer at a test number would. */
async function payByCard(page: Page, link: string, card = PAYS) {
  await page.goto(`/s/${link}/card`);
  await page.getByLabel("Your name").fill("Bisi Adewale");
  await page.getByLabel("Your phone number").fill("0801 234 5678");
  await page.getByRole("button", { name: "Continue to secure payment" }).click();
  await page.getByLabel("Card number").fill(card);
  await page.getByLabel("Expiry (MM/YY)").fill("12/29");
  await page.getByLabel("Security code").fill("123");
  await readTheForm(page);
  await page.getByRole("button", { name: /^Pay ₦/ }).click();
}

test.describe("Pay me safely link (W6)", () => {
  test("a guessed link isn't real, and isn't indexed", async ({ page }) => {
    for (const path of ["/s/ZZZZ", "/p/zzzz", "/s/kemi7Q2mX9", "/o/b1s1Ord3rT0k3n"]) {
      await page.goto(path);
      await expect(
        page.getByRole("heading", { level: 1, name: "This isn’t a real Cyber X link." }),
      ).toBeVisible();
      await expect(page.locator('meta[name="robots"]')).toHaveAttribute("content", /noindex/);
    }
  });

  test("a guessed order code gives nothing away until a code is asked for", async ({ page }) => {
    test.skip(!hasDatabase, "needs the throwaway test database");
    await arriveAsNewVisitor(page);
    await page.goto("/o/ZZZZ");
    await expect(page.getByRole("heading", { level: 1, name: "Open your order." })).toBeVisible();
    await expect(page.locator('meta[name="robots"]')).toHaveAttribute("content", /noindex/);
    await noViolations(page);
    await page.getByRole("button", { name: "Text me a code" }).click();
    await expect(page.getByRole("status")).toHaveText(/can’t find an order for this link/);
  });

  test.describe("against the app's database", () => {
    test.skip(!hasDatabase, "needs the throwaway test database");

    test("the link shows who's selling and the price, at both addresses; a closed one takes nothing", async ({
      page,
    }) => {
      const sale = await createSale();
      for (const path of [`/s/${sale.link}`, `/p/${sale.link.toLowerCase()}`]) {
        await page.goto(path);
        await expect(
          page.getByRole("heading", { level: 1, name: "Pay Kemi safely." }),
        ).toBeVisible();
        await expect(page.getByText("₦18,500.00").first()).toBeVisible();
        await expect(page.getByText("Ankara fabric, 6 yards")).toBeVisible();
        await expect(page.getByText(/Verified/)).toBeVisible();
        await expect(page.getByRole("link", { name: "Pay with the Cyber X app" })).toHaveAttribute(
          "href",
          `${APP_URL}/p/${sale.link}`,
        );
      }
      await expectNoSidewaysScroll(page);
      await noViolations(page);
      const body = await page.content();
      expect(body).not.toContain(sale.seller.phone);
      expect(body).not.toContain(sale.seller.cyberxId);

      const gone = await createSale({ expired: true });
      await page.goto(`/s/${gone.link}`);
      await expect(
        page.getByRole("heading", { level: 1, name: "This link isn’t taking payments." }),
      ).toBeVisible();
      await page.goto(`/s/${gone.link}/card`);
      await expect(
        page.getByRole("heading", { level: 1, name: "This link isn’t taking payments." }),
      ).toBeVisible();
    });

    test("paid by test card: held, the order open at once, cancelled before it's sent", async ({
      page,
    }) => {
      const sale = await createSale();
      await arriveAsNewVisitor(page);
      await page.goto(`/s/${sale.link}`);
      await page.getByRole("link", { name: "Pay by card" }).click();
      await expect(
        page.getByRole("heading", { level: 1, name: "Pay ₦18,500.00 by card." }),
      ).toBeVisible();
      await noViolations(page);
      await payByCard(page, sale.link);

      await expect(
        page.getByRole("heading", { level: 1, name: "Your payment is held." }),
      ).toBeVisible();
      // Texts are off in the tests: the page itself is the link, and says so.
      await expect(page.getByText(/This page is your order’s link/)).toBeVisible();
      await expect(page.getByText(/\/o\/[0-9A-Z]{4}$/)).toBeVisible();
      await expect(page.getByText(sale.reference)).toBeVisible();
      expect(page.url()).toMatch(/\/o\/[0-9A-Z]{4}\?paid=1$/);
      expect(await saleStatus(sale)).toBe("paid");
      await noViolations(page);

      await page.getByRole("link", { name: "See my order" }).click();
      await expect(page.getByRole("heading", { level: 1, name: "Your order." })).toBeVisible();
      await expect(page.getByText("Paid and held")).toBeVisible();
      await noViolations(page);
      await page.getByRole("link", { name: "Cancel my order" }).click();
      await expect(
        page.getByRole("heading", { level: 1, name: "Cancel your order?" }),
      ).toBeVisible();
      await page.getByRole("link", { name: "Keep my order" }).click();
      await expect(page.getByRole("heading", { level: 1, name: "Your order." })).toBeVisible();
      await page.getByRole("link", { name: "Cancel my order" }).click();
      await page.getByRole("button", { name: "Cancel order" }).click();
      await expect(page.getByRole("heading", { level: 1, name: "Order cancelled." })).toBeVisible();
      await expect(page.getByText(/back to your card ending 1111/)).toBeVisible();
      expect(await saleStatus(sale)).toBe("returned");
      await noViolations(page);

      // The link now takes no more payments; the order page remembers.
      await page.goto(`/s/${sale.link}`);
      await expect(
        page.getByRole("heading", { level: 1, name: "This link isn’t taking payments." }),
      ).toBeVisible();
    });

    test("the declined test card charges nothing; a real card number is refused in the browser", async ({
      page,
    }) => {
      const sale = await createSale({ item: "Head tie", price: 500_000 });
      await arriveAsNewVisitor(page);
      await payByCard(page, sale.link, DECLINED);
      await expect(page.getByRole("status")).toHaveText(/declined this card. Nothing was charged/);
      expect(await saleStatus(sale)).toBe("open");

      const posted: string[] = [];
      page.on("request", (request) => {
        if (request.method() === "POST") posted.push(request.postData() ?? "");
      });
      await page.getByLabel("Card number").fill("5555 5555 5555 4444");
      await expect(page.getByText(/Only test cards work until/)).toBeVisible();
      await expect(page.getByRole("button", { name: /^Pay ₦/ })).toBeDisabled();
      expect(posted.join("")).not.toContain("5555555555554444");
    });

    test("sent, then it arrived: the seller is paid; the texted code opens the order in another browser", async ({
      page,
      browser,
    }) => {
      const sale = await createSale({ item: "Gele", price: 300_000, sendDays: 2 });
      const before = await walletBalance(sale.seller);
      await arriveAsNewVisitor(page);
      await payByCard(page, sale.link);
      await expect(
        page.getByRole("heading", { level: 1, name: "Your payment is held." }),
      ).toBeVisible();
      const orderUrl = page.url().replace(/\?paid=1$/, "");
      await markSent(sale);

      // The texted link, opened on another phone: the code first.
      const other = await browser.newContext();
      const phone = await other.newPage();
      await arriveAsNewVisitor(phone);
      await phone.goto(orderUrl);
      await expect(
        phone.getByRole("heading", { level: 1, name: "Open your order." }),
      ).toBeVisible();
      await noViolations(phone);
      await phone.getByRole("button", { name: "Text me a code" }).click();
      await expect(phone.getByText(/texted a 6-digit code to \+234 801 •••• 678/)).toBeVisible();
      await expect(phone.getByText(/Resend code in 0:4/)).toBeVisible();
      await phone.getByLabel("Enter the code").fill("000000");
      await phone.getByRole("button", { name: "Open my order" }).click();
      await expect(phone.getByRole("status")).toHaveText(/That code isn’t right/);
      const code = (await phone.getByText(/Your code is/).textContent())!.match(/\d{6}/)![0];
      await phone.getByLabel("Enter the code").fill(code);
      await phone.getByRole("button", { name: "Open my order" }).click();

      await expect(
        phone.getByRole("heading", { level: 1, name: "Your order is on its way." }),
      ).toBeVisible();
      await expect(phone.getByText(/dispatch rider/)).toBeVisible();
      await noViolations(phone);
      await phone.getByRole("link", { name: "It arrived" }).click();
      await expect(
        phone.getByRole("heading", { level: 1, name: "Did your order arrive?" }),
      ).toBeVisible();
      await noViolations(phone);
      await phone.getByRole("link", { name: "Not yet" }).click();
      await expect(
        phone.getByRole("heading", { level: 1, name: "Your order is on its way." }),
      ).toBeVisible();
      await phone.getByRole("link", { name: "It arrived" }).click();
      await phone.getByRole("button", { name: "Yes, it arrived" }).click();
      await expect(
        phone.getByRole("heading", { level: 1, name: "Kemi has been paid." }),
      ).toBeVisible();
      await expect(phone.getByText(sale.reference)).toBeVisible();
      await noViolations(phone);
      expect(await saleStatus(sale)).toBe("released");
      expect(await walletBalance(sale.seller)).toBe(before + 300_000);

      // The first browser sees the same.
      await page.goto(orderUrl);
      await expect(
        page.getByRole("heading", { level: 1, name: "Kemi has been paid." }),
      ).toBeVisible();
      await other.close();
    });

    test("something's wrong: the money stays held and the team is told", async ({ page }) => {
      const sale = await createSale({ item: "Agbada", price: 2_500_000 });
      await arriveAsNewVisitor(page);
      await payByCard(page, sale.link);
      await expect(
        page.getByRole("heading", { level: 1, name: "Your payment is held." }),
      ).toBeVisible();
      await markSent(sale, "Courier");
      await page.goto(page.url().replace(/\?paid=1$/, ""));
      await page.getByRole("link", { name: "Something’s wrong" }).click();
      await expect(page.getByRole("heading", { level: 1, name: "What’s wrong?" })).toBeVisible();
      await noViolations(page);
      await page.getByText("Damaged").click();
      await page.getByLabel("Tell us more (optional)").fill("The embroidery is torn.");
      await page.getByRole("button", { name: "Send to Cyber X" }).click();
      await expect(
        page.getByRole("heading", { level: 1, name: "We’ve got your report." }),
      ).toBeVisible();
      await expect(page.getByText(/stays held/)).toBeVisible();
      await noViolations(page);
      expect(await saleStatus(sale)).toBe("problem");
      // Back on the order: the report stays the screen.
      await page.goto(page.url().replace(/\?done=reported$/, ""));
      await expect(
        page.getByRole("heading", { level: 1, name: "We’ve got your report." }),
      ).toBeVisible();
    });
  });
});
