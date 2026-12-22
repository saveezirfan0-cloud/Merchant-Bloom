"use client";
import { useEffect } from "react";
import { useRouter } from "next/navigation";

/** Reads the page again every two minutes and when the tab comes back. Waits while someone is typing or the tab is hidden. */
export function AutoRefresh({ seconds = 120 }: { seconds?: number }) {
  const router = useRouter();
  useEffect(() => {
    const go = () => { if (!document.hidden && !document.activeElement?.closest("form")) router.refresh(); };
    const t = setInterval(go, seconds * 1000);
    document.addEventListener("visibilitychange", go);
    return () => { clearInterval(t); document.removeEventListener("visibilitychange", go); };
  }, [router, seconds]);
  return null;
}
