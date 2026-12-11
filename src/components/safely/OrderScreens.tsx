import { FIELD } from "@/components/auth/Fields";
import { DataRow, Note, PageHero, Steps, TYPE } from "@/components/kit/Kit";
import { ButtonLink, buttonClass } from "@/components/site/Button";
import { Icon } from "@/components/site/Icon";
import { initials } from "@/lib/requests/rules";
import { actOnOrder } from "@/lib/safely/actions";
import {
  PROBLEMS,
  orderPath,
  type OrderScreen as ScreenName,
  type OrderView,
} from "@/lib/safely/rules";

import { Mark, getTheApp } from "./LinkScreens";

/**
 * The buyer's order (W6; Figma Payment held … Report received): what the
 * page shows once the order is open in this browser. Buttons that change
 * the order post to the server; the rest are links between the screens.
 */

/** The order's progress: done, now, next (Figma order timeline). */
function Timeline({ items }: { items: readonly (readonly [string, string, boolean])[] }) {
  return (
    <ol className="flex flex-col gap-3.5">
      {items.map(([title, detail, done]) => (
        <li key={title} className="flex gap-3.5">
          <span
            aria-hidden="true"
            className={`mt-0.5 flex size-6 shrink-0 items-center justify-center rounded-full ${done ? "bg-[#dff3ec]" : "border-[1.5px] border-[#c9d0dc] bg-white"}`}
          >
            {done ? <Icon name="check-small" className="size-3.5" /> : null}
          </span>
          <span className="flex flex-col gap-0.5">
            <span className={TYPE.h4}>
              {title}
              {done ? <span className="sr-only"> (done)</span> : null}
            </span>
            <span className={`${TYPE.small} text-muted-fg`}>{detail}</span>
          </span>
        </li>
      ))}
    </ol>
  );
}

function OrderHead({ order }: { order: OrderView }) {
  return (
    <div className="flex flex-col gap-3">
      <h2 className={`${TYPE.h4} lg:text-[21px]`}>{order.item}</h2>
      <div className="flex items-center gap-2.5">
        <span
          aria-hidden="true"
          className={`bg-avatar text-deep flex size-8 items-center justify-center rounded-full ${TYPE.cap} font-medium`}
        >
          {initials(order.seller.name)}
        </span>
        <span className={`${TYPE.small} text-muted-fg`}>
          From {order.seller.name}
          {order.seller.alias ? ` · @${order.seller.alias}` : ""}
        </span>
      </div>
      <DataRow line label="Held by Cyber X" value={order.amount} />
    </div>
  );
}

/** A button that changes the order: cancel, It arrived. */
function Act({
  order,
  what,
  variant,
  children,
}: {
  order: OrderView;
  what: "cancel" | "confirm";
  variant: "primary" | "danger";
  children: string;
}) {
  return (
    <form action={actOnOrder} className="flex flex-col">
      <input type="hidden" name="order" value={order.code} />
      <input type="hidden" name="what" value={what} />
      <button type="submit" className={buttonClass(variant)}>
        {children}
      </button>
    </form>
  );
}

