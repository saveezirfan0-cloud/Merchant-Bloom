import { ACTIONS, MODULES } from "@/lib/lists";
import { words } from "@/lib/format";

/** One tick per module and action. There is no "select all" on purpose. */
export function GrantGrid({ held }: { held: readonly string[] }) {
  return (
    <table className="mt-2 w-full text-xs"><thead><tr><th className="py-1 text-left font-medium text-slate-500">Module</th>{ACTIONS.map((a) => <th key={a} className="py-1 font-medium text-slate-500">{words(a)}</th>)}</tr></thead>
      <tbody>{MODULES.map((m) => <tr key={m} className="border-t border-slate-100"><td className="py-1.5">{words(m)}</td>{ACTIONS.map((a) => <td key={a} className="text-center"><input type="checkbox" name="grant" value={`${m}:${a}`} defaultChecked={held.includes(`${m}:${a}`)} aria-label={`${words(m)}: ${a}`} className="rounded border-slate-300" /></td>)}</tr>)}</tbody></table>
  );
}
