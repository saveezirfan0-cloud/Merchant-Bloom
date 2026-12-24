"use client";
import { useEffect, useState } from "react";
import { button } from "@/components/ui";

const post = (body: object) => fetch("/api/alerts", { method: "POST", cache: "no-store", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });

/** Checks once a minute and shows a notice for each new alert, if this browser allows it. The server remembers which ones were shown, for each person. */
export function AlertWatch() {
  useEffect(() => {
    let stopped = false;
    async function check() {
      if (!("Notification" in window) || Notification.permission !== "granted") return;
      try {
        const r = await post({});
        if (!r.ok || stopped) return;
        for (const a of ((await r.json()) as { alerts: { id: number; text: string }[] }).alerts) {
          const n = new Notification("Merchant Bloom", { body: a.text, tag: `mb-${a.id}` });
          n.onshow = () => void post({ id: a.id, shown: true }).catch(() => {});
          n.onerror = () => void post({ id: a.id, shown: false }).catch(() => {});
          n.onclick = () => { window.focus(); window.location.href = "/inbox"; };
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
  if (state === "denied" || state === "unsupported") return <span className="text-xs text-slate-500">This browser does not allow desktop alerts. The badge in the menu still shows them, and the owner can turn on an e-mail instead.</span>;
  return <button type="button" className={button("secondary")} onClick={async () => setState(await Notification.requestPermission())}>Turn on desktop alerts</button>;
}
