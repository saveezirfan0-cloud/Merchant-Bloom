/** Turns a short spoken note into a proposed task. Plain rules, no service; the person confirms the result. */
export type ProposedTask = { title: string; due_on: string | null; recurrence: "none" | "daily" | "weekly" | "monthly"; details: string };
const DAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
const MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];
const iso = (d: Date) => d.toISOString().slice(0, 10);

export function proposeTask(text: string, today = new Date()): ProposedTask {
  const t = text.trim().replace(/\s+/g, " "), low = t.toLowerCase();
  const base = new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), today.getUTCDate()));
  const plus = (n: number) => iso(new Date(base.getTime() + n * 86_400_000));
  let due: string | null = null, m: RegExpExecArray | null;
  if ((m = /\b(\d{4}-\d{2}-\d{2})\b/.exec(low))) due = m[1];
  else if ((m = new RegExp(`\\b(${MONTHS.join("|")}) (\\d{1,2})(?:st|nd|rd|th)?\\b`).exec(low))) {
    let d = new Date(Date.UTC(base.getUTCFullYear(), MONTHS.indexOf(m[1]), Number(m[2])));
    if (d < base) d = new Date(Date.UTC(base.getUTCFullYear() + 1, MONTHS.indexOf(m[1]), Number(m[2])));
    due = iso(d);
  } else if (/\btomorrow\b/.test(low)) due = plus(1);
  else if (/\b(today|tonight|this afternoon)\b/.test(low)) due = plus(0);
  else if ((m = /\bin (\d{1,3}|one|two|three|four|five|six|seven|ten) (day|week)s?\b/.exec(low))) {
    const words: Record<string, number> = { one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, ten: 10 };
    due = plus((words[m[1]] ?? Number(m[1])) * (m[2] === "week" ? 7 : 1));
  } else if ((m = new RegExp(`\\b(next )?(${DAYS.join("|")})\\b`).exec(low))) due = plus(((DAYS.indexOf(m[2]) - base.getUTCDay() + 7) % 7 || 7));
  else if (/\bnext week\b/.test(low)) due = plus(7);
  const recurrence = /\bevery day\b|\bdaily\b/.test(low) ? "daily" : /\bevery week\b|\bweekly\b/.test(low) || new RegExp(`\\bevery (${DAYS.join("|")})\\b`).test(low) ? "weekly" : /\bevery month\b|\bmonthly\b/.test(low) ? "monthly" : "none";
  const first = t.split(/(?<=[.!?])\s/)[0].replace(/^(please |remind me to |i need to |we need to |note to self[,:]? |can you )+/i, "").replace(/[.!?]$/, "");
  return { title: (first[0]?.toUpperCase() ?? "") + first.slice(1, 160), due_on: due, recurrence, details: t };
}
