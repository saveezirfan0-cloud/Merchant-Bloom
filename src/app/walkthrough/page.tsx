import type { Metadata } from "next";
import Link from "next/link";
import { Logo } from "@/components/Logo";
import { Chapters } from "./Chapters";
import chapters from "./chapters.json";

export const metadata: Metadata = { title: "Product walkthrough" };

const notBuilt = [
  "A sales lead pipeline before a merchant signs",
  "Task reminders and email notifications",
  "Live processor API feeds (imports are CSV today)",
  "Accounting and e-signature integrations",
];

/** Public training / product video. Synthetic demo data only; no sign-in needed. */
export default function WalkthroughPage() {
  return (
    <main className="min-h-screen bg-slate-50">
      <header className="border-b border-slate-200 bg-white">
        <div className="mx-auto flex max-w-6xl items-center justify-between gap-4 px-4 py-3 sm:px-6">
          <div className="flex items-center gap-3">
            <Logo className="h-8 w-8" />
            <span className="font-semibold text-slate-900">Merchant Bloom</span>
          </div>
          <Link href="/login" className="text-sm font-medium text-emerald-700 hover:text-emerald-800">Sign in →</Link>
        </div>
      </header>
      <div className="mx-auto max-w-6xl px-4 py-8 sm:px-6">
        <h1 className="text-2xl font-semibold text-slate-900">Product walkthrough</h1>
        <p className="mt-1 text-sm text-slate-600">
          About 6 minutes: one merchant from sign-up to an active account, staff proposals and owner approvals,
          imports, reporting, permissions and partner isolation. All records are synthetic test data; narration is text-to-speech.
        </p>
        <div className="mt-6 grid gap-6 lg:grid-cols-[minmax(0,1fr)_280px]">
          <div className="min-w-0">
            <video id="walkthrough-video" controls preload="metadata" playsInline poster="/walkthrough/merchant-bloom-walkthrough.jpg"
              className="aspect-[8/5] w-full rounded-xl border border-slate-200 bg-black shadow-sm">
              <source src="/walkthrough/merchant-bloom-walkthrough.mp4" type="video/mp4" />
              <track kind="captions" src="/walkthrough/merchant-bloom-walkthrough.vtt" srcLang="en" label="English" />
              Your browser can&apos;t play this video. <a href="/walkthrough/merchant-bloom-walkthrough.mp4">Download it</a>.
            </video>
            <p className="mt-2 text-xs text-slate-500">
              Captions are available from the player menu. <a className="underline" href="/walkthrough/merchant-bloom-walkthrough.mp4" download>Download the video</a>.
            </p>
          </div>
          <aside className="space-y-6">
            <section className="rounded-xl border border-slate-200 bg-white p-4">
              <h2 className="text-sm font-semibold text-slate-900">Chapters</h2>
              <Chapters chapters={chapters} videoId="walkthrough-video" />
            </section>
            <section className="rounded-xl border border-slate-200 bg-white p-4 text-sm">
              <h2 className="font-semibold text-slate-900">Not built yet</h2>
              <p className="mt-1 text-xs text-slate-500">Everything in the video is working software. These are out of scope for now:</p>
              <ul className="mt-2 space-y-1 text-slate-700">{notBuilt.map((n) => <li key={n}>• {n}</li>)}</ul>
            </section>
          </aside>
        </div>
      </div>
    </main>
  );
}
