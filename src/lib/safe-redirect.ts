/**
 * Only same-site paths are allowed as post-login destinations.
 * Rejects "//evil.com", "/\evil.com", "https://…", control characters and anything
 * that resolves to another origin.
 */
export function safeNextPath(next: unknown, fallback = "/dashboard"): string {
  if (typeof next !== "string" || next.length === 0 || next.length > 512) return fallback;
  if (!next.startsWith("/") || next.startsWith("//") || next.includes("\\")) return fallback;
  if (/[\u0000-\u001f\u007f]/.test(next)) return fallback;
  try {
    const base = "https://app.invalid";
    const url = new URL(next, base);
    if (url.origin !== base) return fallback;
    if (url.pathname === "/login") return fallback;
    // "/.//evil.com" only turns into "//evil.com" once the dots are resolved, so the result is checked too.
    return url.pathname.startsWith("//") ? fallback : url.pathname + url.search + url.hash;
  } catch {
    return fallback;
  }
}
