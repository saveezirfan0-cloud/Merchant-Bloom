/**
 * Runs before React starts. The page's data arrives in small scripts after its HTML. When React starts between two of
 * them it can count a list as too short (error 418) and redraw the page, which drops what somebody already typed.
 * So the data is held until the page has fully arrived, normally a few milliseconds.
 * Checked with Next 15.5. If Next stops using this queue, this file does nothing.
 */
type Take = (item: unknown) => void;
const w = self as unknown as { __next_f?: unknown[] };

if (document.readyState === "loading") {
  const held: unknown[] = [...(w.__next_f ?? [])], queue: unknown[] = [];
  let take: Take | null = null, arrived = false;
  const release = () => { if (take && arrived) for (const item of held.splice(0)) take(item); };
  Object.defineProperty(queue, "push", {
    get: () => (item: unknown) => { held.push(item); release(); },
    set: (next: Take) => { take = next; release(); },
  });
  w.__next_f = queue;
  // Registered before Next's own listener, which closes the stream on the same event.
  document.addEventListener("DOMContentLoaded", () => { arrived = true; release(); });
}
export {};
