import Link from "next/link";
import { createClient } from "@/lib/supabase/server";
import { Badge, Card, TextLink, button } from "@/components/ui";
import { words } from "@/lib/format";

/** Agreements and documents of one lead or merchant. The database decides which ones the viewer may see. */
export async function PartyDocs({ kind, id }: { kind: "lead" | "merchant"; id: string }) {
  const sb = await createClient(), col = kind === "lead" ? "lead_id" : "merchant_id", party = `${kind}:${id}`;
  const [{ data: env }, { data: docs }] = await Promise.all([
    sb.from("signing_envelopes").select("id, title, status").eq(col, id).order("created_at", { ascending: false }).limit(10), sb.from("vault_documents").select("id, ref, kind, status").eq(col, id).is("purged_at", null).order("created_at", { ascending: false }).limit(10)]);
  return (
    <Card title="Agreements & documents">
      <ul className="space-y-2 text-sm">
        {(env ?? []).map((e) => <li key={e.id} className="flex items-center justify-between gap-2"><TextLink href={`/signing/${e.id}`}>{e.title}</TextLink><Badge tone={e.status === "completed" ? "green" : "blue"}>{words(e.status)}</Badge></li>)}
        {(docs ?? []).map((d) => <li key={d.id} className="flex items-center justify-between gap-2"><span>{words(d.kind)} <span className="text-xs text-slate-500">{d.ref}</span></span><Badge tone={d.status === "rejected" ? "red" : d.status === "pending" ? "amber" : "green"}>{words(d.status)}</Badge></li>)}
        {!env?.length && !docs?.length && <li className="text-slate-500">Nothing on file yet.</li>}
      </ul>
      <div className="mt-4 flex flex-wrap gap-2"><Link href={`/signing/new?party=${party}`} className={button("secondary")}>Prepare agreement</Link><Link href={`/vault?party=${party}`} className={button("ghost")}>Add document</Link></div>
    </Card>
  );
}
