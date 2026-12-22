/** Statements by processor API against a pretend processor. No database, no network.  npm run test:feeds */
import type { SupabaseClient } from "@supabase/supabase-js";
import { checkAddress, FeedError, feedKeyName, feedMissing, isInternal, LIMITS, pull, runFeed, syncFeeds, testFeed, toStatement, type Feed } from "../src/lib/server/feeds";
import { parseResidualCsv } from "../src/lib/csv";

let failures = 0;
const check = (ok: boolean, msg: string, seen?: unknown) => { console.log(`${ok ? "PASS" : "FAIL"}  ${msg}${ok ? "" : ` (${JSON.stringify(seen)})`}`); if (!ok) failures++; };
const why = async (p: () => Promise<unknown>) => { try { await p(); return null; } catch (x) { return x instanceof FeedError ? x : new FeedError("failed", `other: ${x}`); } };

const ID = "11111111-1111-4111-8111-111111111111", SECRET = "very-secret-value";
process.env.PROCESSOR_FEED_HOSTS = "api.pretend.example, inside.pretend.example"; process.env[feedKeyName(ID)] = SECRET;
const feed: Feed & { run: string } = { run: "run-1", program_id: ID, period: "2031-05-01", url: "https://api.pretend.example/v1/residuals?limit=2", auth: "bearer", auth_header: null, body: "json", rows_path: "data.items", paging: "cursor", page_param: "after", cursor_path: "data.next",
  period_param: "month", period_format: "YYYY-MM", fields: { mid: "merchant.id", amount: "net", source_line_id: "id", dba_name: "merchant.name" }, amount_unit: "dollars" };
const item = (id: string, mid: unknown, net: unknown) => ({ id, merchant: { id: mid, name: `Shop ${mid}` }, net });
const json = (v: unknown, status = 200, headers: Record<string, string> = {}) => new Response(JSON.stringify(v), { status, headers });
let calls: { url: URL; init: RequestInit }[] = [];
/** The pretend processor: answers in order, and remembers what it was asked. */
const server = (...answers: (() => Response)[]) => { calls = []; return (async (u: string, init: RequestInit) => { calls.push({ url: new URL(u), init }); return (answers[calls.length - 1] ?? (() => new Response("", { status: 500 })))(); }) as unknown as typeof fetch; };
const lookup = async (h: string) => [{ address: h.startsWith("inside") ? "10.0.0.5" : "93.184.216.34" }];
/** The pretend database keeps what the run hands over. */
const db = (...claims: unknown[]) => { const got: { name: string; p: Record<string, unknown> }[] = []; let n = 0; return { got, admin: { rpc: async (name: string, a?: { p: Record<string, unknown> }) => { if (name === "feed_claim") return { data: claims[n++] ?? null, error: null }; got.push({ name, p: a!.p }); return { data: { outcome: a!.p.outcome, message: "" }, error: null }; } } as unknown as SupabaseClient }; };
const run = async (f: typeof fetch, over: Partial<Feed> = {}) => { const d = db(); await runFeed(d.admin, { ...feed, ...over }, { f, lookup }); return d.got[0].p as { outcome: string; message: string; retry_after: number | null; rows: { mid: string; amount: number; source_line_id?: string }[]; headers: string[]; sha256: string; original: string }; };

// ---- a whole pull
const two = [() => json({ data: { items: [item("a", "001", 100.5), item("b", "002", "(12.30)")], next: "p2" } }), () => json({ data: { items: [item("c", "003", 7)], next: null } })];
let r = await run(server(...two));
check(r.outcome === "rows" && r.rows.map((x) => `${x.mid}:${x.amount}:${x.source_line_id}`).join() === "001:100.5:a,002:-12.3:b,003:7:c", "All pages come in as the same rows a file gives", r.rows);
check(calls[0].url.search === "?limit=2&month=2031-05" && calls[1].url.searchParams.get("after") === "p2", "The month and the next page are asked for as set", calls.map((c) => c.url.search));
check(calls.every((c) => c.init.redirect === "error" && c.init.method === "GET" && (c.init.headers as Record<string, string>).Authorization === `Bearer ${SECRET}`), "Read only, no following to another address, key in the header");
check(r.headers.join() === "id,merchant.id,merchant.name,net" && !JSON.stringify(r).includes(SECRET), "The layout is every field name; the key is nowhere in the result", r.headers);
check(parseResidualCsv(r.original).rows.length === 3, "The kept original is a readable file");
const first = r.sha256;
r = await run(server(() => json({ data: { items: [item("c", "003", 7), item("b", "002", "(12.30)"), item("a", "001", 100.5)], next: null } })));
check(r.sha256 === first, "[X13] The same rows in another order are the same pull");
check((await run(server(...two), { period: "2031-06-01" })).sha256 !== first, "The same rows for another month are another pull");

