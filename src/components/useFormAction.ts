"use client";
import { startTransition, useActionState, useEffect, useRef, useState, type FormEvent } from "react";
import { plainError } from "@/lib/plain-error";

type Result = { error?: string; ok?: string };
type Action<S> = (prev: Awaited<S>, fd: FormData) => S | Promise<S>;

/**
 * useActionState for every form in the app. React empties a <form action> after each action, also after an error;
 * sending it from onSubmit keeps what was typed. `clear` says when to start with a fresh form, normally after success.
 * Use: <form key={f.key} {...f.form}>. `before` may stop the submit by returning false.
 */
export function useFormAction<S extends Result>(action: Action<S>, initial: Awaited<S>, clear: (s: Awaited<S>) => boolean = () => false, before?: () => boolean) {
  const [state, run, pending] = useActionState<S, FormData>(action, initial);
  const [seen, setSeen] = useState({ state, key: 0 });
  if (seen.state !== state) setSeen({ state, key: seen.key + (clear(state) ? 1 : 0) });
  const busy = useRef(false);
  useEffect(() => { if (!pending) busy.current = false; }, [pending]);

  const onSubmit = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    if (busy.current || (before && !before())) return;
    busy.current = true;
    const fd = new FormData(e.currentTarget), by = (e.nativeEvent as SubmitEvent).submitter as HTMLButtonElement | null;
    if (by?.name) fd.append(by.name, by.value);
    startTransition(() => run(fd));
  };
  return { state: { ...state, error: plainError(state.error) }, pending, key: seen.key, form: { action: run, onSubmit } };
}
export const whenOk = (s: Result) => Boolean(s.ok);
