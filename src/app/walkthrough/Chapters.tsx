"use client";

const fmt = (t: number) => `${Math.floor(t / 60)}:${String(t % 60).padStart(2, "0")}`;

/** Clickable chapter list that jumps the video to each chapter. */
export function Chapters({ chapters, videoId }: { chapters: { t: number; title: string }[]; videoId: string }) {
  const seek = (t: number) => {
    const v = document.getElementById(videoId) as HTMLVideoElement | null;
    if (!v) return;
    v.currentTime = t;
    void v.play().catch(() => {});
    v.scrollIntoView({ behavior: "smooth", block: "nearest" });
  };
  return (
    <ol className="mt-2 space-y-0.5 text-sm">
      {chapters.map((c) => (
        <li key={c.t}>
          <button type="button" onClick={() => seek(c.t)}
            className="flex w-full gap-3 rounded-md px-2 py-1.5 text-left text-slate-700 hover:bg-emerald-50 hover:text-emerald-800">
            <span className="w-10 shrink-0 font-mono text-xs leading-5 text-emerald-700">{fmt(c.t)}</span>
            <span>{c.title}</span>
          </button>
        </li>
      ))}
    </ol>
  );
}
