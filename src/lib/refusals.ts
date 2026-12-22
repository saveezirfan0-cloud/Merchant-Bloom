/**
 * Passes every call on. When the database refuses one for lack of permission, the attempt goes to the audit log:
 * the refused statement takes its own log entry back, so it has to be written from here. One place for all pages, actions and exports.
 */
export const watched = (route: string, send: typeof fetch = fetch): typeof fetch => async (input, init) => {
  const res = await send(input, init), url = String(input instanceof Request ? input.url : input);
  if (res.status === 403 && url.includes("/rest/v1/") && !url.endsWith("/rpc/log_event")) {
    try {
      const body = (await res.clone().json()) as { code?: string; message?: string };
      const h = new Headers(init?.headers); h.set("content-type", "application/json"); h.delete("prefer");
      if (body.code === "42501") await send(`${new URL(url).origin}/rest/v1/rpc/log_event`, { method: "POST", headers: h, body: JSON.stringify({
        p_action: "access_denied", p_details: { path: route, reason: String(body.message ?? "refused").slice(0, 200), call: `${init?.method ?? "GET"} ${new URL(url).pathname.replace("/rest/v1/", "")}` } }) });
    } catch { /* auditing must never break the call */ }
  }
  return res;
};
