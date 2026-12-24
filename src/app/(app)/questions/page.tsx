import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Muted } from "@/components/fields";
import { Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateTime, periodLabel } from "@/lib/format";
import { answerQuestion } from "./actions";

export const metadata: Metadata = { title: "Partner questions" };

export default async function Questions() {
  await requireRole("owner", "staff");
  const sb = await createClient();
  const { data } = await sb.from("line_questions").select("id, residual_line_id, question, asked_at, answer, answered_at, iso_partners(name)").order("answered_at", { ascending: false, nullsFirst: true }).order("id", { ascending: false }).limit(200);
  const ids = [...new Set((data ?? []).map((q) => q.residual_line_id))];
  const { data: lines } = ids.length ? await sb.from("residuals_view").select("id, mid, dba_name, period").in("id", ids) : { data: [] };
  return (
    <>
      <PageHeader title="Partner questions" description="Questions ISO partners asked about an amount. Your answer is shown to that partner, so leave out margins and other accounts." />
      <Card padded={false}><DataTable head={["Partner", "About", "Question", "Answer"]} empty="No questions yet" rowKeys={(data ?? []).map((q) => q.id)} rows={(data ?? []).map((q) => { const l = lines?.find((x) => x.id === q.residual_line_id); return [
        <>{(q.iso_partners as unknown as { name: string } | null)?.name}<Muted>{dateTime(q.asked_at)}</Muted></>,
        <TextLink key="l" href={`/residuals/${q.residual_line_id}`}>{l ? `${l.dba_name}, ${periodLabel(l.period)}` : "Statement line"}</TextLink>, q.question,
        q.answer ? <>{q.answer}<Muted>{dateTime(q.answered_at)}</Muted></> : <ActionForm key="a" action={answerQuestion.bind(null, q.id, q.residual_line_id)} submit="Answer" variant="secondary" className="min-w-56"><textarea name="answer" required rows={2} aria-label="Answer" className={input} /></ActionForm>]; })} /></Card>
    </>
  );
}
