"use client";
import { useActionState } from "react";
import { Alert, button, input, label } from "@/components/ui";
import { useFormAction, whenOk } from "@/components/useFormAction";
import {
  changePassword, confirmEnrollment, startEnrollment, verifyCode,
  type CodeState, type EnrollState, type PwState,
} from "./actions";

export function PasswordForm() {
  const { state, pending, key, form } = useFormAction<PwState>(changePassword, {}, whenOk);
  return (
    <form key={key} {...form} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      {state.ok && <Alert tone="green">{state.ok}</Alert>}
      <div><label className={label} htmlFor="password">New password</label>
        <input id="password" name="password" type="password" autoComplete="new-password" minLength={12} required className={input} /></div>
      <div><label className={label} htmlFor="confirm">Repeat new password</label>
        <input id="confirm" name="confirm" type="password" autoComplete="new-password" minLength={12} required className={input} /></div>
      <p className="text-xs text-slate-500">At least 12 characters. A short sentence works well.</p>
      <button disabled={pending} className={button("primary")}>{pending ? "Saving…" : "Update password"}</button>
    </form>
  );
}

function CodeInput() {
  return (
    <div><label className={label} htmlFor="code">6-digit code</label>
      <input id="code" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 ]{6,7}" maxLength={7} required
        className={input + " w-40 font-mono tracking-widest"} /></div>
  );
}

export function EnrollMfa() {
  const [enroll, start, starting] = useActionState<EnrollState>(startEnrollment, {});
  const confirm = enroll.factorId ? confirmEnrollment.bind(null, enroll.factorId) : null;
  return (
    <div className="space-y-4">
      {enroll.error && <Alert tone="red">{enroll.error}</Alert>}
      {!enroll.factorId ? (
        <form action={start}>
          <button disabled={starting} className={button("primary")}>{starting ? "Preparing…" : "Set up authenticator app"}</button>
        </form>
      ) : (
        <div className="grid gap-6 sm:grid-cols-[auto,1fr]">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src={enroll.qr} alt="QR code for your authenticator app" width={176} height={176} className="rounded-lg border border-slate-200 bg-white p-2" />
          <div className="space-y-3 text-sm text-slate-600">
            <p>Scan the code with Google Authenticator, 1Password, Authy or similar, then enter the 6-digit code it shows.</p>
            <p className="text-xs">Can&apos;t scan? Enter this key: <code className="break-all rounded bg-slate-100 px-1.5 py-0.5">{enroll.secret}</code></p>
            {confirm && <ConfirmForm action={confirm} />}
          </div>
        </div>
      )}
    </div>
  );
}

function ConfirmForm({ action }: { action: (p: CodeState, fd: FormData) => Promise<CodeState> }) {
  const { state, pending, form } = useFormAction<CodeState>(action, {});
  return (
    <form {...form} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      <CodeInput />
      <button disabled={pending} className={button("primary")}>{pending ? "Checking…" : "Turn on two-factor"}</button>
    </form>
  );
}

export function VerifyMfa() {
  const { state, pending, form } = useFormAction<CodeState>(verifyCode, {});
  return (
    <form {...form} className="space-y-3">
      {state.error && <Alert tone="red">{state.error}</Alert>}
      <CodeInput />
      <button disabled={pending} className={button("primary")}>{pending ? "Checking…" : "Verify"}</button>
    </form>
  );
}
