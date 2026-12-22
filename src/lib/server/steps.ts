import "server-only";

/**
 * Runs each step on its own: one that fails or takes too long is noted, and the others still run.
 * The last step gets all the time that is left, so the whole job ends before the server cuts it off at 60 seconds.
 */
export async function runSteps(steps: [string, () => Promise<unknown>][], each = 15_000, total = 52_000) {
  const end = Date.now() + total;
  const out: Record<string, unknown> = {}, failed: string[] = [];
  for (const [i, [name, run]] of steps.entries()) {
    const left = Math.max(0, end - Date.now()), ms = i === steps.length - 1 ? left : Math.min(each, left);
    if (!left) { failed.push(name); out[name] = { error: "No time left" }; continue; }
    let timer: NodeJS.Timeout | undefined;
    const late = new Promise((_, no) => { timer = setTimeout(() => no(new Error("Took too long")), ms); });
    try { out[name] = await Promise.race([run(), late]); } catch (e) { failed.push(name); out[name] = { error: e instanceof Error ? e.message.slice(0, 300) : "failed" }; }
    clearTimeout(timer);
  }
  return { out, failed };
}
