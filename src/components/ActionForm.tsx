"use client";
import { useActionState, type ReactNode } from "react";
import { Alert, button, cx } from "@/components/ui";

type State = { error?: string; ok?: string };

/**
 * A form bound to a server action that returns { error } or { ok }.
 * Fields go in children; buttons may carry name/value to tell actions apart.
 */
export function ActionForm({ action, children, submit = "Save", variant = "primary", className, inline = false, resetOnOk = true, confirm }: {
  action: (prev: State, fd: FormData) => Promise<State>;
  children?: ReactNode;
  submit?: ReactNode | null;
  variant?: "primary" | "secondary" | "danger" | "ghost";
  className?: string;
  inline?: boolean;
  resetOnOk?: boolean;
  confirm?: string;
}) {
  const [state, formAction, pending] = useActionState<State, FormData>(action, {});
  return (
    <form action={formAction} key={resetOnOk && state.ok ? `ok:${state.ok}` : "form"}
      onSubmit={confirm ? (e) => { if (!window.confirm(confirm)) e.preventDefault(); } : undefined}
      className={cx(inline ? "flex flex-wrap items-end gap-2" : "space-y-3", className)}>
      {children}
      {submit !== null && (
        <div><button type="submit" disabled={pending} className={button(variant)}>{pending ? "Saving…" : submit}</button></div>
      )}
      {state.error && <div className={inline ? "basis-full" : ""}><Alert tone="red">{state.error}</Alert></div>}
      {state.ok && <div className={inline ? "basis-full" : ""}><Alert tone="green">{state.ok}</Alert></div>}
    </form>
  );
}
