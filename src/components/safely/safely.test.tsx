import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";

vi.mock("next/navigation", () => ({ usePathname: () => "/s/K7M2" }));
const actions = vi.hoisted(() => ({
  payByCard: vi.fn(),
  openOrder: vi.fn(),
  actOnOrder: vi.fn(),
}));
vi.mock("@/lib/safely/actions", () => actions);

import { TEST_CARDS } from "@/lib/safely/card";
import { linkView, orderView, type LinkRow, type OrderRow } from "@/lib/safely/rules";

import { CardPay } from "./CardPay";
import { LinkScreen } from "./LinkScreens";
import { OpenOrder } from "./OpenOrder";
import { OrderScreen } from "./OrderScreens";

const link = linkView("K7M2", {
  outcome: "open",
  reference: "CX-K7M2-1509",
  item: "Ankara fabric, 6 yards",
  price: 1_850_000,
  sendDays: 3,
  sellerName: "Kemi Adebayo",
  sellerAlias: "kemi.fabrics",
  verified: true,
  joinedAt: new Date("2026-03-04T10:00:00Z"),
  protectedSales: 31,
  reports: 0,
} satisfies LinkRow);
const open = link as Extract<typeof link, { state: "open" }>;

const row: OrderRow = {
  orderCode: "8QK3",
  reference: "CX-K7M2-1509",
  item: "Ankara fabric, 6 yards",
  price: 1_850_000,
  buyerName: "Bisi Adewale",
  phone: "+2348123456789",
  cardLast4: "1111",
  sellerName: "Kemi Adebayo",
  sellerAlias: "kemi.fabrics",
  status: "paid",
  settled: null,
  paidAt: new Date("2026-11-15T09:05:00Z"),
  shipBy: new Date("2026-11-18T09:05:00Z"),
  sentAt: null,
  sentHow: null,
  confirmBy: null,
};
const order = orderView(row, "+234 812 •••• 789");

