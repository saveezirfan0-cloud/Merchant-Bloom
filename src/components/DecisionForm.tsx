"use client";
import { useState } from "react";
import { Alert, button, input } from "@/components/ui";
import { useFormAction } from "@/components/useFormAction";

type State = { error?: string; ok?: string };

/** Approve / reject buttons for the owner. Rejecting asks for a reason. */
export function DecisionForm({ action, compact = false }: { action: (p: State, fd: FormData) => Promise<State>; compact?: boolean }) {
  const { state, pending, form } = useFormAction<State>(action, {});
  const [rejecting, setRejecting] = useState(false);
  if (state.ok) return <Alert tone="green">{state.ok}</Alert>;
  return (
    <form {...form} className="space-y-2">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {rejecting ? (
        <>
          <input name="note" required minLength={3} maxLength={1000} placeholder="Reason for rejecting (staff will see it)" className={input} autoFocus />
          <div className="flex gap-2">
            <button name="decision" value="reject" disabled={pending} className={button("danger")}>{pending ? "Saving…" : "Reject"}</button>
            <button type="button" onClick={() => setRejecting(false)} className={button("ghost")}>Back</button>
          </div>
        </>
      ) : (
        <>
          {!compact && <input name="note" maxLength={1000} placeholder="Note (optional)" className={input} />}
          <div className="flex gap-2">
            <button name="decision" value="approve" disabled={pending} className={button("primary")}>{pending ? "Saving…" : "Approve"}</button>
            <button type="button" onClick={() => setRejecting(true)} className={button("secondary")}>Reject…</button>
          </div>
        </>
      )}
    </form>
  );
}
