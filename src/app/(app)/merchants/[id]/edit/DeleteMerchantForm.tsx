"use client";
import { useActionState } from "react";
import { Alert, button, input } from "@/components/ui";
import type { ChangeState } from "../../actions";

export function DeleteMerchantForm({ action }: { action: (p: ChangeState, fd: FormData) => Promise<ChangeState> }) {
  const [state, formAction, pending] = useActionState<ChangeState, FormData>(action, {});
  return (
    <form action={formAction} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      <p className="text-sm text-slate-600">Only merchants with no residual history can be deleted. The deletion is recorded in the audit log.</p>
      <div className="flex flex-wrap gap-2">
        <input name="confirm" placeholder='Type "DELETE"' className={input + " max-w-[200px]"} autoComplete="off" />
        <button disabled={pending} className={button("danger")}>{pending ? "Deleting…" : "Delete merchant"}</button>
      </div>
    </form>
  );
}
