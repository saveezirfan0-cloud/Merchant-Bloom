"use client";
import { useActionState, useRef, useState, useEffect } from "react";
import { useRouter } from "next/navigation";
import { Alert, button, input, label } from "@/components/ui";
import type { SignState } from "./actions";

type A = (p: SignState, fd: FormData) => Promise<SignState>;

export function CodeStep({ send, verify, hint }: { send: (p: SignState) => Promise<SignState>; verify: A; hint: string }) {
  const router = useRouter();
  const [s, sendAction, sending] = useActionState<SignState, FormData>((p) => send(p), {});
  const [v, verifyAction, checking] = useActionState<SignState, FormData>(verify, {});
  useEffect(() => { if (v.step === "document") router.refresh(); }, [v, router]);
  return (
    <div className="space-y-4">
      <p className="text-sm text-slate-600">To protect this agreement, we send a one-time code to <b>{hint}</b>.</p>
      <form action={sendAction}><button disabled={sending} className={button(s.step === "sent" ? "secondary" : "primary")}>{sending ? "Sending…" : s.step === "sent" ? "Send a new code" : "Send me a code"}</button></form>
      {s.error && <Alert tone="red">{s.error}</Alert>}{s.ok && <Alert tone="green">{s.ok}</Alert>}
      {s.step === "sent" && <form action={verifyAction} className="flex items-end gap-2"><label className="block"><span className={label}>6-digit code</span><input name="code" inputMode="numeric" autoComplete="one-time-code" maxLength={6} required autoFocus className={input + " w-36 tracking-widest"} /></label><button disabled={checking} className={button("primary")}>{checking ? "Checking…" : "Open the agreement"}</button></form>}
      {v.error && <Alert tone="red">{v.error}</Alert>}
    </div>
  );
}

function Pad({ name }: { name: string }) {
  const ref = useRef<HTMLCanvasElement>(null); const [data, setData] = useState(""); const down = useRef(false);
  const at = (e: React.PointerEvent) => { const c = ref.current!, r = c.getBoundingClientRect(); return [(e.clientX - r.left) * (c.width / r.width), (e.clientY - r.top) * (c.height / r.height)] as const; };
  const ctx = () => ref.current!.getContext("2d")!;
  return (
    <div>
      <canvas ref={ref} width={600} height={160} aria-label="Signature area" className="w-full touch-none rounded-lg border border-slate-300 bg-white"
        onPointerDown={(e) => { ref.current!.setPointerCapture(e.pointerId); down.current = true; const c = ctx(); c.lineWidth = 3; c.lineCap = "round"; c.strokeStyle = "#0f172a"; c.beginPath(); c.moveTo(...at(e)); }}
        onPointerMove={(e) => { if (down.current) { const c = ctx(); c.lineTo(...at(e)); c.stroke(); } }}
        onPointerUp={() => { down.current = false; setData(ref.current!.toDataURL("image/png")); }} />
      <input type="hidden" name={name} value={data} />
      <button type="button" className="mt-1 text-xs text-slate-500 underline" onClick={() => { ctx().clearRect(0, 0, 600, 160); setData(""); }}>Clear</button>
    </div>
  );
}

export function SignForm({ complete, decline, fileName }: { complete: A; decline: A; fileName: string }) {
  const [s, sign, busy] = useActionState<SignState, FormData>(complete, {});
  const [d, no, declining] = useActionState<SignState, FormData>(decline, {});
  const [kind, setKind] = useState<"typed" | "drawn">("typed"); const [typed, setTyped] = useState("");
  if (s.step === "done") return <Alert tone="green" title="Signed. Thank you."><p>Your agreement is complete.</p>{s.pdf ? <a className="mt-2 inline-block font-medium underline" download={fileName} href={`data:application/pdf;base64,${s.pdf}`}>Download your signed copy</a> : <p>Merchant Bloom will send you the signed copy.</p>}</Alert>;
  if (s.step === "review") return <Alert tone="amber" title="Received, one check left">The name, business or e-mail you entered differs from what we have. Merchant Bloom will confirm it with you before the agreement is final.</Alert>;
  if (d.step === "declined") return <Alert tone="amber" title="You declined">Nothing was signed. Merchant Bloom has been told.</Alert>;
  return (
    <div className="space-y-6">
      <form action={sign} className="space-y-4">
        <div className="grid gap-3 sm:grid-cols-3">
          <label><span className={label}>Your full name</span><input name="name" autoComplete="name" required className={input} /></label>
          <label><span className={label}>Legal business name</span><input name="legal_name" autoComplete="organization" required className={input} /></label>
          <label><span className={label}>Your e-mail</span><input name="email" type="email" autoComplete="email" required className={input} /></label>
        </div>
        <fieldset><legend className={label}>Signature</legend>
          <div className="mb-2 flex gap-4 text-sm">{(["typed", "drawn"] as const).map((k) => <label key={k} className="flex items-center gap-1.5"><input type="radio" name="kind" value={k} checked={kind === k} onChange={() => setKind(k)} />{k === "typed" ? "Type" : "Draw"}</label>)}</div>
          {kind === "typed" ? <><input name="typed" value={typed} onChange={(e) => setTyped(e.target.value)} required minLength={2} aria-label="Type your signature" className={input} /><p className="mt-2 min-h-10 font-serif text-3xl italic text-slate-800">{typed}</p></> : <Pad name="drawn" />}
        </fieldset>
        <label className="flex items-start gap-2 text-sm text-slate-700"><input type="checkbox" name="consent" required className="mt-1" /><span>I have read this agreement. I agree to sign it electronically, and I understand that this has the same effect as signing on paper. I can ask for a paper copy instead.</span></label>
        {s.error && <Alert tone="red">{s.error}</Alert>}
        <button disabled={busy} className={button("primary")}>{busy ? "Signing…" : "Sign agreement"}</button>
      </form>
      <details className="text-sm text-slate-600"><summary className="cursor-pointer">I do not want to sign</summary><form action={no} className="mt-2 flex flex-wrap items-end gap-2"><input name="reason" placeholder="Reason (optional)" aria-label="Reason" className={input + " max-w-sm"} /><button disabled={declining} className={button("secondary")}>Decline</button></form>{d.error && <Alert tone="red">{d.error}</Alert>}</details>
    </div>
  );
}
