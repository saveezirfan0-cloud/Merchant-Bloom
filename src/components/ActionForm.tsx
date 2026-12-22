"use client";
import type { ReactNode } from "react";
import { Alert, button, cx } from "@/components/ui";
import { useFormAction, whenOk } from "@/components/useFormAction";

type State = { error?: string; ok?: string };

/**
 * A form bound to a server action that returns { error } or { ok }.
 * Fields go in children; buttons may carry name/value to tell actions apart.
 * What was typed stays after an error. After success the form starts empty, unless resetOnOk is false (forms that edit a saved record).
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
  const { state, pending, key, form } = useFormAction<State>(action, {}, resetOnOk ? whenOk : undefined, confirm ? () => window.confirm(confirm) : undefined);
  return (
    <form key={key} {...form} className={cx(inline ? "flex flex-wrap items-end gap-2" : "space-y-3", className)}>
      {children}
      {submit !== null && (
        <div><button type="submit" disabled={pending} className={button(variant)}>{pending ? "Saving…" : submit}</button></div>
      )}
      {state.error && <div className={inline ? "basis-full" : ""}><Alert tone="red">{state.error}</Alert></div>}
      {state.ok && <div className={inline ? "basis-full" : ""}><Alert tone="green">{state.ok}</Alert></div>}
    </form>
  );
}
