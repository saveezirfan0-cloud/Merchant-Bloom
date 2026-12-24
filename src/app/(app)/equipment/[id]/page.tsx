import type { Metadata } from "next";
import { refuse, requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { DataTable, Field, Muted, Select } from "@/components/fields";
import { Badge, Card, PageHeader, TextLink, input } from "@/components/ui";
import { dateOnly, money, words } from "@/lib/format";
import { can } from "@/lib/links";
import { COSTS, DEVICES, NEXT_DEVICE, deviceTone } from "@/lib/lists";
import { accountOptions, team } from "@/lib/people";
import { today } from "@/lib/time";
import { addCost, disputeCost, moveDevice } from "../actions";

export const metadata: Metadata = { title: "Device" };
const BACK = ["merchant_payment", "equipment_clawback", "credit"];

export default async function Device({ params }: { params: Promise<{ id: string }> }) {
  const s = await requireRole("owner", "staff"), { id } = await params, sb = await createClient();
  const { data: t } = /^[0-9a-f-]{36}$/.test(id) ? await sb.from("terminals").select("*, merchants(id, dba_name)").eq("id", id).maybeSingle() : { data: null };
  if (!t) return refuse();
  const m = t.merchants as { id: string; dba_name: string } | null;
  const [{ data: moves }, { data: costs }, accounts, people, [edit], { data: others }] = await Promise.all([sb.from("terminal_moves").select("*, merchants(dba_name)").eq("terminal_id", id).order("id", { ascending: false }), sb.from("terminal_costs").select("*").eq("terminal_id", id).order("incurred_on", { ascending: false }), accountOptions(), team(), can("equipment", "edit"), t.merchant_id ? sb.from("terminals").select("id, serial, model").eq("merchant_id", t.merchant_id).neq("id", id) : Promise.resolve({ data: [] })]);
  const sum = (back: boolean) => (costs ?? []).filter((c) => BACK.includes(c.kind) === back && !(back && c.disputed)).reduce((a, c) => a + Number(c.amount), 0), next = NEXT_DEVICE[t.status] ?? [];
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/equipment">← Equipment</TextLink>} title={t.serial} description={<>{t.model ?? "Model not stated"}, {DEVICES.find((d) => d[0] === t.device_type)?.[1]} <Badge tone={deviceTone(t.status)}>{t.status}</Badge> held by {words(t.custody ?? "unknown")} {m && <TextLink href={`/merchants/${m.id}`}>{m.dba_name}</TextLink>}{t.replaced_by && <> · <TextLink href={`/equipment/${t.replaced_by}`}>replacement</TextLink></>}</>} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          <Card title="Movements" padded={false}><DataTable head={["Date", "Change", "Account", "Shipping and note"]} empty="No movement recorded" rows={(moves ?? []).map((x) => [dateOnly(x.happened_on), `${words(x.from_status ?? "new")} → ${words(x.to_status)}`, (x.merchants as unknown as { dba_name: string } | null)?.dba_name ?? "—", <div key="n" className="text-xs">{[x.carrier, x.tracking, x.note].filter(Boolean).join(", ")}<Muted>{people.name(x.actor)}</Muted></div>])} /></Card>
          <Card title="Costs and money back" description={costs?.length ? `${money(sum(false))} spent, ${money(sum(true))} recovered, ${money(sum(false) - sum(true))} not recovered` : "No cost recorded, so the unrecovered amount is unknown."} padded={false}><DataTable head={["Item", ">Amount", "Source", ""]} empty="None" rowKeys={(costs ?? []).map((c) => c.id)} rows={(costs ?? []).map((c) => [<div key="k">{COSTS.find((k) => k[0] === c.kind)?.[1]}<Muted>{dateOnly(c.incurred_on)}</Muted></div>, `${BACK.includes(c.kind) ? "−" : ""}${money(c.amount)}`, c.source_ref, <div key="d">{c.disputed && <><Badge tone="amber">disputed</Badge><Muted>{c.dispute_note}</Muted></>}{s.isOwner && <ActionForm action={disputeCost.bind(null, c.id, id, !c.disputed)} submit={c.disputed ? "Settled" : "Dispute"} variant="ghost" inline>{!c.disputed && <input name="note" placeholder="Why" aria-label="Why it is disputed" required className={input + " h-8 w-32 text-xs"} />}</ActionForm>}</div>])} /></Card>
        </div>
        {edit && <div className="space-y-6">
          {!!next.length && <Card title="Record a movement"><ActionForm action={moveDevice.bind(null, id)} submit="Record"><Field label="Now"><Select name="to" required options={next} defaultValue={next[0]} /></Field><Field label="Date" type="date" name="on" required max={today()} defaultValue={today()} /><Field label="Account"><Select name="merchant" empty={m ? `Stays with ${m.dba_name}` : "None"} options={accounts} /></Field>{!!others?.length && next.includes("replaced") && <Field label="Replaced by"><Select name="replacement" empty="—" options={others.map((o) => [o.id, `${o.serial} ${o.model ?? ""}`] as const)} /></Field>}<div className="grid grid-cols-2 gap-2"><Field label="Carrier" name="carrier" /><Field label="Tracking" name="tracking" /></div><Field label="Note" name="note" /></ActionForm></Card>}
          <Card title="Add a cost or payment"><ActionForm action={addCost.bind(null, id, t.merchant_id)} submit="Save" variant="secondary"><Field label="Kind"><Select name="kind" options={COSTS} defaultValue="device" /></Field><Field label="Amount" name="amount" inputMode="decimal" required /><Field label="Date" type="date" name="incurred_on" required defaultValue={today()} /><Field label="Source" name="source_ref" required minLength={2} placeholder="Invoice number" /></ActionForm></Card></div>}
      </div>
    </>
  );
}
