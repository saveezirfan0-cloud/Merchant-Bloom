import "server-only";
import { headers } from "next/headers";
/** Public address of this site. Set NEXT_PUBLIC_SITE_URL in production; the request's host is the fallback. */
export async function siteUrl() {
  if (process.env.NEXT_PUBLIC_SITE_URL) return process.env.NEXT_PUBLIC_SITE_URL.replace(/\/$/, "");
  const h = await headers();
  return `${h.get("x-forwarded-proto") ?? "http"}://${h.get("host")}`;
}
/**
 * The visitor's address. A visitor can send this header too, so only the last entry counts: it was added by the proxy in front
 * of the app (Vercel, or your own Caddy or nginx).
 */
export const clientIp = (h: { get(name: string): string | null }) => (h.get("x-forwarded-for") ?? "").split(",").at(-1)!.trim().slice(0, 60) || "unknown";
