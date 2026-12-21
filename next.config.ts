import type { NextConfig } from "next";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
const supabaseOrigin = (() => { try { return new URL(supabaseUrl).origin; } catch { return ""; } })();
const isDev = process.env.NODE_ENV !== "production";

// Content Security Policy. Scripts may only come from this site (Next.js needs
// inline bootstrap scripts, hence 'unsafe-inline'); the browser may only talk
// to this site and the Supabase project; nothing may frame the app.
const csp = [
  "default-src 'self'",
  `script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'${isDev ? " 'unsafe-eval'" : ""}`,
  "worker-src 'self' blob:",   // PDF reading and OCR run in the browser, from this site's own files
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:",
  "font-src 'self' data:",
  `connect-src 'self'${supabaseOrigin ? ` ${supabaseOrigin} ${supabaseOrigin.replace("https://", "wss://")}` : ""}`,
  "frame-ancestors 'none'",
  "form-action 'self'",
  "base-uri 'self'",
  "object-src 'none'",
  ...(isDev ? [] : ["upgrade-insecure-requests"]),
].join("; ");

const nextConfig: NextConfig = {
  // Produces a self-contained server for Docker / self-hosting (ignored by Vercel).
  output: "standalone",
  serverExternalPackages: ["@anthropic-ai/sdk"],
  poweredByHeader: false,
  experimental: {
    serverActions: { bodySizeLimit: "10mb" }, // residual CSV uploads
  },
  async headers() {
    return [{
      source: "/:path*",
      headers: [
        { key: "Content-Security-Policy", value: csp },
        { key: "Strict-Transport-Security", value: "max-age=63072000; includeSubDomains" },
        { key: "Cross-Origin-Opener-Policy", value: "same-origin" },
        { key: "X-Frame-Options", value: "DENY" },
        { key: "X-Content-Type-Options", value: "nosniff" },
        { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
        { key: "Permissions-Policy", value: "camera=(), microphone=(self), geolocation=(), payment=(), usb=()" },
      ],
    }];
  },
};

export default nextConfig;
