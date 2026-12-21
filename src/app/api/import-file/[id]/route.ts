import { exportContext } from "@/lib/export";
import { logEvent } from "@/lib/audit";

export const dynamic = "force-dynamic";

/** The original statement file kept with an import. RLS limits it to staff on open processors. */
export async function GET(_req: Request, { params }: { params: Promise<{ id: string }> }) {
  const ctx = await exportContext();
  if ("error" in ctx) return ctx.error;
  const { supabase, profile } = ctx;
  if (profile.role !== "owner" && profile.role !== "staff") return new Response("Not found", { status: 404 });
  const { id } = await params;
  const [{ data: file }, { data: imp }] = await Promise.all([
    supabase.from("residual_import_files").select("content").eq("import_id", id).maybeSingle(),
    supabase.from("residual_imports").select("file_name").eq("id", id).maybeSingle(),
  ]);
  if (!file || !imp) return new Response("Not found", { status: 404 });
  await logEvent(supabase, "export", { kind: "original_import_file", import_id: id });
  return new Response(file.content, {
    headers: {
      "content-type": "text/csv; charset=utf-8",
      "content-disposition": `attachment; filename="${imp.file_name.replace(/[^A-Za-z0-9._ ()-]/g, "_")}"`,
      "cache-control": "no-store",
    },
  });
}