// ---- other shapes
r = await run(server(() => json([{ m: 1, c: 1250 }]), () => json([{ m: 2, c: 5 }]), () => json([])), { rows_path: null, paging: "page", page_param: "page", cursor_path: null, fields: { mid: "m", amount: "c" }, amount_unit: "cents", auth: "header", auth_header: "X-Api-Key", period_format: "MM/YYYY" });
check(r.rows?.map((x) => x.amount).join() === "12.5,0.05" && calls.map((c) => c.url.searchParams.get("page")).join() === "1,2,3" && calls[0].url.searchParams.get("month") === "05/2031" && (calls[0].init.headers as Record<string, string>)["X-Api-Key"] === SECRET, "Page numbers, amounts in cents and a key in its own header", r);
r = await run(server(() => new Response('Merchant.No,Net Pay\n001,"1,200.00"\n002,3\n')), { body: "csv", rows_path: null, paging: "none", page_param: null, cursor_path: null, fields: { mid: "Merchant.No", amount: "Net Pay" }, auth: "basic" });
check(r.rows?.[0].mid === "001" && r.rows[0].amount === 1200 && (calls[0].init.headers as Record<string, string>).Authorization === `Basic ${Buffer.from(SECRET).toString("base64")}`, "A CSV answer, with user name and password", r);
r = await run(server(() => json({ data: { items: [], next: null } })));
check(r.outcome === "rows" && r.rows.length === 0, "A month without rows yet is not an error", r);

// ---- access and limits [V10]
for (const s of [401, 403]) check((await run(server(() => json({ error: SECRET }, s)))).outcome === "expired", `[V10] ${s} is refused access`);
r = await run(server(() => json({}, 429, { "retry-after": "120" })));
check(r.outcome === "limited" && r.retry_after === 120 && calls.length === 1, "[V10] Too many calls: the wait is passed on and nothing is asked again", r);
r = await run(server(() => json({}, 429, { "retry-after": new Date(Date.now() + 600_000).toUTCString() })));
check(r.retry_after !== null && r.retry_after > 590 && r.retry_after <= 600, "A wait given as a time works too", r.retry_after);
check((await run(server(() => json({}, 429, { "retry-after": "soon" })))).retry_after === null, "A wait that cannot be read is left to our own");
check((await run(server(() => json({}, 503)))).outcome === "failed" && (await run(server(() => json({}, 404)))).outcome === "held", "An outage is tried again; a wrong address waits for a person");

// ---- half a pull
r = await run(server(two[0], () => json({}, 500)));
check(r.outcome === "failed" && !r.rows, "A page that fails in the middle hands over nothing", r);
r = await run(server(two[0], () => json({}, 401)));
check(r.outcome === "expired" && !r.rows, "Nor does access that ends in the middle", r);
r = await run(server(two[0], two[0]));
check(r.outcome === "held" && /same page twice/.test(r.message) && !r.rows, "The same page twice is not counted double", r);
const page = () => json([{ m: "1", c: 1 }]);
r = await run(server(page, page), { rows_path: null, paging: "page", page_param: "page", cursor_path: null, fields: { mid: "m", amount: "c" } });
check(r.outcome === "held" && !r.rows, "Nor when the processor ignores the page number", r);
let turn = 0; const endless = (async () => json({ data: { items: [], next: `p${++turn}` } })) as unknown as typeof fetch;
check((await run(endless)).outcome === "held" && turn === LIMITS.pages, "Endless pages stop at the limit", turn);
r = await run((async () => { let n = 0; return new Response(new ReadableStream({ pull(c) { if (n++ > 100) c.close(); else c.enqueue(new Uint8Array(1024 * 1024)); } })); }) as unknown as typeof fetch);
check(r.outcome === "held" && /larger than allowed/.test(r.message), "An answer that is too large is cut off", r.message);
r = await run((async () => { throw new TypeError(`redirect to http://169.254.169.254 with ${SECRET}`); }) as unknown as typeof fetch);
check(r.outcome === "failed" && !r.message.includes(SECRET) && !r.message.includes("169.254"), "A redirect or broken line fails without repeating the request", r.message);
check((await why(() => pull(feed, { f: server(...two), lookup, ms: 0 })))?.kind === "failed", "A pull that runs out of time fails as a whole");

