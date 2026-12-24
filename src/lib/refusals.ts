export type Refusal = { path: string; reason: string; call: string };

/** Whose call it was. Only read after the database itself accepted the token, so it is not checked again here. */
function caller(headers: Headers): string | null {
  try {
    const part = (headers.get("authorization") ?? "").split(".")[1];
    const sub = (JSON.parse(Buffer.from(part, "base64url").toString()) as { sub?: unknown }).sub;
    return typeof sub === "string" ? sub : null;
  } catch { return null; }
}

/**
 * Passes every call on. When the database refuses one for lack of permission, the attempt goes to the audit log:
 * the refused statement takes its own log entry back, so it has to be written from here. One place for all pages, actions and exports.
 */
export const watched = (route: string, record: (actor: string, refusal: Refusal) => Promise<unknown>, send: typeof fetch = fetch): typeof fetch => async (input, init) => {
  const res = await send(input, init), url = String(input instanceof Request ? input.url : input);
  if (res.status === 403 && url.includes("/rest/v1/")) {
    try {
      const body = (await res.clone().json()) as { code?: string; message?: string };
      const who = caller(new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined)));
      if (body.code === "42501" && who) await record(who, { path: route, reason: String(body.message ?? "refused").slice(0, 200), call: `${init?.method ?? "GET"} ${new URL(url).pathname.replace("/rest/v1/", "")}` });
    } catch { /* auditing must never break the call */ }
  }
  return res;
};
