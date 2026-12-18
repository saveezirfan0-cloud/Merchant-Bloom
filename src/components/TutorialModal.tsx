"use client";
import { useCallback, useEffect, useRef, useState } from "react";

export type TutorialKind = "team" | "partner";

const VIDEOS: Record<TutorialKind, { src: string; poster: string; captions: string; title: string; length: string }> = {
  team: {
    src: "/tutorial/team-tour.mp4", poster: "/tutorial/team-tour.jpg", captions: "/tutorial/team-tour.vtt",
    title: "Welcome to Merchant Bloom", length: "about 2 minutes",
  },
  partner: {
    src: "/tutorial/partner-tour.mp4", poster: "/tutorial/partner-tour.jpg", captions: "/tutorial/partner-tour.vtt",
    title: "Welcome to your partner portal", length: "under a minute",
  },
};

export const OPEN_TUTORIAL_EVENT = "mb:open-tutorial";
const storageKey = (userId: string) => `mb-tutorial-seen:v1:${userId}`;

/**
 * Narrated walkthrough video. Opens automatically the first time each user
 * signs in on a browser, and again from "Watch the tutorial" in the sidebar.
 */
export function TutorialModal({ kind, userId }: { kind: TutorialKind; userId: string }) {
  const [open, setOpen] = useState(false);
  const dialogRef = useRef<HTMLDivElement>(null);
  const videoRef = useRef<HTMLVideoElement>(null);
  const v = VIDEOS[kind];

  useEffect(() => {
    try { if (!localStorage.getItem(storageKey(userId))) setOpen(true); } catch { /* storage blocked: don't nag */ }
    const onOpen = () => setOpen(true);
    window.addEventListener(OPEN_TUTORIAL_EVENT, onOpen);
    return () => window.removeEventListener(OPEN_TUTORIAL_EVENT, onOpen);
  }, [userId]);

  const close = useCallback(() => {
    videoRef.current?.pause();
    try { localStorage.setItem(storageKey(userId), new Date().toISOString()); } catch { /* ignore */ }
    setOpen(false);
  }, [userId]);

  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") close(); };
    document.addEventListener("keydown", onKey);
    dialogRef.current?.focus();
    return () => document.removeEventListener("keydown", onKey);
  }, [open, close]);

  if (!open) return null;
  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/70 p-4 backdrop-blur-sm print:hidden"
      onClick={(e) => { if (e.target === e.currentTarget) close(); }}>
      <div ref={dialogRef} tabIndex={-1} role="dialog" aria-modal="true" aria-labelledby="tutorial-title"
        className="max-h-[calc(100vh-2rem)] w-full max-w-4xl overflow-y-auto rounded-2xl bg-white shadow-2xl outline-none" data-tutorial-modal>
        <div className="flex items-start justify-between gap-4 border-b border-slate-200 px-6 py-4">
          <div className="min-w-0">
            <h2 id="tutorial-title" className="text-lg font-semibold text-slate-900">{v.title}</h2>
            <p className="text-sm text-slate-500">A narrated tour of the screens you&apos;ll use, {v.length}. Captions are on; use the CC button to turn them off.</p>
          </div>
          <button onClick={close} aria-label="Close tutorial" className="shrink-0 rounded-lg p-1.5 text-slate-400 hover:bg-slate-100 hover:text-slate-700">
            <svg viewBox="0 0 20 20" className="h-5 w-5" fill="none" stroke="currentColor" strokeWidth="1.8"><path d="M5 5l10 10M15 5L5 15" strokeLinecap="round" /></svg>
          </button>
        </div>
        <video ref={videoRef} className="aspect-[16/10] w-full bg-slate-900" controls playsInline preload="metadata" poster={v.poster}>
          <source src={v.src} type="video/mp4" />
          <track kind="captions" src={v.captions} srcLang="en" label="English" default />
          Your browser can&apos;t play this video.
        </video>
        <div className="flex flex-col gap-3 px-6 py-3 sm:flex-row sm:items-center sm:justify-between">
          <p className="text-xs text-slate-500">You can watch this again any time from <b>Watch the tutorial</b> in the sidebar.</p>
          <button onClick={close} className="rounded-lg bg-slate-900 px-4 py-2 text-sm font-medium text-white hover:bg-slate-800">
            Start using Merchant Bloom
          </button>
        </div>
      </div>
    </div>
  );
}

export function OpenTutorialButton({ className }: { className?: string }) {
  return (
    <button type="button" className={className} onClick={() => window.dispatchEvent(new Event(OPEN_TUTORIAL_EVENT))}>
      Watch the tutorial
    </button>
  );
}
