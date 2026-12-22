"use server";
import { requireRole } from "@/lib/auth";
import { type FormState, rpc, str } from "@/lib/form";
export async function sendRequest(_p: FormState, fd: FormData): Promise<FormState> {
  await requireRole("merchant");
  return rpc("merchant_request", { p_kind: str(fd, "kind"), p_subject: str(fd, "subject", 200), p_body: str(fd, "body", 4000) }, (r) => `Sent. Your reference is ${r as string}.`, ["/portal"]);
}
