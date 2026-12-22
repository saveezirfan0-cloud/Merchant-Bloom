import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, button } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { team } from "@/lib/people";
import { askExport, decideExport } from "./actions";

export const metadata: Metadata = { title: "Exports" };
const KINDS = [["merchants", "Merchant list"], ["residuals", "Residual lines"]] as const;

export default async function Exports() {
  const s = await requireRole("owner", "staff");
  const [{ data }, people] = await Promise.all([(await createClient()).from("export_requests").select("*").order("created_at", { ascending: false }).limit(100), team()]);
  const now = new Date();
  return (
    <>
      <PageHeader title="Exports" description="Staff ask for each file and say why. The owner's approval covers one download within 24 hours, and every download is in the audit log." />
      <div className="grid gap-6 lg:grid-cols-3">
        <Card padded={false} className={s.isOwner ? "lg:col-span-3" : "lg:col-span-2"}><DataTable head={["File", "Asked by", "Reason", "Status", ""]} empty="No one has asked" rowKeys={(data ?? []).map((r) => r.id)} rows={(data ?? []).map((r) => {
          const dead = r.status === "approved" && new Date(r.expires_at) < now;
          return [KINDS.find((k) => k[0] === r.kind)?.[1], <div key="p">{people.name(r.requested_by)}<Muted>{dateTime(r.created_at)}</Muted></div>, r.reason, <Badge key="s" tone={r.status === "pending" ? "amber" : r.status === "approved" && !dead ? "green" : "gray"}>{dead ? "ran out" : r.status}</Badge>,
            s.isOwner && r.status === "pending" ? <ActionForm key="d" action={decideExport.bind(null, r.id)} submit={null}><div className="flex gap-2"><button name="decision" value="approve" className={button()}>Approve</button><button name="decision" value="reject" className={button("danger")}>Refuse</button></div></ActionForm>
              : r.status === "approved" && !dead && r.requested_by === s.userId ? <a key="d" className={button()} href={`/api/export/${r.kind}`} download>Download once</a> : null];
        })} /></Card>
        {!s.isOwner && <Card title="Ask for a file"><ActionForm action={askExport} submit="Ask the owner"><Field label="File"><Select name="kind" options={KINDS} defaultValue="merchants" /></Field><Field label="What it is for" name="reason" required minLength={5} /></ActionForm></Card>}
      </div>
    </>
  );
}
