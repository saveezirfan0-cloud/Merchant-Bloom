/** Plain words about a split package. The split itself is made in the database (ds_split). */
export type Part = { position: number; waits_for: number[]; people: number[] };
export type Person = { position: number; name: string; role: string; routing: number };

/**
 * DocuSign keeps the order inside one envelope, and an envelope can wait for another. What is left, someone who can sign one envelope
 * while an earlier person still has to sign another, is said on the page before anything is approved or sent.
 */
export function orderNotes(parts: Part[], people: Person[]): string[] {
  const before = (p: Part, seen = new Set<number>()): Set<number> => { for (const n of p.waits_for) if (!seen.has(n)) { seen.add(n); const q = parts.find((x) => x.position === n); if (q) before(q, seen); } return seen; };
  return parts.flatMap((q) => { const done = before(q); return people.filter((y) => q.people.includes(y.position)).flatMap((y) => {
    const open = people.filter((x) => x.role !== "copy" && x.routing < y.routing && !q.people.includes(x.position) && parts.some((p) => p.people.includes(x.position) && !done.has(p.position)));
    return open.length ? [`${y.name} can open envelope ${q.position} before ${open.map((x) => x.name).join(" and ")} signed, because ${open.length > 1 ? "they are" : "that person is"} not part of it.`] : [];
  }); });
}
