import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { Muted } from "@/components/fields";
import { ZoomPane } from "@/components/ZoomPane";
import { Badge, Card, EmptyState, PageHeader, TextLink, button, input } from "@/components/ui";
import { dateOnly } from "@/lib/format";
import { today } from "@/lib/time";

export const metadata: Metadata = { title: "Agent tree" };
type Node = { id: string; kind: string; name: string; code: string; parent_id: string | null; since: string | null; closed_on: string | null; accounts: number };

export default async function Tree({ searchParams }: { searchParams: Promise<{ day?: string }> }) {
  await requireRole("owner", "staff");
  const day = (await searchParams).day || today(), { data } = await (await createClient()).rpc("partner_tree", { p_day: day });
  const all = ((data ?? []) as Node[]).sort((a, b) => a.name.localeCompare(b.name)), ids = new Set(all.map((n) => n.id));
  const kids = (id: string | null) => all.filter((n) => (id ? n.parent_id === id : !n.parent_id || !ids.has(n.parent_id)));
  const Row = ({ n }: { n: Node }) => <span className="inline-flex flex-wrap items-center gap-2 rounded-lg border border-slate-200 bg-white px-3 py-2 text-sm shadow-sm"><TextLink href={`/partners/${n.kind}/${n.id}`}>{n.name}</TextLink><span className="font-mono text-xs text-slate-500">{n.code}</span><Badge tone={n.kind === "iso" ? "blue" : "violet"}>{n.kind === "iso" ? "ISO" : "referral"}</Badge><span className="text-xs text-slate-500">{n.accounts} account{Number(n.accounts) === 1 ? "" : "s"}{n.since ? `, under parent since ${dateOnly(n.since)}` : ""}</span>{n.closed_on && <Badge tone="red">closed {dateOnly(n.closed_on)}</Badge>}</span>;
  const Branch = ({ n }: { n: Node }) => { const c = kids(n.id); return <li className="mt-2">{c.length ? <details open><summary className="cursor-pointer marker:text-slate-400"><Row n={n} /></summary><ul className="ml-4 border-l border-slate-200 pl-5">{c.map((x) => <Branch key={x.id} n={x} />)}</ul></details> : <div className="pl-4"><Row n={n} /></div>}</li>; };
  return (
    <>
      <PageHeader eyebrow={<TextLink href="/partners">← Partners</TextLink>} title="Agent tree" description="Who works under whom on a chosen day. A place in the tree gives no access to anyone's accounts and creates no payment: splits come only from signed rules."
        actions={<form className="flex gap-2"><input type="date" name="day" defaultValue={day} aria-label="As of" className={input} /><button className={button("secondary")}>Show</button></form>} />
      <Card>{!all.length ? <EmptyState title="No partners yet" /> : <ZoomPane><ul className="min-w-max pb-4">{kids(null).map((n) => <Branch key={n.id} n={n} />)}</ul></ZoomPane>}<Muted>Counts include only accounts you may see.</Muted></Card>
    </>
  );
}
