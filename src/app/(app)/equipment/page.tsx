import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Badge, Card, PageHeader, TextLink, button, input } from "@/components/ui";
import { money, words } from "@/lib/format";
import { can, like } from "@/lib/links";
import { DEVICES, NEXT_DEVICE, deviceTone } from "@/lib/lists";
import { addDevice } from "./actions";

export const metadata: Metadata = { title: "Equipment" };
const SIZE = 50;
type S = { device_type: string; model: string; stock: number; in_transit: number; installed: number; outstanding: number; returned: number; lost_or_damaged: number; cost: number | null; recovered: number | null; unrecovered: number | null; disputed: number | null };

export default async function Equipment({ searchParams }: { searchParams: Promise<{ q?: string; status?: string; page?: string }> }) {
  await requireRole("owner", "staff");
  const sp = await searchParams, page = pageOf(sp.page), sb = await createClient();
  let q = sb.from("terminals").select("id, serial, model, device_type, status, custody, merchants(id, dba_name)", { count: "exact" }).order("serial").range((page - 1) * SIZE, page * SIZE - 1);
  if (sp.q) q = q.or(`serial.ilike.${like(sp.q)},model.ilike.${like(sp.q)}`);
  if (sp.status) q = q.eq("status", sp.status);
  const [{ data, count }, { data: sums }, [edit]] = await Promise.all([q, sb.rpc("equipment_summary"), can("equipment", "edit")]);
  const type = (v: string) => DEVICES.find((d) => d[0] === v)?.[1] ?? v;
  return (
    <>
      <PageHeader title="Equipment" description="Where every device is, who holds it, and what has not been recovered. A replaced device stays outstanding until it comes back." />
      <div className="space-y-6">
        <Card title="By model" padded={false}><DataTable head={["Model", ">Stock", ">On the way", ">Installed", ">To come back", ">Returned", ">Lost or damaged", ">Cost", ">Recovered", ">Not recovered"]} empty="No devices" rows={((sums ?? []) as S[]).map((r) => [<div key="m">{r.model}<Muted>{type(r.device_type)}</Muted></div>, r.stock, r.in_transit, r.installed, r.outstanding, r.returned, r.lost_or_damaged, r.cost == null ? "unknown" : money(r.cost), money(r.recovered ?? 0), <div key="u">{r.unrecovered == null ? "unknown" : money(r.unrecovered)}{r.disputed ? <Muted>{money(r.disputed)} disputed</Muted> : null}</div>])} /></Card>
        <div className="grid gap-6 lg:grid-cols-3">
          <Card padded={false} className="lg:col-span-2" title={<form className="flex flex-wrap gap-2"><input name="q" defaultValue={sp.q} placeholder="Serial or model" aria-label="Serial or model" className={input + " w-48"} /><Select name="status" ariaLabel="Status" empty="Every status" options={Object.keys(NEXT_DEVICE)} defaultValue={sp.status} className="w-40" /><button className={button("secondary")}>Show</button></form>}>
            <DataTable head={["Device", "Where", "Status"]} empty="No device matches" rows={(data ?? []).map((t) => { const m = t.merchants as unknown as { id: string; dba_name: string } | null; return [<div key="d"><TextLink href={`/equipment/${t.id}`}>{t.serial}</TextLink><Muted>{t.model ?? "Model not stated"}, {type(t.device_type)}</Muted></div>, m ? <TextLink key="m" href={`/merchants/${m.id}`}>{m.dba_name}</TextLink> : words(t.custody ?? (t.status === "stock" ? "in stock" : "unknown")), <Badge key="s" tone={deviceTone(t.status)}>{t.status}</Badge>]; })} />
            <Pager path="/equipment" query={sp} page={page} size={SIZE} total={count ?? 0} /></Card>
          {edit && <Card title="Add a device"><ActionForm action={addDevice} submit="Add"><Field label="Serial number" name="serial" required /><Field label="Model" name="model" /><Field label="Type"><Select name="device_type" options={DEVICES} defaultValue="terminal" /></Field><Field label="Now"><Select name="status" options={[["stock", "In stock"], ["ordered", "Ordered"]]} defaultValue="stock" /></Field></ActionForm></Card>}
        </div>
      </div>
    </>
  );
}
