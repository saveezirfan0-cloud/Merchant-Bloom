import type { Metadata } from "next";
import Link from "next/link";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { DataTable, Muted, Select } from "@/components/fields";
import { Pager, pageOf } from "@/components/Pager";
import { Alert, Badge, Card, PageHeader, Stat, TextLink, button } from "@/components/ui";
import { dateOnly, words } from "@/lib/format";
import { can, linkHref, linkNames } from "@/lib/links";
import { dsTone } from "@/lib/lists";
import { team } from "@/lib/people";
import { docusignReady } from "@/lib/server/docusign";

export const metadata: Metadata = { title: "DocuSign" };
const SIZE = 50, OPEN = ["sending", "partly_sent", "sent", "viewed", "partly_signed", "undelivered"];

export default async function DocusignPage({ searchParams }: { searchParams: Promise<{ status?: string; page?: string }> }) {
  const s = await requireRole("owner", "staff"), sp = await searchParams, page = pageOf(sp.page), sb = await createClient();
  let q = sb.from("ds_envelopes").select("*", { count: "exact" }).order("created_at", { ascending: false }).range((page - 1) * SIZE, page * SIZE - 1);
  if (sp.status === "open") q = q.in("status", OPEN); else if (sp.status) q = q.eq("status", sp.status);
  const [{ data, count }, { data: set }, people, [edit]] = await Promise.all([q, sb.from("ds_settings").select("*").maybeSingle(), team(), can("documents", "edit")]), names = await linkNames((data ?? []).map((e) => ({ kind: e.link_kind, id: e.link_id })));
  return (
    <>
      <PageHeader title="DocuSign" description="Agreements sent through the company's DocuSign account. Sensitive ones need the designated owner's approval of the exact package before they go out." actions={<><Link href="/signing/docusign/templates" className={button("ghost")}>Templates and connection</Link>{edit && <Link href="/signing/docusign/new" className={button()}>New package</Link>}</>} />
      {(!docusignReady() || !set?.enabled) && <div className="mb-6"><Alert tone="amber" title="Not connected">Packages can be prepared and approved, but nothing can be sent until the company account is connected{s.isPrivateOwner ? <> under <TextLink href="/signing/docusign/templates">Templates and connection</TextLink></> : ""}.</Alert></div>}
      {set && <div className="mb-6 grid grid-cols-2 gap-4 lg:grid-cols-4"><Stat label="Account" value={set.environment === "production" ? "Live" : "Test"} hint={set.enabled ? "Connected" : "Off"} /><Stat label="Envelopes used" value={set.used} hint={set.period_start ? `Since ${dateOnly(set.period_start)}` : "Period not set"} /><Stat accent label="Left" value={set.allowance == null ? "Unknown" : Math.max(0, set.allowance - set.used)} hint={set.allowance == null ? "The owner confirms each send" : `Warns at ${set.warn_at}`} /></div>}
      <Card padded={false} title={<form className="flex gap-2"><Select name="status" ariaLabel="Status" empty="Every status" options={[["open", "Waiting for a signature"], ["draft", "Draft"], ["pending_approval", "Waiting for approval"], ["ready", "Ready to send"], ["partly_sent", "Only partly sent"], ["completed", "Completed"], ["declined", "Declined"], ["voided", "Voided"], ["expired", "Expired"]]} defaultValue={sp.status} className="w-56" /><button className={button("secondary")}>Show</button></form>}>
        <DataTable head={["Package", "For", "Status", "Expires", "Assigned to"]} empty="No packages" rows={(data ?? []).map((e) => { const href = linkHref(e.link_kind, e.link_id), n = names(e.link_kind, e.link_id) ?? "Record"; return [<div key="t"><TextLink href={`/signing/docusign/${e.id}`}>{e.title}</TextLink><Muted>{e.ref}{e.environment === "sandbox" ? " · test" : ""}</Muted></div>, href ? <TextLink key="f" href={href}>{n}</TextLink> : n, <div key="s"><Badge tone={dsTone(e.status)}>{words(e.status)}</Badge>{e.status === "completed" && <Muted>{e.filing === "filed" ? "Signed copy in the vault" : "Filing the signed copy"}</Muted>}</div>, dateOnly(e.expires_on), people.name(e.assigned_to)]; })} />
        <Pager path="/signing/docusign" query={sp} page={page} size={SIZE} total={count ?? 0} /></Card>
    </>
  );
}
