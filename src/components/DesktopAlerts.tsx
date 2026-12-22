"use client";
import { useEffect, useState } from "react";
import { button } from "@/components/ui";

type A = { id: number; title: string; severity: string; href: string | null };
const KEY = "mb-last-alert";
const read = () => { try { return Number(localStorage.getItem(KEY) ?? 0); } catch { return 0; } };
const write = (n: number) => { try { localStorage.setItem(KEY, String(n)); } catch { /* storage may be off */ } };

/** Checks once a minute and shows a desktop notice for each new alert, if this browser allows it. */
export function AlertWatch() {
  useEffect(() => {
    let stopped = false;
    async function check() {
      if (!("Notification" in window) || Notification.permission !== "granted") return;
      try {
        const r = await fetch("/api/alerts", { cache: "no-store" });
        if (!r.ok || stopped) return;
        const { alerts } = (await r.json()) as { alerts: A[] }, last = read(), fresh = alerts.filter((a) => a.id > last);
        if (!fresh.length) return;
        write(Math.max(...fresh.map((a) => a.id)));
        // Titles only. Details stay behind the sign-in.
        for (const a of fresh.slice(0, 3)) {
          const n = new Notification("Merchant Bloom", { body: a.title, tag: `mb-${a.id}` });
          n.onclick = () => { window.focus(); window.location.href = a.href ?? "/inbox"; };
        }
      } catch { /* offline: try again in a minute */ }
    }
    void check();
    const t = setInterval(check, 60_000);
    return () => { stopped = true; clearInterval(t); };
  }, []);
  return null;
}
export function EnableAlerts() {
  const [state, setState] = useState<string>("");
  useEffect(() => { setState("Notification" in window ? Notification.permission : "unsupported"); }, []);
  if (state === "granted") return <span className="text-xs text-emerald-700">Desktop alerts are on in this browser.</span>;
  if (state === "denied" || state === "unsupported") return <span className="text-xs text-slate-500">This browser does not allow desktop alerts. The badge in the menu still shows them.</span>;
  return <button type="button" className={button("secondary")} onClick={async () => setState(await Notification.requestPermission())}>Turn on desktop alerts</button>;
}
