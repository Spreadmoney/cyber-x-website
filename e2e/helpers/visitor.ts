import { randomInt } from "node:crypto";

import type { Page } from "@playwright/test";

/**
 * The website's public forms keep a limit per visitor, keyed by the network
 * address the proxy passes on (W4 checks, W7 messages). Each test that sends
 * a form arrives from an address of its own, so tests running side by side
 * never share a limit; the same address across a test is the same visitor.
 */
export async function arriveAsNewVisitor(page: Page): Promise<string> {
  const address = `10.${randomInt(1, 255)}.${randomInt(1, 255)}.${randomInt(1, 255)}`;
  await page.setExtraHTTPHeaders({ "x-forwarded-for": address });
  return address;
}

/** A person needs two seconds to read a form before the button counts (the bot check). */
export const readTheForm = (page: Page) => page.waitForTimeout(2_200);
