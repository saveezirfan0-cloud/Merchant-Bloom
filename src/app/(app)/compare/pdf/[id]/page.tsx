import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Alert, Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { PDF_KEYS, type PdfField } from "@/lib/pdf-fields";
import { verifyPdf } from "../../actions";

export const metadata: Metadata = { title: "Check schedule" };
export default async function CheckPdf({ params }: { params: Promise<{ id: string }> }) {
  await requireRole("owner"); const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const { data: x } = await (await createClient()).from("pdf_extractions").select("*").eq("id", id).maybeSingle();
  if (!x) notFound();
  const fields = x.fields as PdfField[], missing = x.missing as string[], done = x.status === "verified"; const label = (k: string) => PDF_KEYS.find(([a]) => a === k)?.[1] ?? k;
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/compare">Compare schedules</TextLink>} title={x.file_name} description={`${x.pages} page(s)${x.used_ocr ? ", read from a scan" : ""}. Compare each value with your copy of the PDF.`} actions={<>{done && <a href={`/compare?pdf=${id}`} className={button("primary")}>Use in a comparison</a>}<Badge tone={done ? "green" : "amber"}>{done ? "verified" : "to check"}</Badge></>} />
      {!!missing.length && <Alert tone="amber" title={`${missing.length} term(s) not found`}>{missing.map(label).join(", ")}. Enter each one with where it is stated, or confirm that the schedule does not state it.</Alert>}
      {x.used_ocr && !done && <Alert tone="blue">Scanned text can be misread. Look closely at digits and decimal points.</Alert>}
      <Card className="mt-4">
        {done ? <dl className="divide-y divide-slate-100">{fields.map((f) => <div key={f.key} className="grid gap-1 py-3 text-sm sm:grid-cols-3"><dt className="text-slate-500">{label(f.key)}</dt><dd className="font-medium">{f.value ?? "Not stated"}</dd><dd className="text-xs text-slate-500">{f.page ? `Page ${f.page}: ` : ""}{f.quote}</dd></div>)}</dl>
        : <ActionForm action={verifyPdf.bind(null, id)} submit={null} resetOnOk={false}>
          {[...fields.map((f) => f.key), ...missing].map((k) => { const f = fields.find((y) => y.key === k); return (
            <div key={k} className="grid gap-2 border-b border-slate-100 pb-3 sm:grid-cols-[10rem_10rem_1fr_auto] sm:items-center">
              <span className="text-sm font-medium text-slate-900">{label(k)}{!f && <Badge tone="amber" className="ml-2">missing</Badge>}</span><input name={`v_${k}`} defaultValue={f?.value ?? ""} aria-label={label(k)} className={input} />
              <div className="text-xs text-slate-500">{f && <p>{f.page ? `Page ${f.page}: ` : ""}“{f.quote}”</p>}<input name={`s_${k}`} placeholder={f ? "If you change it: where is it stated?" : "Where is it stated? (page, section)"} aria-label={`${label(k)} source`} className={input + " mt-1 text-xs"} /></div>
              <div className="space-y-1 text-xs"><label className="flex items-center gap-1.5"><input type="checkbox" name={`c_${k}`} defaultChecked={f?.verified && f.value !== null} />Checked</label><label className="flex items-center gap-1.5"><input type="checkbox" name={`a_${k}`} defaultChecked={f?.verified && f.value === null} />Not stated</label></div>
            </div>); })}
          <div className="flex gap-2"><button name="decision" value="verify" className={button("primary")}>All values checked</button><button name="decision" value="draft" className={button("secondary")}>Save and finish later</button></div>
        </ActionForm>}
      </Card>
    </>
  );
}