export function OrderScreen({
  screen,
  order,
  notice,
  texted = false,
  orderLink,
}: {
  screen: ScreenName;
  order: OrderView;
  notice?: string;
  /** The order's link went by text to the number that paid (a provider is set up). */
  texted?: boolean;
  /** The order's full address, to keep when no text went. */
  orderLink?: string;
}) {
  const { seller } = order;
  const here = orderPath(order.code);
  switch (screen) {
    case "held":
      return (
        <PageHero
          tone="paper"
          crumb={<Mark tone="ok" />}
          title="Your payment is held."
          sub={`${seller.first} has been told “Payment secured” and can now send your order.`}
          card={
            <div className="flex flex-col gap-4">
              <p className="text-[40px] leading-[1.1] font-medium tracking-[-0.4px]">
                {order.amount}
              </p>
              <h2 className={TYPE.h4}>What happens next</h2>
              <Steps
                items={[
                  texted
                    ? [`We’ve texted your order’s link to ${order.maskedPhone}.`]
                    : [
                        "This page is your order’s link. Keep it.",
                        orderLink ? (
                          <span className="font-mono break-all">{orderLink}</span>
                        ) : undefined,
                      ],
                  [
                    "When your order arrives, open the link and tap “It arrived”.",
                    `${seller.first} is paid then.`,
                  ],
                  [
                    `If ${seller.first} doesn’t send it by ${order.shipBy}, your money goes back to your card.`,
                  ],
                ]}
              />
              <DataRow line label="Reference" value={order.reference} mono />
              <ButtonLink href={here} variant="primary">
                See my order
              </ButtonLink>
              {getTheApp}
            </div>
          }
        />
      );
    case "waiting":
      return (
        <PageHero
          tone="paper"
          title="Your order."
          sub={`${seller.first} has your payment secured and is getting it ready.`}
          card={
            <div className="flex flex-col gap-4">
              <OrderHead order={order} />
              <Timeline
                items={[
                  ["Paid and held", order.paidAt, true],
                  [`${seller.first} sends it`, `By ${order.shipBy}`, false],
                  ["You confirm it arrived", `Then ${seller.first} is paid`, false],
                ]}
              />
              {notice ? (
                <Note tone="amber">
                  <span role="status">{notice}</span>
                </Note>
              ) : null}
              <Note tone="grey">
                You can cancel until {seller.first} sends it. If it isn’t sent by {order.shipBy},
                your money goes back to your card by itself.
              </Note>
              <ButtonLink href={orderPath(order.code, "step=cancel")} variant="soft">
                Cancel my order
              </ButtonLink>
            </div>
          }
        />
      );
    case "cancel":
      return (
        <PageHero
          tone="paper"
          title="Cancel your order?"
          sub={`${order.amount} goes back to your card and ${seller.first} is told. It can take a few days to show, depending on your bank.`}
          card={
            <div className="flex flex-col gap-4">
              <div>
                <DataRow label="Order" value={order.item} />
                <DataRow line label="Back to your card" value={order.amount} />
              </div>
              <Act order={order} what="cancel" variant="danger">
                Cancel order
              </Act>
              <ButtonLink href={here} variant="soft">
                Keep my order
              </ButtonLink>
            </div>
          }
        />
      );
    case "cancelled":
      return (
        <PageHero
          tone="paper"
          crumb={<Mark tone="info" />}
          title={
            order.settled === "not_sent" ? "Your money is on its way back." : "Order cancelled."
          }
          sub={
            order.settled === "not_sent"
              ? `${seller.first} didn’t send it by ${order.shipBy}, so your payment is going back to your card. It can take a few days to show, depending on your bank.`
              : `${seller.first} has been told. It can take a few days to show in your bank account, depending on your bank.`
          }
          card={
            <div className="flex flex-col gap-4">
              <p>
                <span className="block text-[40px] leading-[1.1] font-medium tracking-[-0.4px]">
                  {order.amount}
                </span>
                <span className={`${TYPE.small} text-muted-fg`}>
                  is on its way back to your card ending {order.cardLast4}
                </span>
              </p>
              <DataRow line label="Reference" value={order.reference} mono />
              {getTheApp}
            </div>
          }
        />
      );
    case "sent":
      return (
        <PageHero
          tone="paper"
          title="Your order is on its way."
          sub={`Tell us when it arrives, and ${seller.first} is paid.`}
          card={
            <div className="flex flex-col gap-4">
              <OrderHead order={order} />
              <Timeline
                items={[
                  ["Paid and held", order.paidAt, true],
                  [
                    `Sent by ${seller.first}`,
                    `${order.sentAt ?? "Sent"}${order.sentHow ? ` · ${order.sentHow.toLowerCase()}` : ""}`,
                    true,
                  ],
                  ["You confirm it arrived", `${seller.first} is paid when you do`, false],
                ]}
              />
              {notice ? (
                <Note tone="amber">
                  <span role="status">{notice}</span>
                </Note>
              ) : null}
              {order.confirmBy ? (
                <p className={`${TYPE.cap} text-muted-fg`}>
                  If you don’t reply by {order.confirmBy}, {seller.first} is paid.
                </p>
              ) : null}
              <ButtonLink href={orderPath(order.code, "step=arrived")} variant="primary">
                It arrived
              </ButtonLink>
              <ButtonLink href={orderPath(order.code, "step=problem")} variant="soft">
                Something’s wrong
              </ButtonLink>
            </div>
          }
        />
      );
    case "did_it_arrive":
      return (
        <PageHero
          tone="paper"
          title="Did your order arrive?"
          sub={`${seller.first} will be paid ${order.amount} straight away. Only say yes if you have it and it’s what you ordered.`}
          card={
            <div className="flex flex-col gap-4">
              <Note tone="amber">You can’t undo this.</Note>
              <Act order={order} what="confirm" variant="primary">
                Yes, it arrived
              </Act>
              <ButtonLink href={here} variant="soft">
                Not yet
              </ButtonLink>
            </div>
          }
        />
      );
    case "paid":
      return (
        <PageHero
          tone="paper"
          crumb={<Mark tone="ok" />}
          title={`${seller.first} has been paid.`}
          sub={`Thanks for confirming, ${order.buyerFirst}. Your order is complete.`}
          card={
            <div className="flex flex-col gap-4">
              <div>
                <DataRow label={`Paid to ${seller.first}`} value={order.amount} />
                <DataRow line label="For" value={order.item} />
                <DataRow line label="Reference" value={order.reference} mono />
              </div>
              {getTheApp}
            </div>
          }
        />
      );
    case "whats_wrong":
      return (
        <PageHero
          tone="paper"
          title="What’s wrong?"
          sub={`Your money stays held while we look into it. ${seller.first} is told and can reply.`}
          card={
            <form action={actOnOrder} className="flex flex-col gap-4" aria-label="What’s wrong?">
              <input type="hidden" name="order" value={order.code} />
              <input type="hidden" name="what" value="problem" />
              <fieldset className="flex flex-col gap-2">
                <legend className="sr-only">What’s wrong?</legend>
                {PROBLEMS.map(([value, reason], i) => (
                  <label
                    key={value}
                    className="has-checked:border-accent has-checked:bg-info-bg/40 has-focus-visible:outline-accent flex min-h-12 cursor-pointer items-center gap-3 rounded-[14px] border border-[#d5dce8] bg-white px-4 py-3 text-base has-focus-visible:outline-2 has-focus-visible:outline-solid lg:text-[15px]"
                  >
                    <input
                      type="radio"
                      name="problem"
                      value={value}
                      defaultChecked={i === 0}
                      className="checked:border-accent size-5 shrink-0 appearance-none rounded-full border border-[#c9d0dc] bg-white outline-none checked:border-[6px]"
                    />
                    {reason}
                  </label>
                ))}
              </fieldset>
              <label className="flex flex-col gap-1.5">
                <span className="text-[13px] leading-[1.2] font-medium">
                  Tell us more (optional)
                </span>
                <textarea
                  name="words"
                  rows={3}
                  maxLength={280}
                  placeholder="What you got, and what you expected."
                  className={`${FIELD} h-auto min-h-24 py-3.5`}
                />
              </label>
              <button type="submit" className={buttonClass("primary")}>
                Send to Cyber X
              </button>
              <ButtonLink href={here} variant="soft">
                Back to my order
              </ButtonLink>
            </form>
          }
        />
      );
    case "report_received":
      return (
        <PageHero
          tone="paper"
          crumb={<Mark tone="ok" />}
          title="We’ve got your report."
          sub={`Your ${order.amount} stays held.`}
          card={
            <div className="flex flex-col gap-4">
              <DataRow label="Reference" value={order.reference} mono />
              <Note tone="grey">
                Our team looks at every report, tells {seller.first}, and decides where the money
                goes. Keep what you received and its packaging until this is settled.
              </Note>
              {getTheApp}
            </div>
          }
        />
      );
  }
}
