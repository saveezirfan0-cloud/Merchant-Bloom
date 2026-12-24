"use server";
import { cookies, headers } from "next/headers";
import { createAdminClient } from "@/lib/supabase/admin";
import { newCode, newToken, sha256 } from "@/lib/server/crypto";
import { dispatchOutbox } from "@/lib/server/mailer";
import { sealEnvelope } from "@/lib/server/seal";
import { drawnOk } from "@/lib/server/signature";
import { clientIp } from "@/lib/server/site";

// No account is involved here: the link proves nothing by itself, the one-time code proves control of the mailbox.
export type SignState = { error?: string; ok?: string; step?: "sent" | "document" | "done" | "review" | "declined"; pdf?: string; name?: string };
const COOKIE = "mb_sign";
const ok = (t: string) => /^[\w-]{40,50}$/.test(t);
async function who() { const h = await headers(); return { ip: clientIp(h), agent: (h.get("user-agent") ?? "").slice(0, 300) }; }
const f = (fd: FormData, k: string, n = 200) => String(fd.get(k) ?? "").trim().slice(0, n);

export async function sendCode(token: string, _p: SignState): Promise<SignState> {
  if (!ok(token)) return { error: "This link is not valid." };
  const admin = createAdminClient(), code = newCode();
  const { data } = await admin.rpc("signer_send_code", { p_token_hash: sha256(token), p_code_hash: sha256(`${token}:${code}`), p_code: code });
  if (data !== "sent") return { error: data === "too_many" ? "Too many codes were sent. Try again in an hour." : "This agreement can no longer be signed." };
  await dispatchOutbox(admin).catch(() => undefined);
  return { step: "sent", ok: "We sent a 6-digit code to your e-mail. It works for 10 minutes." };
}

export async function verifyCode(token: string, _p: SignState, fd: FormData): Promise<SignState> {
  if (!ok(token)) return { error: "This link is not valid." };
  const code = f(fd, "code").replace(/\D/g, ""), session = newToken();
  const { data } = await createAdminClient().rpc("signer_verify_code", { p_token_hash: sha256(token), p_code_hash: sha256(`${token}:${code}`), p_session_hash: sha256(session), p_ip: (await who()).ip });
  if (data !== "ok") return { step: "sent", error: { wrong: "That code is not right.", expired: "That code has expired. Ask for a new one.", too_many: "Too many wrong codes. Ask for a new one." }[data as string] ?? "This link is not valid." };
  (await cookies()).set(COOKIE, session, { httpOnly: true, sameSite: "strict", secure: process.env.NODE_ENV === "production", path: `/sign/${token}`, maxAge: 7200 });
  return { step: "document" };
}

export async function complete(token: string, _p: SignState, fd: FormData): Promise<SignState> {
  const session = (await cookies()).get(COOKIE)?.value;
  if (!ok(token) || !session) return { error: "Your session ended. Reload the page and ask for a new code." };
  const kind = f(fd, "kind"), signature = kind === "drawn" ? String(fd.get("drawn") ?? "") : f(fd, "typed");
  if (kind === "drawn" && !drawnOk(signature)) return { error: "Draw your signature again, or type it instead." };
  const admin = createAdminClient(), w = await who();
  const { data, error } = await admin.rpc("signer_complete", { p_token_hash: sha256(token), p_session_hash: sha256(session), p_name: f(fd, "name"), p_legal_name: f(fd, "legal_name"), p_email: f(fd, "email"),
    p_consent: fd.get("consent") === "on", p_kind: kind, p_signature: signature, p_ip: w.ip, p_agent: w.agent });
  if (error) return { error: "Something went wrong. Nothing was signed. Please try again." };
  const r = data as { result: string; id?: string };
  if (r.result === "review") return { step: "review" };
  if (r.result === "already") return { step: "done" };
  if (r.result !== "signed") return { error: { consent: "Tick the box to agree to sign electronically.", signature: "Add your signature.", closed: "This agreement can no longer be signed.", invalid: "Your session ended. Reload the page." }[r.result] ?? "This agreement can no longer be signed." };
  // The signature is saved. If sealing fails it is retried by the scheduled job.
  const pdf = await sealEnvelope(admin, r.id!).catch((e) => { console.error("seal failed", e instanceof Error ? e.message : "unknown"); return null; });
  return { step: "done", pdf: pdf ? Buffer.from(pdf).toString("base64") : undefined };
}

export async function decline(token: string, _p: SignState, fd: FormData): Promise<SignState> {
  const session = (await cookies()).get(COOKIE)?.value;
  if (!ok(token) || !session) return { error: "Your session ended. Reload the page." };
  const { data } = await createAdminClient().rpc("signer_decline", { p_token_hash: sha256(token), p_session_hash: sha256(session), p_reason: f(fd, "reason", 500) });
  return data === "declined" ? { step: "declined" } : { error: "This agreement can no longer be changed." };
}
