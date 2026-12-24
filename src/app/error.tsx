"use client";
import Link from "next/link";
import { useEffect } from "react";
import { button } from "@/components/ui";

/** Shown instead of a white page when something fails that a screen did not expect. */
export default function ErrorPage({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  useEffect(() => { console.error(error); }, [error]);
  return (
    <main className="mx-auto max-w-lg px-4 py-24 text-center">
      <h1 className="text-xl font-semibold text-slate-900">Something went wrong</h1>
      <p className="mt-2 text-sm text-slate-600">Your last step may not be saved. Try again, or sign in again if you were away for a while.</p>
      {error.digest && <p className="mt-2 text-xs text-slate-500">Reference {error.digest}</p>}
      <div className="mt-6 flex justify-center gap-2">
        <button type="button" onClick={reset} className={button("primary")}>Try again</button>
        <Link href="/login" className={button("secondary")}>Sign in</Link>
      </div>
    </main>
  );
}
