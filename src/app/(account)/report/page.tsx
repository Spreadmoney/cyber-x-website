import type { Metadata } from "next";

import { ReportFlow } from "@/components/report/ReportFlow";
import { readQuery } from "@/lib/content/query";
import { makeOnce, makeStamp } from "@/lib/forms/bot";
import { REPORT_PREVIEWS } from "@/lib/report/rules";

export const metadata: Metadata = {
  title: "Report a scam",
  description: "Tell us about a fake link, a fake receipt or someone pretending to be Cyber X.",
};

type Props = { searchParams: Promise<Record<string, string | string[] | undefined>> };

// The form carries a signed stamp of when it was served (the bot check), so
// the page is made per visit, never cached.
export const dynamic = "force-dynamic";

/** W7 (Figma Report a scam). ?preview=sent|not_live only where PAGE_PREVIEWS=on. */
export default async function ReportPage({ searchParams }: Props) {
  const asked = readQuery((await searchParams).preview);
  const preview =
    process.env.PAGE_PREVIEWS === "on" && Object.hasOwn(REPORT_PREVIEWS, asked)
      ? REPORT_PREVIEWS[asked as keyof typeof REPORT_PREVIEWS]
      : null;
  return <ReportFlow initial={preview ?? { step: "form" }} stamp={makeStamp()} once={makeOnce()} />;
}
