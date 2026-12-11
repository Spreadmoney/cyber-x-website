"use client";

import { useActionState, useEffect, useState } from "react";

import { FIELD } from "@/components/auth/Fields";
import { FormNotice } from "@/components/forms/FormParts";
import { Note, PageHero, TYPE } from "@/components/kit/Kit";
import { Button } from "@/components/site/Button";
import { openOrder } from "@/lib/safely/actions";
import type { OpenState } from "@/lib/safely/rules";

/**
 * Open your order (W6; Figma Open your order): a 6-digit code is texted to
 * the number that paid, and the right one opens the order in this browser.
 * Texts are simulated for now: for Cyber X test numbers the code shows here.
 */
export function OpenOrder({ code, initial }: { code: string; initial?: OpenState }) {
  const [state, action, pending] = useActionState(
    openOrder,
    initial ?? ({ step: "ask" } as OpenState),
  );
  const [left, setLeft] = useState(0);

  useEffect(() => {
    if (!state.resendAt) return;
    const tick = () => setLeft(Math.max(0, Math.ceil((state.resendAt! - Date.now()) / 1000)));
    tick();
    const timer = setInterval(tick, 1000);
    return () => clearInterval(timer);
  }, [state.resendAt]);

  if (state.step === "ask") {
    return (
      <PageHero
        tone="paper"
        title="Open your order."
        sub="We’ll text a 6-digit code to the phone number you paid with. It keeps your order private."
        card={
          <form action={action} className="flex flex-col gap-4" aria-label="Open your order">
            <input type="hidden" name="order" value={code} />
            <input type="hidden" name="do" value="text" />
            <FormNotice text={state.notice} />
            <Button type="submit" variant="primary" disabled={pending} aria-busy={pending}>
              Text me a code
            </Button>
          </form>
        }
      />
    );
  }

  return (
    <PageHero
      tone="paper"
      title="Open your order."
      sub={`We just texted a 6-digit code to ${state.masked}. It keeps your order private.`}
      card={
        <div className="flex flex-col gap-4">
          <form action={action} noValidate className="flex flex-col gap-4" aria-label="Your code">
            <input type="hidden" name="order" value={code} />
            <input type="hidden" name="do" value="open" />
            <label className="flex flex-col gap-1.5">
              <span className="text-[13px] leading-[1.2] font-medium">Enter the code</span>
              <input
                name="digits"
                inputMode="numeric"
                autoComplete="one-time-code"
                pattern="[0-9]*"
                maxLength={6}
                className={`${FIELD} text-center font-mono text-[28px] tracking-[0.5em] lg:h-16`}
              />
            </label>
            {state.testCode ? (
              <Note tone="blue">
                <span className="text-muted-fg">
                  Test mode: no text is sent yet. Your code is{" "}
                  <span className="font-mono font-medium">{state.testCode}</span>.
                </span>
              </Note>
            ) : null}
            <FormNotice text={state.notice} />
            <Button type="submit" variant="primary" disabled={pending} aria-busy={pending}>
              Open my order
            </Button>
          </form>
          <form action={action} className="flex flex-col">
            <input type="hidden" name="order" value={code} />
            <input type="hidden" name="do" value="text" />
            {left > 0 ? (
              <p className={`${TYPE.cap} text-muted-fg text-center`}>
                Resend code in 0:{String(left).padStart(2, "0")}
              </p>
            ) : (
              <Button type="submit" variant="soft" disabled={pending}>
                Text me a new code
              </Button>
            )}
          </form>
        </div>
      }
    />
  );
}
