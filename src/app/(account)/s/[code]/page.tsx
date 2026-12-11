import type { Metadata } from "next";

import { RequestPage } from "@/components/requests/RequestView";
import { LinkScreen } from "@/components/safely/LinkScreens";
import { readAddresses } from "@/lib/env/addresses";
import { readLinkPage } from "@/lib/safely/read";

export const metadata: Metadata = {
  title: "Pay me safely",
  robots: { index: false, follow: false },
  referrer: "no-referrer",
};

type Props = { params: Promise<{ code: string }> };

/**
 * W6 (Figma Pay me safely link): the seller's link, opened by someone
 * without the app. Also answers at /p/<code>, the address the app prints.
 */
export default async function PayMeSafelyLinkPage({ params }: Props) {
  const { view, cantReach } = await readLinkPage(decodeURIComponent((await params).code));
  const { appUrl } = readAddresses();
  if (view.state === "not_real")
    return <RequestPage view={{ state: "not_real" }} appUrl={appUrl} cantReach={cantReach} />;
  return <LinkScreen view={view} appUrl={appUrl} />;
}
