/** Plain rules behind My day, the calendar feed, notices and the log of refused calls. No database, no network.  npm run test:scope */
import { proposeTask } from "../src/lib/voice";
import { buildIcs, meetingItem, taskItem } from "../src/lib/server/ics";
import { preview } from "../src/lib/alerts";
import { watched, type Refusal } from "../src/lib/refusals";

let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };

// ---- dictation [V31]. Monday 5 January 2032, 10:00 in New York.
const now = new Date("2032-01-05T15:00:00Z");
const team = [["u1", "Alex Stone"], ["u2", "Alex Rivera"], ["u3", "Sam Field"]] as const;
const accounts = [["m1", "Harbor Cafe East · 001"], ["m2", "Harbor Cafe West · 002"], ["m3", "Meadow Bakery · 003"]] as const;
const say = (t: string) => proposeTask(t, now, team, accounts);
let p = say("Ask Sam to call Meadow Bakery tomorrow at 3pm Pacific");
check(p.due_on === "2032-01-06" && p.due_time === "15:00" && p.tz === "America/Los_Angeles" && String(p.people) === "u3" && String(p.accounts) === "m3" && !p.unknown, "[V31] Person, day, hour, time zone and account come out of one sentence", p);
p = say("Ask Alex to visit Harbor Cafe on Friday");
check(String(p.people) === "u1,u2" && String(p.accounts) === "m1,m2" && p.due_on === "2032-01-09" && p.due_time === null, "[V31] An unclear person or account gives all that fit, to choose from", p);
p = say("Ask Alex Rivera to visit Harbor Cafe West");
check(String(p.people) === "u2" && String(p.accounts) === "m2", "[V31] A full name settles it", p);
p = say("Tell Jordan to send the form");
check(p.unknown === "Jordan" && p.people?.length === 0, "[V31] A name nobody has is asked about", p);
p = say("Ask Harbor Cafe for the statement");
check(!p.unknown && p.accounts?.length === 2, "[V31] An account after \"ask\" is not taken for a person", p);
p = say("Call the bank in two hours");
check(p.due_on === "2032-01-05" && p.due_time === "12:00", "[V31] A relative hour is worked out in Eastern time", p);
check(say("Call the bank at 9:30 am").due_on === "2032-01-06" && say("Call the bank at 11 am").due_on === "2032-01-05", "[V31] An hour without a day is the next one to come");
check(say("Order 12 terminals at 10 accounts").due_time === null, "[V31] A number of things is not an hour");
p = say("Look up Dark Harbor secrets");
check(p.accounts?.length === 0 && !JSON.stringify(p).includes("m1"), "[V32] A record the person cannot see is not hinted at", p);

// ---- calendar feed [V22]
const id = "11111111-1111-4111-8111-111111111111";
const ics = buildIcs([taskItem({ id, title: "Call Meadow Bakery", due_on: "2032-01-06", due_at: null }, true), taskItem({ id: id.replace("1", "2"), title: "Dark deal", due_on: "2032-01-06", due_at: "2032-01-06T20:00:00Z" }, false), meetingItem({ id, title: "Dark meeting", location: "Dark street", starts_at: "2032-01-06T15:00:00Z", ends_at: "2032-01-06T16:00:00Z" }, false)]);
check(ics.includes("SUMMARY:Task: Call Meadow Bakery") && ics.includes("DTSTART;VALUE=DATE:20320106") && ics.includes("DTSTART:20320106T193000Z") && ics.includes("DTEND:20320106T200000Z") && (ics.match(/BEGIN:VEVENT/g) ?? []).length === 3, "[V22] A follow-up is in the calendar once: whole day, or up to its exact deadline", ics);
check(!ics.includes("Dark"), "[V22] Private work shows only a time", ics);

// ---- notices [V33]
check(["task_assigned", "meeting_reminder", "anything_new"].map(preview).join("|") === "You have a new assignment|A meeting starts soon|You have a new alert", "[V33] A notice names the kind of thing, never the record");

// ---- refused calls [V23, V24, U60-20, U65-04]
let sent = 0, answer = new Response("{}"); const noted: { who: string; x: Refusal }[] = [];
const fake = (async () => { sent++; return answer; }) as typeof fetch, note = async (who: string, x: Refusal) => { noted.push({ who, x }); };
const db = watched("/tasks/1", note, fake), refusal = (code: string, status: number) => new Response(JSON.stringify({ code, message: "This was assigned by an administrator." }), { status });
const token = `Bearer h.${Buffer.from(JSON.stringify({ sub: "person-1" })).toString("base64url")}.s`, headers = { Authorization: token };
answer = refusal("42501", 403);
const back = await db("http://localhost/rest/v1/tasks?id=eq.1", { method: "PATCH", headers, body: "{}" });
check(noted.length === 1 && noted[0].x.path === "/tasks/1" && noted[0].x.call === "PATCH tasks" && /administrator/.test(noted[0].x.reason), "[V23, V24] A refused change is logged with page, call and reason", noted);
check(noted[0]?.who === "person-1" && sent === 1 && ((await back.json()) as { code: string }).code === "42501", "[V23] in the name of the person, and the answer still reaches the page");
noted.length = 0; answer = refusal("P0001", 400); await db("http://localhost/rest/v1/rpc/x", { headers }); answer = new Response("[]"); await db("http://localhost/rest/v1/tasks", { headers }); answer = refusal("42501", 403); await db("http://localhost/rest/v1/tasks", { headers: { Authorization: "Bearer public-key" } });
check(noted.length === 0, "Ordinary answers and visitors without a login are not logged", noted);
const broken = watched("/tasks/1", async () => { throw new Error("log is down"); }, fake); answer = refusal("42501", 403);
check((await broken("http://localhost/rest/v1/tasks", { headers })).status === 403, "A log that is down does not break the call");

console.log(failures ? `\n${failures} FAILED` : "\nSCOPE TESTS PASSED"); process.exit(failures ? 1 : 0);
