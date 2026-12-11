import type { Metadata } from "next";

import { MessagePage } from "@/components/forms/MessagePage";
import { CONTACT } from "@/components/forms/pages";
import { readQuery } from "@/lib/content/query";
import { makeOnce, makeStamp } from "@/lib/forms/bot";
import { messagePreview } from "@/lib/messages/rules";

export const metadata: Metadata = {
  title: "Contact us",
  description: "Freeze your account, report a scam, or send us a message.",
};

type Props = { searchParams: Promise<Record<string, string | string[] | undefined>> };

// The form carries a signed stamp of when it was served (the bot check), so
// the page is made per visit, never cached.
export const dynamic = "force-dynamic";

/** W7 (Figma Contact us, Message sent). */
export default async function ContactPage({ searchParams }: Props) {
  const preview = messagePreview(
    "contact",
    readQuery((await searchParams).preview),
    process.env.PAGE_PREVIEWS,
  );
  return (
    <MessagePage
      kind="contact"
      initial={preview ?? { step: "form" }}
      stamp={makeStamp()}
      once={makeOnce()}
      hero={CONTACT.hero}
      formTitle="Send us a message"
      aside={CONTACT.aside}
    />
  );
}
