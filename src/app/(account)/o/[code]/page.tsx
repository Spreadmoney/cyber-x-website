import type { Metadata } from "next";

import { RequestPage } from "@/components/requests/RequestView";
import { OpenOrder } from "@/components/safely/OpenOrder";
import { OrderScreen } from "@/components/safely/OrderScreens";
import { readQuery } from "@/lib/content/query";
import { readAddresses } from "@/lib/env/addresses";
import { FORM_NOTICES } from "@/lib/forms/rules";
import { readOrderPage } from "@/lib/safely/read";
import { SAFELY_LIVE, normaliseCode, screenFor } from "@/lib/safely/rules";

export const metadata: Metadata = {
  title: "Your order",
  robots: { index: false, follow: false },
  referrer: "no-referrer",
};

type Props = {
  params: Promise<{ code: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
};

// The order is read from this browser's cookie on every visit.
export const dynamic = "force-dynamic";

/**
 * W6 (Figma Open your order … Report received): the buyer's order, from the
 * texted link. Opened with the texted code, or at once in the browser that
 * paid; then the screen its state calls for.
 */
export default async function OrderPage({ params, searchParams }: Props) {
  const code = normaliseCode(decodeURIComponent((await params).code));
  const { appUrl } = readAddresses();
  if (!code || !SAFELY_LIVE) return <RequestPage view={{ state: "not_real" }} appUrl={appUrl} />;
  const { view, cantReach } = await readOrderPage(code);
  if (cantReach) return <RequestPage view={{ state: "not_real" }} appUrl={appUrl} cantReach />;
  if (!view) return <OpenOrder code={code} />;
  const query = await searchParams;
  const asked = {
    paid: readQuery(query.paid),
    step: readQuery(query.step),
    done: readQuery(query.done),
  };
  const notice = readQuery(query.notice) === "cant_reach" ? FORM_NOTICES.cantReach : undefined;
  const { websiteUrl } = readAddresses();
  return (
    <OrderScreen
      screen={screenFor(view, asked)}
      order={view}
      notice={notice}
      texted={readQuery(query.texted) === "1"}
      orderLink={`${websiteUrl}/o/${code}`}
    />
  );
}
