import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { ActionForm } from "@/components/ActionForm";
import { Badge, Card, EmptyState, PageHeader, input, label } from "@/components/ui";
import { dateTime } from "@/lib/format";
import { addComment, editComment } from "./actions";

export const metadata: Metadata = { title: "My Comments" };

/** Owner-only notes. Invisible to everyone else, kept out of the audit log and every export. */
export default async function CommentsPage({ searchParams }: { searchParams: Promise<{ archived?: string }> }) {
  const s = await requireRole("owner");
  if (!s.isPrivateOwner) notFound();
  const sp = await searchParams;
  const supabase = await createClient();
  let q = supabase.from("owner_comments").select("id, entity_type, entity_id, body, archived_at, updated_at").order("updated_at", { ascending: false });
  q = sp.archived ? q.not("archived_at", "is", null) : q.is("archived_at", null);
  const [{ data }, { data: versions }] = await Promise.all([q, supabase.from("owner_comment_versions").select("comment_id, body, archived, saved_at").order("id", { ascending: false })]);
  return (
    <>
      <PageHeader title="My Comments" description="Only you can read these — not staff, not partners, not the audit log or exports. Every edit is kept as a version."
        actions={<a href={sp.archived ? "/comments" : "/comments?archived=1"} className="text-sm font-medium text-emerald-700">{sp.archived ? "Current" : "Archived"}</a>} />
      <div className="grid gap-6 lg:grid-cols-3">
        <div className="space-y-4 lg:col-span-2">
          {!data?.length && <Card><EmptyState title="No comments" /></Card>}
          {(data ?? []).map((c) => {
            const vs = (versions ?? []).filter((v) => v.comment_id === c.id);
            return (
              <Card key={c.id} title={<span className="flex items-center gap-2"><Badge tone="violet">{c.entity_type}</Badge>{c.entity_id}</span>} description={`Last saved ${dateTime(c.updated_at)}`}>
                {c.archived_at ? <p className="whitespace-pre-wrap text-sm">{c.body}</p> : (
                  <ActionForm action={editComment.bind(null, c.id)} resetOnOk={false} submit={null}>
                    <textarea name="body" aria-label="Comment" rows={3} defaultValue={c.body} className={input} />
                    <div className="flex gap-2">
                      <button name="op" value="save" className="rounded-lg bg-emerald-700 px-3 py-1.5 text-xs font-medium text-white">Save version</button>
                      <button name="op" value="archive" className="rounded-lg px-3 py-1.5 text-xs font-medium text-slate-600 ring-1 ring-slate-200">Archive</button>
                    </div>
                  </ActionForm>
                )}
                {vs.length > 1 && (
                  <details className="mt-3 text-xs text-slate-500"><summary className="cursor-pointer">{vs.length} versions</summary>
                    <ul className="mt-2 space-y-2">{vs.map((v, i) => <li key={i} className="border-l-2 border-slate-200 pl-2"><div>{dateTime(v.saved_at)}{v.archived && " · archived"}</div><div className="whitespace-pre-wrap text-slate-700">{v.body}</div></li>)}</ul>
                  </details>
                )}
              </Card>
            );
          })}
        </div>
        <Card title="New comment">
          <ActionForm action={addComment} submit="Save privately">
            <div><label className="block"><span className={label}>About</span>
              <select name="entity_type" className={input}>{["processor", "program", "schedule", "merchant", "partner", "residual", "case", "lead"].map((t) => <option key={t}>{t}</option>)}</select></label></div>
            <div><label className="block"><span className={label}>Which one</span><input name="entity_id" required placeholder="Name, MID or reference" className={input} /></label></div>
            <div><label className="block"><span className={label}>Comment</span><textarea name="body" rows={4} required className={input} /></label></div>
          </ActionForm>
        </Card>
      </div>
    </>
  );
}
