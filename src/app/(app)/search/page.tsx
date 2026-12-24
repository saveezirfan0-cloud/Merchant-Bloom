import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Card, EmptyState, PageHeader, TextLink, button, input, table } from "@/components/ui";
import { stageLabel } from "@/lib/format";
import { accountsFor } from "@/lib/people";

export const metadata: Metadata = { title: "Search" };

/** One search across accounts, contacts, devices and leads — only within what the database lets this user see. */
export default async function SearchPage({ searchParams }: { searchParams: Promise<{ q?: string }> }) {
  const s = await requireRole("owner", "staff", "iso");
  const term = ((await searchParams).q ?? "").trim().replace(/[%,()*]/g, " ").slice(0, 80);
  type Hit = { href: string; title: string; kind: string; detail: string };
  const hits: Hit[] = [];
  if (term.length >= 2) {
    const supabase = await createClient();
    const like = `%${term}%`;
    const [m, c, t, l] = await Promise.all([
      supabase.from(accountsFor(s.role)).select("id, mid, dba_name, legal_name, processor, contact_name").or(`dba_name.ilike.${like},legal_name.ilike.${like},mid.ilike.${like},processor.ilike.${like},contact_name.ilike.${like}`).limit(50),
      s.isStaff ? supabase.from("merchant_contacts").select("merchant_id, full_name, role, email").or(`full_name.ilike.${like},email.ilike.${like}`).limit(50) : Promise.resolve({ data: [] }),
      s.isStaff ? supabase.from("terminals").select("merchant_id, serial, model").ilike("serial", like).limit(50) : Promise.resolve({ data: [] }),
      s.isStaff ? supabase.from("leads").select("id, dba_name, owner_name, contact_name, stage").or(`dba_name.ilike.${like},owner_name.ilike.${like},contact_name.ilike.${like}`).limit(50) : Promise.resolve({ data: [] }),
    ]);
    for (const x of m.data ?? []) hits.push({ href: `/merchants/${x.id}`, kind: "Account", title: x.dba_name, detail: [`MID ${x.mid}`, x.processor, x.contact_name].filter(Boolean).join(" · ") });
    for (const x of (c.data ?? []) as { merchant_id: string; full_name: string; role: string; email: string | null }[]) hits.push({ href: `/merchants/${x.merchant_id}`, kind: "Contact", title: x.full_name, detail: [x.role, x.email].filter(Boolean).join(" · ") });
    for (const x of (t.data ?? []) as { merchant_id: string; serial: string; model: string | null }[]) hits.push({ href: `/merchants/${x.merchant_id}`, kind: "Device", title: x.serial, detail: x.model ?? "" });
    for (const x of (l.data ?? []) as { id: string; dba_name: string; owner_name: string | null; stage: string }[]) hits.push({ href: `/leads/${x.id}`, kind: "Lead", title: x.dba_name, detail: [stageLabel[x.stage], x.owner_name].filter(Boolean).join(" · ") });
  }
  return (
    <>
      <PageHeader title="Search" description={s.isStaff ? "DBA, owner, contact, processor, MID or device serial." : "DBA, MID or processor — within your own accounts."} />
      <form className="mb-6 flex gap-2"><input name="q" aria-label="Search" defaultValue={term} autoFocus placeholder="Search…" className={input + " max-w-lg"} /><button className={button("primary")}>Search</button></form>
      {term.length === 1 && <p className="text-sm text-slate-600" role="status">Type at least two letters or numbers.</p>}
      {term.length >= 2 && (
        <Card padded={false}>
          {hits.length === 0 ? <EmptyState title="No matches">Records you are not permitted to see are never shown.</EmptyState> : (
            <table className={table.table + " w-full"}><tbody>{hits.map((h, i) => (
              <tr key={i} className={table.row}><td className={table.td + " w-24 text-xs uppercase text-slate-500"}>{h.kind}</td>
                <td className={table.td}><TextLink href={h.href}>{h.title}</TextLink></td><td className={table.td + " text-slate-500"}>{h.detail}</td></tr>))}
            </tbody></table>
          )}
        </Card>
      )}
    </>
  );
}
