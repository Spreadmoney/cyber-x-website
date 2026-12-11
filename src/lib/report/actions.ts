"use server";

import { deliver } from "@/lib/forms/send";

import { readReport, type ReportState } from "./rules";

/**
 * Report a scam (W7). A report that reads well goes through the quiet bot
 * check and the per-visitor limit, then is stored for the team's Admin
 * (M19) with a reference like SCM-7Q4M-2811. A report that was turned back
 * comes back as the form, with everything still typed and a line saying why.
 */
export async function sendReport(_previous: ReportState, form: FormData): Promise<ReportState> {
  const read = readReport(form);
  if (!read.ok) return read.state;
  const { report } = read;
  const sent = await deliver(form, {
    kind: "scam_report",
    name: "",
    reply: report.reply,
    who: report.who,
    body: report.message,
    details: { what: report.kind, when: report.when },
  });
  if (sent.outcome === "sent") return { step: "sent", reference: sent.reference };
  if (sent.outcome === "notice") return { step: "form", values: report, notice: sent.notice };
  return { step: "not_live" };
}
