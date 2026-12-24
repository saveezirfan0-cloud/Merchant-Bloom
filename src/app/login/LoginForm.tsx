"use client";
import { signIn, type LoginState } from "./actions";
import { input, label, button } from "@/components/ui";
import { useFormAction } from "@/components/useFormAction";

export function LoginForm({ next }: { next?: string }) {
  const { state, pending, form } = useFormAction<LoginState>(signIn, {});
  return (
    <form {...form} className="space-y-4">
      <input type="hidden" name="next" value={next ?? ""} />
      <div>
        <label htmlFor="email" className={label}>Email</label>
        <input id="email" name="email" type="email" autoComplete="email" required className={input} />
      </div>
      <div>
        <label htmlFor="password" className={label}>Password</label>
        <input id="password" name="password" type="password" autoComplete="current-password" required className={input} />
      </div>
      {state.error && <p className="text-sm text-rose-600" role="alert">{state.error}</p>}
      <button type="submit" disabled={pending} className={button("primary", "w-full py-2.5")}>
        {pending ? "Signing in…" : "Sign in"}
      </button>
    </form>
  );
}
