import { button, input } from "@/components/ui";
export function RangeForm({ from, to }: { from: string; to: string }) {
  return <form className="flex flex-wrap items-center gap-2"><input type="month" name="from" defaultValue={from} aria-label="From" className={input + " w-40"} /><span className="text-sm text-slate-500">to</span><input type="month" name="to" defaultValue={to} aria-label="To" className={input + " w-40"} /><button className={button("secondary")}>Show</button></form>;
}
