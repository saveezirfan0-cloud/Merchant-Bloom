import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field } from "@/components/fields";
import { Badge, Card, PageHeader, input } from "@/components/ui";
import { dateTime, stageLabel } from "@/lib/format";
import { submitLead } from "./actions";
export const metadata: Metadata = { title: "Submit a lead" };
export default async function SubmitLead() {
  await requireRole("iso", "referral");
  const { data } = await (await createClient()).rpc("my_submitted_leads"); const rows = (data ?? []) as { ref: string; dba_name: string; stage: string; review_status: string; created_at: string }[];
  return (<><PageHeader title="Submit a lead" description="Send us a business you are working with. Terms and credit are agreed separately." />
    <div className="grid gap-6 lg:grid-cols-3"><Card title="New lead"><ActionForm action={submitLead} submit="Submit lead"><Field label="Business name" name="dba" required /><Field label="Contact" name="contact" /><Field label="Email" type="email" name="email" /><Field label="Phone" type="tel" name="phone" /><Field label="Notes"><textarea name="notes" rows={3} className={input} /></Field></ActionForm></Card>
      <Card className="lg:col-span-2" title="Your leads" padded={false}><DataTable head={["Business", "Status", "Sent"]} empty="No leads sent yet" rows={rows.map((r) => [<>{r.dba_name}<div className="text-xs text-slate-500">{r.ref}</div></>, <Badge key="s" tone={r.review_status === "waiting" ? "amber" : "blue"}>{r.review_status === "waiting" ? "In review" : stageLabel[r.stage]}</Badge>, dateTime(r.created_at)])} /></Card></div></>);
}