describe("Pay me safely screens (W6)", () => {
  it("the link: who's selling, the price, how the money is held, two ways to pay", () => {
    render(<LinkScreen view={link} appUrl="https://app.example" />);
    expect(screen.getByRole("heading", { level: 1, name: "Pay Kemi safely." })).toBeInTheDocument();
    expect(screen.getByText("₦18,500.00")).toBeInTheDocument();
    expect(screen.getByText("@kemi.fabrics · Verified")).toBeInTheDocument();
    expect(screen.getByText("March 2026")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Pay with the Cyber X app" })).toHaveAttribute(
      "href",
      "https://app.example/p/K7M2",
    );
    expect(screen.getByRole("link", { name: "Pay by card" })).toHaveAttribute(
      "href",
      "/s/K7M2/card",
    );
  });

  it("a closed link takes no payment", () => {
    render(<LinkScreen view={{ state: "closed" }} appUrl="https://app.example" />);
    expect(
      screen.getByRole("heading", { level: 1, name: "This link isn’t taking payments." }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Pay by card" })).not.toBeInTheDocument();
  });

  it("pay by card: name and number, then the card; the number is never posted", async () => {
    actions.payByCard.mockResolvedValue({ problem: "Your bank declined this card." });
    render(<CardPay view={open} stamp="1.abc" once="0123456789abcdef0123456789abcdef" />);
    expect(
      screen.getByRole("heading", { level: 1, name: "Pay ₦18,500.00 by card." }),
    ).toBeInTheDocument();
    const next = screen.getByRole("button", { name: "Continue to secure payment" });
    expect(next).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Your name"), { target: { value: "Bisi Adewale" } });
    fireEvent.change(screen.getByLabelText("Your phone number"), {
      target: { value: "0812 345 6789" },
    });
    expect(next).toBeEnabled();
    fireEvent.submit(screen.getByRole("form", { name: "Pay by card" }));

    expect(screen.getByRole("heading", { level: 1, name: "Card details." })).toBeInTheDocument();
    expect(screen.getByText(/Test mode: only test cards work/)).toBeInTheDocument();
    const pay = screen.getByRole("button", { name: "Pay ₦18,500.00" });
    expect(pay).toBeDisabled();
    const number = screen.getByLabelText("Card number");
    fireEvent.change(number, { target: { value: "5555555555554444" } });
    expect(screen.getByText(/Only test cards work until/)).toBeInTheDocument();
    fireEvent.change(number, { target: { value: TEST_CARDS[1]!.number } });
    expect(number).toHaveValue("4000 0000 0000 0002");
    expect(number).not.toHaveAttribute("name");
    fireEvent.change(screen.getByLabelText("Expiry (MM/YY)"), { target: { value: "1229" } });
    fireEvent.change(screen.getByLabelText("Security code"), { target: { value: "123" } });
    expect(pay).toBeEnabled();
    fireEvent.submit(screen.getByRole("form", { name: "Card details" }));
    await screen.findByText("Your bank declined this card.");
    const posted = actions.payByCard.mock.calls[0]![0] as FormData;
    expect(posted.get("token")).toMatch(/^tok_test_decline_/);
    expect(posted.get("last4")).toBe("0002");
    expect(posted.get("served")).toBe("1.abc");
    expect([...posted.values()].some((v) => String(v).includes("4000000000000002"))).toBe(false);
  });

  it("open your order: a code is texted first, then typed; a new one after 45 seconds", () => {
    const { unmount } = render(<OpenOrder code="8QK3" />);
    expect(screen.getByRole("heading", { level: 1, name: "Open your order." })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Text me a code" })).toBeInTheDocument();
    unmount();

    render(
      <OpenOrder
        code="8QK3"
        initial={{
          step: "enter",
          masked: "+234 801 •••• 678",
          testCode: "482913",
          resendAt: Date.now() + 40_000,
          notice: "That code isn’t right. Check the text message and try again.",
        }}
      />,
    );
    expect(screen.getByText(/texted a 6-digit code to \+234 801 •••• 678/)).toBeInTheDocument();
    expect(screen.getByText("482913")).toBeInTheDocument();
    expect(screen.getByRole("status")).toHaveTextContent("isn’t right");
    expect(screen.getByText(/Resend code in 0:(39|40)/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Text me a new code" })).not.toBeInTheDocument();
  });

  it("open your order: a new code can be asked for once the time is up", () => {
    render(
      <OpenOrder
        code="8QK3"
        initial={{ step: "enter", masked: "+234 801 •••• 678", resendAt: Date.now() - 1000 }}
      />,
    );
    expect(screen.getByRole("button", { name: "Text me a new code" })).toBeInTheDocument();
    expect(screen.queryByText(/Test mode/)).not.toBeInTheDocument();
  });

  it.each([
    ["held", "Your payment is held.", /This page is your order’s link/],
    ["waiting", "Your order.", /You can cancel until Kemi sends it/],
    ["cancel", "Cancel your order?", /Back to your card/],
    ["cancelled", "Order cancelled.", /on its way back to your card ending 1111/],
    ["did_it_arrive", "Did your order arrive?", /You can’t undo this/],
    ["paid", "Kemi has been paid.", /Thanks for confirming, Bisi/],
    ["whats_wrong", "What’s wrong?", /Tell us more/],
    ["report_received", "We’ve got your report.", /stays held/],
  ] as const)("%s", (name, title, text) => {
    render(<OrderScreen screen={name} order={order} />);
    expect(screen.getByRole("heading", { level: 1, name: title })).toBeInTheDocument();
    expect(screen.getByText(text)).toBeInTheDocument();
  });

  it("sent: when and how, and the two buttons", () => {
    const sent = orderView(
      {
        ...row,
        status: "sent",
        sentAt: new Date("2026-11-16T13:10:00Z"),
        sentHow: "Dispatch rider",
        confirmBy: new Date("2026-11-20T13:10:00Z"),
      },
      "+234 812 •••• 789",
    );
    render(<OrderScreen screen="sent" order={sent} notice="We can’t reach Cyber X right now." />);
    expect(screen.getByText("16 Nov, 14:10 · dispatch rider")).toBeInTheDocument();
    expect(screen.getByText(/If you don’t reply by 20 Nov, Kemi is paid/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "It arrived" })).toHaveAttribute(
      "href",
      "/o/8QK3?step=arrived",
    );
    expect(screen.getByRole("link", { name: "Something’s wrong" })).toHaveAttribute(
      "href",
      "/o/8QK3?step=problem",
    );
    expect(screen.getByRole("status")).toHaveTextContent("can’t reach");
  });

  it("held, with the link texted once a provider is set up", () => {
    render(<OrderScreen screen="held" order={order} texted orderLink="https://x/o/8QK3" />);
    expect(screen.getByText(/texted your order’s link to \+234 812 •••• 789/)).toBeInTheDocument();
    expect(screen.queryByText("https://x/o/8QK3")).not.toBeInTheDocument();
    render(<OrderScreen screen="held" order={order} orderLink="https://x/o/8QK3" />);
    expect(screen.getByText("https://x/o/8QK3")).toBeInTheDocument();
  });

  it("money back because it wasn't sent in time", () => {
    const late = orderView({ ...row, status: "returned", settled: "not_sent" }, "");
    render(<OrderScreen screen="cancelled" order={late} />);
    expect(
      screen.getByRole("heading", { level: 1, name: "Your money is on its way back." }),
    ).toBeInTheDocument();
  });
});
