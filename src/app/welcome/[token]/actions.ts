"use server";
import { createAdminClient } from "@/lib/supabase/admin";
import { sha256 } from "@/lib/server/crypto";
import { passwordProblem } from "@/lib/password";

type State = { error?: string; ok?: string };
/** Uses up the link, then sets the password and ends every older session. */
export async function setPassword(token: string, _p: State, fd: FormData): Promise<State> {
  const password = String(fd.get("password") ?? "");
  if (!/^[\w-]{40,50}$/.test(token)) return { error: "This link does not work." };
  const admin = createAdminClient(), hash = sha256(token), { data: i } = await admin.from("invitations").select("email").eq("token_hash", hash).maybeSingle();
  const bad = passwordProblem(password, String(fd.get("confirm") ?? ""), i?.email ?? "");
  if (bad) return { error: bad };
  const { data: id, error } = await admin.rpc("claim_invitation", { p_token_hash: hash });
  if (error || !id) return { error: "This link was already used, was cancelled or ran out. Ask for a new one." };
  const { error: e } = await admin.auth.admin.updateUserById(id as string, { password });
  if (e) return { error: `The password was not set (${e.message}). Ask for a new link.` };
  await admin.from("profiles").update({ must_change_password: false }).eq("id", id as string);
  await admin.rpc("end_sessions", { p_profile: id, p_reason: "Password set through a link" });
  return { ok: "Your password is set. You can sign in now." };
}
