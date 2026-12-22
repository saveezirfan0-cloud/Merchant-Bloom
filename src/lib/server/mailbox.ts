import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";

/**
 * Read-only inbox adapters. They only ever call "list" and "get": nothing is
 * marked read, moved, sent or deleted. Credentials live in the server's environment.
 *   Gmail      GMAIL_CLIENT_ID, GMAIL_CLIENT_SECRET, GMAIL_REFRESH_TOKEN  (scope gmail.readonly)
 *   Microsoft  MS_TENANT_ID, MS_CLIENT_ID, MS_CLIENT_SECRET              (Mail.Read, limited to the mailbox)
 */
export type Mail = { message_id: string; thread_key: string; from_email: string; from_name?: string; subject?: string; body?: string; received_at?: string; auth_ok?: boolean };
type Account = { id: string; address: string; provider: "gmail" | "microsoft" | "demo"; checkpoint: string | null; last_polled_at: string | null };

const OVERLAP_MS = 10 * 60_000;   // re-read a little; the database drops repeats by message ID
const MAX_MESSAGES = 2000;

async function json<T>(url: string, init: RequestInit = {}): Promise<T> {
  const r = await fetch(url, { ...init, signal: AbortSignal.timeout(20_000), cache: "no-store" });
  if (!r.ok) throw new Error(`${new URL(url).hostname} answered ${r.status}`);
  return r.json() as Promise<T>;
}

const need = (...names: string[]) => {
  const missing = names.filter((n) => !process.env[n]);
  if (missing.length) throw new Error(`Not connected yet (${missing.join(", ")} missing)`);
  return names.map((n) => process.env[n]!);
};
const address = (h: string) => { const m = /<([^>]+)>/.exec(h); return { email: (m?.[1] ?? h).trim().toLowerCase(), name: m ? h.slice(0, m.index).replace(/"/g, "").trim() : "" }; };
/** False only when the receiving mail service says the sender address failed DMARC (or SPF and DKIM both). */
export function authOk(results: string | undefined) {
  if (!results) return true;
  if (/dmarc=fail/i.test(results)) return false;
  return !(/spf=(fail|softfail)/i.test(results) && !/dkim=pass/i.test(results));
}
const stripHtml = (h: string) => h.replace(/<(style|script)[\s\S]*?<\/\1>/gi, " ").replace(/<br\s*\/?>|<\/p>/gi, "\n").replace(/<[^>]+>/g, " ").replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/[ \t]+/g, " ").trim();

type GPart = { mimeType?: string; body?: { data?: string }; parts?: GPart[]; headers?: { name: string; value: string }[] };
function gmailBody(p: GPart | undefined): string {
  const find = (x: GPart | undefined, type: string): string | null => {
    if (!x) return null;
    if (x.mimeType === type && x.body?.data) return Buffer.from(x.body.data, "base64url").toString("utf8");
    for (const c of x.parts ?? []) { const r = find(c, type); if (r) return r; }
    return null;
  };
  return find(p, "text/plain") ?? stripHtml(find(p, "text/html") ?? "");
}

async function gmail(since: Date): Promise<Mail[]> {
  const [client_id, client_secret, refresh_token] = need("GMAIL_CLIENT_ID", "GMAIL_CLIENT_SECRET", "GMAIL_REFRESH_TOKEN");
  const { access_token } = await json<{ access_token: string }>("https://oauth2.googleapis.com/token", {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ client_id, client_secret, refresh_token, grant_type: "refresh_token" }) });
  const headers = { Authorization: `Bearer ${access_token}` };
  const api = "https://gmail.googleapis.com/gmail/v1/users/me/messages";
  const ids: string[] = []; let pageToken: string | undefined;
  do {
    const q = new URLSearchParams({ q: `in:inbox after:${Math.floor(since.getTime() / 1000)}`, maxResults: "100", ...(pageToken ? { pageToken } : {}) });
    const page = await json<{ messages?: { id: string }[]; nextPageToken?: string }>(`${api}?${q}`, { headers });
    ids.push(...(page.messages ?? []).map((m) => m.id)); pageToken = page.nextPageToken;
    if (ids.length > MAX_MESSAGES) throw new Error("Too many waiting messages for one run; read the backlog by hand");
  } while (pageToken);
  const out: Mail[] = [];
  for (const id of ids.reverse()) {
    const m = await json<{ threadId: string; internalDate: string; payload: GPart }>(`${api}/${id}?format=full`, { headers });
    const h = (n: string) => m.payload.headers?.find((x) => x.name.toLowerCase() === n)?.value;
    const from = address(h("from") ?? "");
    out.push({ message_id: h("message-id") ?? `gmail:${id}`, thread_key: `gmail:${m.threadId}`, from_email: from.email, from_name: from.name, subject: h("subject"),
      body: gmailBody(m.payload).slice(0, 20_000), received_at: new Date(Number(m.internalDate)).toISOString(), auth_ok: authOk(h("authentication-results")) });
  }
  return out;
}

