import "server-only";
import { headers } from "next/headers";
/** Public address of this site. Set NEXT_PUBLIC_SITE_URL in production; the request's host is the fallback. */
export async function siteUrl() {
  if (process.env.NEXT_PUBLIC_SITE_URL) return process.env.NEXT_PUBLIC_SITE_URL.replace(/\/$/, "");
  const h = await headers();
  return `${h.get("x-forwarded-proto") ?? "http"}://${h.get("host")}`;
}
