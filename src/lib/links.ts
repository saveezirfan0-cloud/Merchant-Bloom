import "server-only";
import { createClient } from "@/lib/supabase/server";
import type { Option } from "@/components/fields";

/** Anything a contact, a logged call or an agreement can belong to. */
export const LINK_KINDS = ["merchant", "lead", "site", "legal_entity", "group", "iso", "referral", "application"] as const;
export type LinkKind = (typeof LINK_KINDS)[number];
const TABLE: Record<LinkKind, [table: string, name: string]> = {
  merchant: ["merchants", "dba_name"], lead: ["leads", "dba_name"], site: ["sites", "name"], legal_entity: ["legal_entities", "legal_name"],
  group: ["merchant_groups", "name"], iso: ["iso_partners", "name"], referral: ["referral_partners", "name"], application: ["applications", "ref"],
};
export const kindLabel: Record<LinkKind, string> = { merchant: "Account", lead: "Lead", site: "Location", legal_entity: "Company", group: "Group", iso: "ISO", referral: "Referral partner", application: "Application" };
export const isLinkKind = (v: string): v is LinkKind => (LINK_KINDS as readonly string[]).includes(v);
export function linkHref(kind: string, id: string) {
  return ({ merchant: `/merchants/${id}`, lead: `/leads/${id}`, site: `/companies/site/${id}`, legal_entity: `/companies/entity/${id}`, group: `/companies/group/${id}`, iso: `/partners/iso/${id}`, referral: `/partners/referral/${id}`, application: `/applications/${id}` } as Record<string, string>)[kind] ?? "#";
}
/** Names of linked records. A record the viewer may not see is simply missing from the answer. */
export async function linkNames(refs: { kind: string; id: string | null }[]) {
  const sb = await createClient(), out = new Map<string, string>();
  await Promise.all(LINK_KINDS.map(async (k) => {
    const ids = [...new Set(refs.filter((r) => r.kind === k && r.id).map((r) => r.id as string))];
    if (!ids.length) return;
    const [t, n] = TABLE[k], { data } = await sb.from(t).select(`id, ${n}`).in("id", ids);
    for (const r of (data ?? []) as unknown as Record<string, string>[]) out.set(`${k}:${r.id}`, r[n]);
  }));
  return (kind: string, id: string | null) => (id ? out.get(`${kind}:${id}`) ?? null : null);
}
export async function options(kind: LinkKind, prefix = false): Promise<Option[]> {
  const [t, n] = TABLE[kind], sb = await createClient();
  const { data } = await sb.from(t).select(kind === "application" ? "id, ref, dba_name" : `id, ${n}`).order(n).limit(1000);
  return ((data ?? []) as unknown as Record<string, string>[]).map((r) => [prefix ? `${kind}:${r.id}` : r.id, kind === "application" ? `${r.ref} · ${r.dba_name}` : prefix ? `${r[n]} (${kindLabel[kind].toLowerCase()})` : r[n]] as const);
}
export const splitLink = (v: string) => { const i = v.indexOf(":"); return { kind: v.slice(0, i), id: v.slice(i + 1) }; };

/** Which of these the signed-in person may do. The database checks again; this only hides what would be refused. */
export async function can(module: string, ...actions: string[]) {
  const sb = await createClient();
  const r = await Promise.all(actions.map((a) => sb.rpc("module_ok", { p_module: module, p_action: a })));
  return r.map((x) => x.data === true);
}
/** Text for an "ilike" filter without the characters PostgREST treats as syntax. */
export const like = (q: string) => `%${q.replace(/[%_,()\\"]/g, " ").trim()}%`;