async function microsoft(mailbox: string, since: Date): Promise<Mail[]> {
  const [tenant, client_id, client_secret] = need("MS_TENANT_ID", "MS_CLIENT_ID", "MS_CLIENT_SECRET");
  const { access_token } = await json<{ access_token: string }>(`https://login.microsoftonline.com/${encodeURIComponent(tenant)}/oauth2/v2.0/token`, {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ client_id, client_secret, grant_type: "client_credentials", scope: "https://graph.microsoft.com/.default" }) });
  const q = new URLSearchParams({ $filter: `receivedDateTime ge ${since.toISOString()}`, $orderby: "receivedDateTime asc", $top: "50",
    $select: "id,internetMessageId,conversationId,from,subject,body,receivedDateTime,internetMessageHeaders" });
  type Page = { value: { id: string; internetMessageId?: string; conversationId: string; from?: { emailAddress: { address: string; name?: string } }; subject?: string; body?: { content: string; contentType: string }; receivedDateTime: string; internetMessageHeaders?: { name: string; value: string }[] }[]; "@odata.nextLink"?: string };
  let url: string | undefined = `https://graph.microsoft.com/v1.0/users/${encodeURIComponent(mailbox)}/mailFolders/inbox/messages?${q}`;
  const out: Mail[] = [];
  while (url) {
    const page: Page = await json<Page>(url, { headers: { Authorization: `Bearer ${access_token}`, Prefer: 'outlook.body-content-type="text"' } });
    for (const m of page.value) out.push({ message_id: m.internetMessageId ?? `ms:${m.id}`, thread_key: `ms:${m.conversationId}`, from_email: (m.from?.emailAddress.address ?? "").toLowerCase(), from_name: m.from?.emailAddress.name,
      subject: m.subject, body: (m.body?.contentType === "html" ? stripHtml(m.body.content) : m.body?.content ?? "").slice(0, 20_000), received_at: m.receivedDateTime,
      auth_ok: authOk(m.internetMessageHeaders?.find((h) => h.name.toLowerCase() === "authentication-results")?.value) });
    url = page["@odata.nextLink"];
    if (url && !url.startsWith("https://graph.microsoft.com/")) throw new Error("Unexpected next page address");
    if (out.length > MAX_MESSAGES) throw new Error("Too many waiting messages for one run; read the backlog by hand");
  }
  return out;
}

/** Polls every active mailbox that is due. Failures are counted in the database, which raises the alert. */
export async function pollMailboxes(admin: SupabaseClient, force = false) {
  const [{ data: accounts }, { data: set }] = await Promise.all([
    admin.from("mailbox_accounts").select("id, address, provider, checkpoint, last_polled_at").eq("enabled", true).is("revoked_at", null),
    admin.from("ops_settings").select("mailbox_poll_minutes").maybeSingle(),
  ]);
  const every = (set?.mailbox_poll_minutes ?? 5) * 60_000 - 30_000;
  const results: Record<string, unknown>[] = [];
  for (const a of (accounts ?? []) as Account[]) {
    if (!force && a.last_polled_at && Date.now() - Date.parse(a.last_polled_at) < every) continue;
    const started = new Date();
    try {
      const last = a.checkpoint && !Number.isNaN(Date.parse(a.checkpoint)) ? Date.parse(a.checkpoint) : Date.now() - 24 * 3_600_000;
      const since = new Date(last - OVERLAP_MS);
      const mail = a.provider === "gmail" ? await gmail(since) : a.provider === "microsoft" ? await microsoft(a.address, since) : [];
      const { data, error } = await admin.rpc("ingest_mail", { p_account_id: a.id, p_messages: mail, p_checkpoint: started.toISOString() });
      if (error) throw new Error(error.message);
      results.push({ mailbox: a.id, ...(data as object) });
    } catch (e) {
      const msg = e instanceof Error ? e.message.slice(0, 300) : "failed";
      await admin.rpc("mailbox_poll_failed", { p_account_id: a.id, p_error: msg });
      results.push({ mailbox: a.id, error: msg });
    }
  }
  return results;
}
