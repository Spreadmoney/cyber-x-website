"use client";

import { useState, useTransition } from "react";

import { FormNotice, QuietFields, TextField } from "@/components/forms/FormParts";
import { DataRow, Note, PageHero, TYPE } from "@/components/kit/Kit";
import { Button } from "@/components/site/Button";
import { payByCard } from "@/lib/safely/actions";
import {
  TEST_CARDS,
  cardNumberProblem,
  digitsOnly,
  expiryProblem,
  formatCardNumber,
  formatExpiry,
  securityCodeProblem,
  testCardToken,
} from "@/lib/safely/card";
import type { LinkView } from "@/lib/safely/rules";

import { Tag } from "./LinkScreens";

/**
 * Pay by card (W6; Figma Pay by card): your name and number, then the card
 * on what stands in for the payment partner's page. The number never leaves
 * this browser: a test card's token and the last 4 digits are all that's
 * sent (decision 3: simulated, labelled Test).
 */
export function CardPay({
  view,
  stamp,
  once,
}: {
  view: Extract<LinkView, { state: "open" }>;
  stamp: string;
  once: string;
}) {
  const { seller } = view;
  const [step, setStep] = useState<"you" | "card">("you");
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [number, setNumber] = useState("");
  const [expiry, setExpiry] = useState("");
  const [code, setCode] = useState("");
  const [problem, setProblem] = useState<string | null>(null);
  const [key] = useState(() => crypto.randomUUID());
  const [pending, start] = useTransition();

  const youReady = name.trim().length >= 2 && digitsOnly(phone).length >= 10;
  const numberError = cardNumberProblem(number);
  const expiryError = expiry.length === 5 ? expiryProblem(expiry) : null;
  const codeError = code.length >= 3 ? securityCodeProblem(code) : null;
  const cardReady =
    digitsOnly(number).length >= 16 &&
    !numberError &&
    expiry.length === 5 &&
    !expiryError &&
    code.length >= 3 &&
    !codeError;

  const pay = (form: HTMLFormElement) =>
    start(async () => {
      setProblem(null);
      const token = testCardToken(number);
      // Only the quiet fields are read from the form: the card fields have no
      // name, so the number can't be posted by mistake.
      const data = new FormData(form);
      data.set("link", view.code);
      data.set("name", name);
      data.set("phone", phone);
      data.set("token", token ?? "");
      data.set("last4", digitsOnly(number).slice(-4));
      data.set("key", key);
      const result = await payByCard(data);
      if (result) setProblem(result.problem);
    });

  if (step === "card") {
    const [pays, declined] = TEST_CARDS;
    return (
      <PageHero
        tone="paper"
        crumb={<Tag>Pay me safely · Test</Tag>}
        title="Card details."
        sub="Our payment partner’s secure page. Cyber X never sees your full card number."
        card={
          <form
            noValidate
            aria-label="Card details"
            className="flex flex-col gap-4"
            onSubmit={(event) => {
              event.preventDefault();
              if (cardReady && !pending) pay(event.currentTarget);
            }}
          >
            <Note tone="blue">
              Test mode: only test cards work. {formatCardNumber(pays!.number)} pays;{" "}
              {formatCardNumber(declined!.number)} is declined. Any future expiry and any 3 digits.
            </Note>
            <TextField
              label="Card number"
              inputMode="numeric"
              autoComplete="cc-number"
              value={number}
              onChange={(event) => setNumber(formatCardNumber(event.target.value))}
              error={numberError ?? undefined}
            />
            <div className="grid grid-cols-2 gap-3">
              <TextField
                label="Expiry (MM/YY)"
                inputMode="numeric"
                autoComplete="cc-exp"
                value={expiry}
                onChange={(event) => setExpiry(formatExpiry(event.target.value))}
                error={expiryError ?? undefined}
              />
              <TextField
                label="Security code"
                inputMode="numeric"
                autoComplete="cc-csc"
                maxLength={4}
                value={code}
                onChange={(event) => setCode(digitsOnly(event.target.value))}
                error={codeError ?? undefined}
              />
            </div>
            <QuietFields stamp={stamp} once={once} />
            <FormNotice text={problem ?? undefined} />
            <Button
              type="submit"
              variant="primary"
              disabled={!cardReady || pending}
              aria-busy={pending}
            >
              Pay {view.amount}
            </Button>
            <Button type="button" variant="soft" onClick={() => setStep("you")}>
              Back
            </Button>
          </form>
        }
      />
    );
  }

  return (
    <PageHero
      tone="paper"
      crumb={<Tag>Pay me safely</Tag>}
      title={`Pay ${view.amount} by card.`}
      sub={`To ${seller.name} for ${view.item}. Your money is held until you confirm it arrived.`}
      card={
        <form
          noValidate
          aria-label="Pay by card"
          className="flex flex-col gap-4"
          onSubmit={(event) => {
            event.preventDefault();
            if (youReady) setStep("card");
          }}
        >
          <TextField
            label="Your name"
            name="name"
            autoComplete="name"
            maxLength={60}
            value={name}
            onChange={(event) => setName(event.target.value)}
          />
          <div className="flex flex-col gap-1.5">
            <TextField
              label="Your phone number"
              name="phone"
              type="tel"
              autoComplete="tel"
              inputMode="tel"
              placeholder="0801 234 5678"
              maxLength={20}
              value={phone}
              onChange={(event) => setPhone(event.target.value)}
            />
            <span className={`${TYPE.cap} text-muted-fg`}>
              We’ll text you a link to confirm delivery. {seller.first} never sees your number.
            </span>
          </div>
          <Note tone="grey" icon="lock">
            Next, you’ll enter your card on our payment partner’s secure page. Cyber X never sees
            your full card number.
          </Note>
          <DataRow label="Total" value={view.amount} />
          <Button type="submit" variant="primary" disabled={!youReady}>
            Continue to secure payment
          </Button>
        </form>
      }
    />
  );
}
