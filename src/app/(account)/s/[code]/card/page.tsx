import type { Metadata } from "next";

import { RequestPage } from "@/components/requests/RequestView";
import { CardPay } from "@/components/safely/CardPay";
import { LinkClosedScreen } from "@/components/safely/LinkScreens";
import { readAddresses } from "@/lib/env/addresses";
import { makeOnce, makeStamp } from "@/lib/forms/bot";
import { readLinkPage } from "@/lib/safely/read";

export const metadata: Metadata = {
  title: "Pay by card",
  robots: { index: false, follow: false },
  referrer: "no-referrer",
};

type Props = { params: Promise<{ code: string }> };

// The form carries a signed stamp of when it was served (the bot check), so
// the page is made per visit, never cached.
export const dynamic = "force-dynamic";

/** W6 (Figma Pay by card): your name and number, then the card (test cards only). */
export default async function PayByCardPage({ params }: Props) {
  const { view, cantReach } = await readLinkPage(decodeURIComponent((await params).code));
  if (view.state === "not_real") {
    const { appUrl } = readAddresses();
    return <RequestPage view={{ state: "not_real" }} appUrl={appUrl} cantReach={cantReach} />;
  }
  if (view.state === "closed") return <LinkClosedScreen />;
  return <CardPay view={view} stamp={makeStamp()} once={makeOnce()} />;
}
