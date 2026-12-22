import "server-only";
import { createClient } from "@/lib/supabase/server";

/** Active team members, for assignee lists and names. */
export async function team() {
  const { data } = await (await createClient()).from("profiles").select("id, full_name, email, role, active").in("role", ["owner", "staff"]).order("full_name");
  const all = (data ?? []) as { id: string; full_name: string | null; email: string; role: string; active: boolean }[];
  return { options: all.filter((p) => p.active).map((p) => [p.id, p.full_name ?? p.email] as const), name: (id: string | null | undefined) => { const p = all.find((x) => x.id === id); return p ? p.full_name ?? p.email : "—"; } };
}
/** Partners read accounts through a list without the team's working fields; the database gives them nothing else. */
export const accountsFor = (role: string) => (role === "iso" ? "partner_merchants" : "merchants");
/** Accounts the signed-in person may see, for pickers. */
export async function accountOptions() {
  const { data } = await (await createClient()).from("merchants").select("id, mid, dba_name").is("merged_into", null).order("dba_name").limit(2000);
  return (data ?? []).map((m) => [m.id as string, `${m.dba_name} · ${m.mid}`] as const);
}
export async function processorOptions() {
  const { data } = await (await createClient()).from("processors").select("id, name").order("name");
  return (data ?? []).map((p) => [p.id as string, p.name as string] as const);
}
export async function programOptions() {
  const { data } = await (await createClient()).from("programs").select("id, name, processor_id, processors!inner(name)").order("name");
  return ((data ?? []) as unknown as { id: string; name: string; processor_id: string; processors: { name: string } }[])
    .map((p) => ({ id: p.id, processor_id: p.processor_id, label: `${p.processors.name} · ${p.name}` })).sort((a, b) => a.label.localeCompare(b.label));
}
export async function partnerOptions() {
  const sb = await createClient();
  const [{ data: i }, { data: r }] = await Promise.all([sb.from("iso_partners").select("id, name").order("name"), sb.from("referral_partners").select("id, name").order("name")]);
  return { iso: (i ?? []).map((x) => [x.id as string, x.name as string] as const), referral: (r ?? []).map((x) => [x.id as string, x.name as string] as const) };
}
/** Everyone who can be paid, as "kind:id" values. */
export async function payeeOptions() {
  const [p, t] = await Promise.all([partnerOptions(), team()]);
  return [...p.iso.map(([id, n]) => [`iso:${id}`, `${n} (ISO)`] as const), ...p.referral.map(([id, n]) => [`referral:${id}`, `${n} (referral)`] as const), ...t.options.map(([id, n]) => [`staff:${id}`, `${n} (staff)`] as const)];
}
export const splitPayee = (v: string) => { const [kind, id] = v.split(":"); return { payee_kind: kind || null, payee_id: id || null }; };
/** Every party that can sign or have documents, as "kind:id" values. */
export async function partyOptions() {
  const sb = await createClient();
  const [{ data: leads }, accounts, partners] = await Promise.all([sb.from("leads").select("id, dba_name").is("merchant_id", null).order("dba_name").limit(1000), accountOptions(), partnerOptions()]);
  return [...(leads ?? []).map((l) => [`lead:${l.id}`, `${l.dba_name} (lead)`] as const), ...accounts.map(([id, n]) => [`merchant:${id}`, n] as const),
    ...partners.iso.map(([id, n]) => [`iso:${id}`, `${n} (ISO)`] as const), ...partners.referral.map(([id, n]) => [`referral:${id}`, `${n} (referral)`] as const)];
}
