import type { ReactNode } from "react";

import { DataRow, Note, PageHero, Steps, TYPE } from "@/components/kit/Kit";
import { ButtonLink } from "@/components/site/Button";
import { Icon } from "@/components/site/Icon";
import { initials } from "@/lib/requests/rules";
import { appLinkUrl, cardPath, dayWords, type LinkView, type Seller } from "@/lib/safely/rules";
import { href } from "@/lib/site/routes";

/** The seller's link (W6; Figma Pay me safely link), and a link that's closed. */

export function Mark({ tone, children }: { tone: "ok" | "info" | "warn"; children?: ReactNode }) {
  const look = { ok: "bg-[#dff3ec]", info: "bg-info-bg", warn: "bg-[#fdf0d5]" }[tone];
  return (
    <span
      aria-hidden="true"
      className={`flex size-14 items-center justify-center rounded-full lg:size-[60px] ${look}`}
    >
      {children ?? <Icon name="check" className="size-[25px]" />}
    </span>
  );
}

export const Tag = ({ children }: { children: ReactNode }) => (
  <p className={`${TYPE.cap} text-muted-fg`}>{children}</p>
);

export const getTheApp = (
  <ButtonLink href={href("getTheApp")} variant="soft">
    Get Cyber X for next time
  </ButtonLink>
);

/** Kemi Adebayo, @kemi.fabrics · Verified, with her record (on the blue panel). */
function SellerCard({ seller }: { seller: Seller }) {
  return (
    <div className="w-full rounded-[20px] border border-white/50 bg-white/14 p-4 shadow-[0_12px_32px_rgba(10,23,77,0.18)]">
      <div className="flex items-center gap-3 pb-2">
        <span
          aria-hidden="true"
          className={`flex size-11 shrink-0 items-center justify-center rounded-full bg-white/18 ${TYPE.lab} text-white`}
        >
          {initials(seller.name)}
        </span>
        <span className="flex min-w-0 flex-col gap-0.5">
          <span className={`${TYPE.h4} text-white`}>{seller.name}</span>
          <span className={`${TYPE.cap} text-white/82`}>
            {seller.alias ? `@${seller.alias}` : "Cyber X seller"}
            {seller.verified ? " · Verified" : ""}
          </span>
        </span>
      </div>
      <DataRow dark label="On Cyber X since" value={seller.since} />
      <DataRow dark label="Protected sales" value={String(seller.sales)} />
      <DataRow
        dark
        label="Scam reports"
        value={
          seller.reports === 0 ? (
            <span className="text-[#c8f7e1]">None</span>
          ) : (
            <span className="text-[#ffd9a8]">{seller.reports}</span>
          )
        }
      />
    </div>
  );
}

export function LinkClosedScreen() {
  return (
    <PageHero
      tone="paper"
      crumb={<Mark tone="info" />}
      title="This link isn’t taking payments."
      sub="The seller has closed it, it has been paid, or its week ran out. Ask the seller for a new link before you pay anything."
      card={
        <div className="flex flex-col gap-4">
          <Note tone="grey" icon="lock">
            Never pay for a Pay me safely order any other way: not by transfer, not by cash, not by
            another link sent in a chat.
          </Note>
          {getTheApp}
        </div>
      }
    />
  );
}

export function LinkScreen({ view, appUrl }: { view: LinkView; appUrl: string }) {
  if (view.state !== "open") return <LinkClosedScreen />;
  const { seller } = view;
  return (
    <PageHero
      tag="Pay me safely"
      title={`Pay ${seller.first} safely.`}
      sub="Your money is held until your order arrives."
      after={<SellerCard seller={seller} />}
      card={
        <div className="flex flex-col gap-4">
          <div className="flex flex-col gap-2">
            <p className={`${TYPE.cap} text-muted-fg`}>You’re paying for</p>
            <p className="text-[21px] leading-[1.3] font-medium">{view.item}</p>
            <p className="text-[40px] leading-[1.1] font-medium tracking-[-0.4px]">{view.amount}</p>
            <p className={`${TYPE.small} text-muted-fg`}>
              {seller.first} sends it {dayWords(view.sendDays)} of your payment.
            </p>
          </div>
          <Steps
            items={[
              ["Your money is held.", `It doesn’t go to ${seller.first} yet.`],
              [`${seller.first} sees “Payment secured”`, "and sends your order."],
              ["You confirm it arrived", `then ${seller.first} is paid.`],
            ]}
          />
          <Note tone="green">If it isn’t sent in time, your money comes back to you.</Note>
          <ButtonLink href={appLinkUrl(appUrl, view.code)} variant="primary">
            Pay with the Cyber X app
          </ButtonLink>
          <ButtonLink href={cardPath(view.code)} variant="soft">
            Pay by card
          </ButtonLink>
          <p className={`${TYPE.cap} text-muted-fg text-center`}>
            Reference {view.reference}. Test: the card partner is simulated for now.
          </p>
        </div>
      }
    />
  );
}
