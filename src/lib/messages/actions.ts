"use server";

import { deliver } from "@/lib/forms/send";

import { readMessage, type Kind, type MessageState } from "./rules";

/**
 * Contact us, Complaints and Careers (W7). A message that reads well goes
 * through the quiet bot check and the per-visitor limit, then is stored for
 * the team's Admin (M19) with a reference (CT-, CMP- or CR-…); a complaint
 * also learns the day the team aims to resolve it by. One turned back comes
 * back as the form, with everything still typed and a line saying why.
 */
const KIND = { contact: "contact", complaint: "complaint", careers: "careers" } as const;

/** The field that isn't name, who, reply or message: what each form adds. */
const DETAIL: Record<Kind, "topic" | "reference" | "link"> = {
  contact: "topic",
  complaint: "reference",
  careers: "link",
};

async function send(kind: Kind, form: FormData): Promise<MessageState> {
  const read = readMessage(kind, form);
  if (!read.ok) return read.state;
  const { values } = read;
  const detail = values[DETAIL[kind]];
  const sent = await deliver(form, {
    kind: KIND[kind],
    name: values.name ?? "",
    reply: values.reply ?? "",
    who: values.who ?? "",
    body: values.message ?? "",
    details: detail ? { [DETAIL[kind]]: detail } : {},
  });
  if (sent.outcome === "sent") {
    return sent.resolveBy
      ? { step: "sent", reference: sent.reference, resolveBy: sent.resolveBy }
      : { step: "sent", reference: sent.reference };
  }
  if (sent.outcome === "notice") return { step: "form", values, notice: sent.notice };
  return { step: "not_live" };
}

export async function sendContact(_previous: MessageState, form: FormData) {
  return send("contact", form);
}

export async function sendComplaint(_previous: MessageState, form: FormData) {
  return send("complaint", form);
}

export async function sendIntroduction(_previous: MessageState, form: FormData) {
  return send("careers", form);
}
