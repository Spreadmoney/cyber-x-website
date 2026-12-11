import type { Metadata } from "next";

import { CheckFlow } from "@/components/check/CheckFlow";
import { CHECKS_LIVE, previewOf } from "@/lib/check/rules";
import { readQuery } from "@/lib/content/query";
import { makeStamp } from "@/lib/forms/bot";

export const metadata: Metadata = {
  title: "Check a payment",
  description: "Got a receipt or a payment alert? Check it’s real before you hand anything over.",
};

type Props = { searchParams: Promise<Record<string, string | string[] | undefined>> };

// The form carries a signed stamp of when it was served (the bot check), so
// the page is made per visit, never cached.
export const dynamic = "force-dynamic";

/**
 * W4 (Figma Check a payment, Real, Not found). ?preview=real|not_found|
 * not_live|paused shows a state with the Figma example, only where
 * PAGE_PREVIEWS=on.
 */
export default async function CheckPage({ searchParams }: Props) {
  const preview = previewOf(readQuery((await searchParams).preview), process.env.PAGE_PREVIEWS);
  return <CheckFlow initial={preview ?? { step: "form" }} live={CHECKS_LIVE} stamp={makeStamp()} />;
}
