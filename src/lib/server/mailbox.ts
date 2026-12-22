import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";
import { sha256 } from "./crypto";

/**
 * Read-only inbox adapters. They only ever call "list" and "get": nothing is
 * marked read, moved, sent or deleted. Credentials live in the server's environment.
 *   Gmail      GMAIL_CLIENT_ID, GMAIL_CLIENT_SECRET, GMAIL_REFRESH_TOKEN  (scope gmail.readonly)
 *   Microsoft  MS_TENANT_ID, MS_CLIENT_ID, MS_CLIENT_SECRET              (Mail.Read, limited to the mailbox)
 */
export type Mail = { message_id: string; thread_key: string; from_email: string; from_name?: string; subject?: string; body?: string; received_at?: string; auth_ok?: boolean; unread?: boolean };
type Account = { id: string; address: string; provider: "gmail" | "microsoft" | "demo"; checkpoint: string | null; last_polled_at: string | null };

const OVERLAP_MS = 10 * 60_000;   // re-read a little; the database drops repeats by message ID
const MAX_MESSAGES = 2000;
const MAX_HTML = 200_000;           // an e-mail can be 25 MB; only the first 20,000 characters of text are kept

class HttpError extends Error { constructor(message: string, readonly status: number) { super(message); } }

async function json<T>(url: string, init: RequestInit = {}): Promise<T> {
  const r = await fetch(url, { ...init, signal: AbortSignal.timeout(20_000), cache: "no-store" });
  if (!r.ok) throw new HttpError(`${new URL(url).hostname} answered ${r.status}`, r.status);
  return r.json() as Promise<T>;
}

const need = (...names: string[]) => {
  const missing = names.filter((n) => !process.env[n]);
  if (missing.length) throw new Error(`Not connected yet (${missing.join(", ")} missing)`);
  return names.map((n) => process.env[n]!);
};
/** The one sender of a From header. The display name is free text and can hold somebody else's address, so anything unclear is not ok. */
export function address(header: string): { email: string; name: string; ok: boolean } {
  const h = header.slice(0, 1000), bare = h.replace(/"(?:[^"\\]|\\.)*"/g, " ");
  const m = /^([^<>]*)<([^\s<>@,]+@[^\s<>@,]+)>\s*$/.exec(bare) ?? /^()\s*([^\s<>@,()]+@[^\s<>@,()]+)\s*$/.exec(bare);
  if (!m || (m[1].includes("@") && m[1].trim().toLowerCase() !== m[2].toLowerCase())) return { email: h.trim().slice(0, 200).toLowerCase(), name: "", ok: false };
  return { email: m[2].toLowerCase(), name: m[1] || h.includes("<") ? h.slice(0, h.lastIndexOf("<")).replace(/"/g, "").trim() : "", ok: true };
}
/** The database refuses NUL, half of an emoji (left by cutting the text) and very long IDs. */
const clean = (s: string | undefined) => s?.replace(/\u0000/g, "").replace(/[\ud800-\udfff]/gu, "\ufffd");
const shortId = (id: string) => (id.length > 500 ? `long:${sha256(id)}` : id);
const cleanMail = (m: Mail) => { const c = Object.fromEntries(Object.entries(m).map(([k, v]) => [k, typeof v === "string" ? clean(v) : v])) as Mail; return { ...c, message_id: shortId(c.message_id), thread_key: shortId(c.thread_key) }; };
/** Stands in for a message that could not be read, so somebody opens it by hand and the rest goes on. */
const unreadable = (id: string): Mail => ({ message_id: id, thread_key: id, from_email: "unknown", subject: "A message could not be read", body: "The CRM could not read this message. Open it in the mailbox.", received_at: new Date().toISOString(), auth_ok: false, unread: true });
/** False only when the receiving mail service says the sender address failed DMARC (or SPF and DKIM both). */
export function authOk(results: string | undefined) {
  if (!results) return true;
  if (/dmarc=fail/i.test(results)) return false;
  return !(/spf=(fail|softfail)/i.test(results) && !/dkim=pass/i.test(results));
}
/** Cut first, and every pattern reads the text once: a hostile message must not keep the job busy. */
export const stripHtml = (h: string) => h.slice(0, MAX_HTML).replace(/<(style|script)\b[\s\S]*?(?:<\/\1\s*>|$)/gi, " ").replace(/<br\s*\/?>|<\/p>/gi, "\n").replace(/<[^<>]*>/g, " ").replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/[ \t]+/g, " ").trim();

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
  const out: Mail[] = []; let failed = 0;
  for (const id of ids.reverse()) { let fetched = false; try {
    const m = await json<{ threadId: string; internalDate: string; payload: GPart }>(`${api}/${id}?format=full`, { headers });
    fetched = true;
    const h = (n: string) => m.payload.headers?.find((x) => x.name.toLowerCase() === n)?.value;
    const from = address(h("from") ?? ""), one = m.payload.headers?.filter((x) => x.name.toLowerCase() === "from").length === 1;
    out.push({ message_id: h("message-id") ?? `gmail:${id}`, thread_key: `gmail:${m.threadId}`, from_email: from.email, from_name: from.name, subject: h("subject"),
      body: gmailBody(m.payload).slice(0, 20_000), received_at: new Date(Number(m.internalDate)).toISOString(), auth_ok: from.ok && one && authOk(h("authentication-results")) });
  } catch (e) {
    // A message that makes no sense is set aside. When Gmail does not hand over any, or more than three, the mailbox itself is the problem.
    if (!fetched && (++failed > 3 || failed === ids.length || (e instanceof HttpError && [401, 403, 429].includes(e.status)))) throw e;
    out.push(unreadable(`gmail:${id}`));
  } }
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

/** Hands the messages to the database. If it refuses the lot, they go one by one, so a single bad one cannot hold back the rest. */
async function ingest(admin: SupabaseClient, account: string, mail: Mail[], checkpoint: string) {
  const send = (m: Mail[], cp: string | null) => admin.rpc("ingest_mail", { p_account_id: account, p_messages: m, p_checkpoint: cp });
  const all = await send(mail, checkpoint);
  if (!all.error) return { ...(all.data as object), unread: mail.filter((m) => m.unread).length };
  let unread = 0;
  for (const m of mail) if ((await send([m], null)).error) {
    const { error } = await send([unreadable(`unread:${sha256(m.message_id)}`)], null);
    if (error) throw new Error(error.message);
    unread++;
  }
  const { error } = await send([], checkpoint);
  if (error) throw new Error(error.message);
  return { new: mail.length, unread };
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
      results.push({ mailbox: a.id, ...(await ingest(admin, a.id, mail.map(cleanMail), started.toISOString())) });
    } catch (e) {
      const msg = e instanceof Error ? e.message.slice(0, 300) : "failed";
      await admin.rpc("mailbox_poll_failed", { p_account_id: a.id, p_error: msg });
      results.push({ mailbox: a.id, error: msg });
    }
  }
  return results;
}