// ---- changed layout and unreadable rows [V10]
r = await run(server(() => json({ data: { items: [{ id: "a", merchant: { id: "001", name: "S" }, net_amount: 5 }], next: null } })));
check(r.outcome === "held" && /net \(Amount\)/.test(r.message), "[V10] A renamed field is named in the reason", r.message);
r = await run(server(() => json({ rows: [] })));
check(r.outcome === "held" && /list of rows/.test(r.message), "[V10] A list in another place holds the pull", r.message);
check((await run(server(() => new Response("<html>Sign in</html>")))).outcome === "held", "A web page instead of data holds the pull");
const bad = async (...items: unknown[]) => run(server(() => json({ data: { items: [item("ok", "001", 1), ...items], next: null } })));
for (const [name, x, say] of [["no MID", item("x", " ", 1), /row 2: no MID/], ["an amount in words", item("x", "002", "n/a"), /row 2: the amount/], ["no amount", item("x", "002", null), /row 2: the amount/], ["a decimal comma", item("x", "002", "12,5"), /row 2: the amount/], ["an account number that lost digits", item("x", 12345678901234567890, 1), /too long/], ["a line ID used twice", item("ok", "002", 1), /already used/], ["a list as MID", item("x", ["1"], 1), /single value/]] as const) {
  const b = await bad(x); check(b.outcome === "held" && !b.rows && say.test(b.message), `[V10] One row with ${name} holds the pull`, b);
}
check(toStatement({ ...feed, fields: { mid: "m", amount: "a", period: "p" } }, [{ m: "1", a: 1, p: "2031-05" }]).rows.length === 1 && (await why(async () => toStatement({ ...feed, fields: { mid: "m", amount: "a", period: "p" } }, [{ m: "1", a: 1, p: "2031-04" }])))?.kind === "held", "Rows of another month hold the pull");

// ---- addresses inside the network
const no = async (u: string) => (await why(() => checkAddress(u, lookup)))?.kind === "held";
check((await Promise.all(["http://api.pretend.example/", "https://other.example/", "https://api.pretend.example.evil.example/", "https://api.pretend.example:444/", "https://u:p@api.pretend.example/", "https://127.0.0.1/", "https://[::1]/", "https://2130706433/", "file:///etc/passwd", "nonsense"].map(no))).every(Boolean), "Only https to a listed name is called");
r = await run(server(...two), { url: "https://inside.pretend.example/" });
check(r.outcome === "held" && calls.length === 0 && /inside our own network/.test(r.message), "A listed name that leads inside is not called", r);
check(["10.1.2.3", "127.0.0.1", "169.254.169.254", "172.31.0.1", "192.168.1.1", "100.64.0.1", "0.0.0.0", "::1", "::ffff:10.0.0.1", "fd00::1", "fe80::1", "64:ff9b::a00:1", "2002:a00:1::", "2001::1"].every(isInternal) && !["93.184.216.34", "172.32.0.1", "2606:2800:220:1::1"].some(isInternal), "Internal addresses are recognised");

// ---- what is missing, the test and the schedule
delete process.env[feedKeyName(ID)];
r = await run(server(...two));
check(r.outcome === "held" && calls.length === 0 && feedMissing(ID, "https://x.example/").join() === `x.example in PROCESSOR_FEED_HOSTS,${feedKeyName(ID)}`, "Without the key nothing is sent, and the screen names what is missing", feedMissing(ID, "https://x.example/"));
process.env[feedKeyName(ID)] = SECRET;
const said = await testFeed(feed, { f: server(...two), lookup });
check(calls.length === 1 && /2 readable row/.test(said) && !/001|100\.5|Shop/.test(said), "The connection test reads one page and shows names, not values", said);
let d = db({ ...feed }, { ...feed, run: "run-2" });
const did = await syncFeeds(d.admin, { f: server(() => json({}, 401), () => json({ data: { items: [item("a", "001", 1)], next: null } })), lookup });
check(d.got.length === 2 && did.expired === 1 && did.rows === 1, "One processor that refuses does not stop the next", did);
process.env.PROCESSOR_FEED_HOSTS = ""; d = db({ ...feed });
check("skipped" in (await syncFeeds(d.admin, { f: server(), lookup })) && !d.got.length && !calls.length, "Without a list of processors the job does nothing");

console.log(failures ? `\n${failures} FAILED` : "\nFEED TESTS PASSED"); process.exit(failures ? 1 : 0);
