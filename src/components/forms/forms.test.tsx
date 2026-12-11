import { act, fireEvent, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("next/navigation", () => ({ usePathname: () => "/contact" }));
const actions = vi.hoisted(() => ({
  sendContact: vi.fn(),
  sendComplaint: vi.fn(),
  sendIntroduction: vi.fn(),
}));
vi.mock("@/lib/messages/actions", () => actions);

import { MESSAGE_PREVIEWS } from "@/lib/messages/rules";

import { MessagePage } from "./MessagePage";
import { CAREERS, COMPLAINTS, CONTACT } from "./pages";

beforeEach(() => Object.values(actions).forEach((action) => action.mockReset()));

describe("message forms (W7)", () => {
  it("Contact us: urgent things first, then the form, with the quiet fields", () => {
    const { container } = render(
      <MessagePage
        kind="contact"
        initial={{ step: "form" }}
        stamp="1.abc"
        once="0123456789abcdef0123456789abcdef"
        hero={CONTACT.hero}
        formTitle="Send us a message"
        aside={CONTACT.aside}
      />,
    );
    expect(screen.getByRole("heading", { level: 1, name: "Contact us." })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Freeze my account" })).toHaveAttribute(
      "href",
      "/freeze",
    );
    expect(screen.queryByText(/open when Cyber X launches/)).not.toBeInTheDocument();
    const honey = container.querySelector('input[name="website"]') as HTMLInputElement;
    expect(honey).toHaveAttribute("tabindex", "-1");
    expect(honey.closest("[aria-hidden]")).toHaveAttribute("aria-hidden", "true");
    expect(container.querySelector('input[name="served"]')).toHaveValue("1.abc");
    expect(container.querySelector('input[name="once"]')).toHaveValue(
      "0123456789abcdef0123456789abcdef",
    );
    expect(screen.getByLabelText("What’s it about?")).toHaveValue("");
    fireEvent.change(screen.getByLabelText("What’s it about?"), { target: { value: "fees" } });
    expect(screen.getByLabelText("What’s it about?")).toHaveValue("fees");
    expect(screen.getByRole("heading", { name: "Other ways to reach us" })).toBeInTheDocument();
  });

  it("shows what to fix, field by field", async () => {
    actions.sendContact.mockResolvedValue({
      step: "form",
      errors: { name: "Enter your first and last name.", topic: "Choose a topic." },
      summary: "Two things need fixing: add your name, and choose a topic.",
      values: { name: "A" },
    });
    render(
      <MessagePage
        kind="contact"
        initial={{ step: "form" }}
        hero={CONTACT.hero}
        formTitle="Send us a message"
      />,
    );
    await act(async () =>
      fireEvent.submit(screen.getByRole("form", { name: "Send us a message" })),
    );
    expect(screen.getByRole("alert")).toHaveTextContent("Two things need fixing");
    expect(screen.getByLabelText("Your name")).toHaveAccessibleDescription(
      "Enter your first and last name.",
    );
    expect(screen.getByLabelText("What’s it about?")).toHaveAccessibleDescription(
      "Choose a topic.",
    );
  });

  it("a message turned back: the reason above the button, everything still typed", async () => {
    actions.sendContact.mockResolvedValue({
      step: "form",
      values: { name: "Ada Obi", message: "My payment is waiting. Why?" },
      notice: "That was quick. Please check what you typed and try again.",
    });
    render(
      <MessagePage
        kind="contact"
        initial={{ step: "form" }}
        hero={null}
        formTitle="Send us a message"
      />,
    );
    await act(async () =>
      fireEvent.submit(screen.getByRole("form", { name: "Send us a message" })),
    );
    expect(screen.getByRole("status")).toHaveTextContent("That was quick");
    expect(screen.getByLabelText("Your name")).toHaveValue("Ada Obi");
    expect(screen.getByLabelText("Your message")).toHaveValue("My payment is waiting. Why?");
  });

  it("while forms are off: nothing was sent", async () => {
    actions.sendComplaint.mockResolvedValue({ step: "not_live" });
    render(
      <MessagePage
        kind="complaint"
        initial={{ step: "form" }}
        hero={COMPLAINTS.hero}
        formTitle="Make a complaint"
        after={COMPLAINTS.after}
      />,
    );
    expect(screen.getByRole("heading", { name: "Not happy with our answer?" })).toBeInTheDocument();
    expect(screen.getByLabelText("Reference (optional)")).toBeInTheDocument();
    await act(async () => fireEvent.submit(screen.getByRole("form", { name: "Make a complaint" })));
    expect(
      screen.getByRole("heading", { level: 1, name: "Complaints open soon." }),
    ).toBeInTheDocument();
    expect(screen.getByText(/Nothing was sent/)).toBeInTheDocument();
  });

  it("a complaint received: the reference and the day we aim to resolve it by", () => {
    render(
      <MessagePage
        kind="complaint"
        initial={MESSAGE_PREVIEWS.complaint}
        hero={null}
        formTitle=""
      />,
    );
    expect(
      screen.getByRole("heading", { level: 1, name: "Complaint received." }),
    ).toBeInTheDocument();
    expect(screen.getByText("CMP-5H2K-1611")).toBeInTheDocument();
    expect(screen.getByText("30 Nov 2026")).toBeInTheDocument();
  });

  it.each([
    ["contact", "Message sent.", "Back to Help"],
    ["careers", "Thanks for introducing yourself.", "Back to About"],
  ] as const)("%s sent", (kind, title, back) => {
    render(<MessagePage kind={kind} initial={MESSAGE_PREVIEWS[kind]} hero={null} formTitle="" />);
    expect(screen.getByRole("heading", { level: 1, name: title })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: new RegExp(back) })).toBeInTheDocument();
  });

  it("Careers: no invented roles, and an introduction instead", () => {
    render(
      <MessagePage
        kind="careers"
        initial={{ step: "form" }}
        hero={
          <>
            {CAREERS.hero}
            {CAREERS.values}
          </>
        }
        formTag="Open roles"
        formTitle="No open roles right now."
        after={CAREERS.after}
      />,
    );
    expect(
      screen.getByRole("heading", { level: 2, name: "No open roles right now." }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("heading", { level: 3, name: "Introduce yourself" }),
    ).toBeInTheDocument();
    expect(screen.getByLabelText("A link to your work (optional)")).toHaveAttribute("type", "url");
    expect(screen.queryByLabelText(/alias/)).not.toBeInTheDocument();
  });
});
