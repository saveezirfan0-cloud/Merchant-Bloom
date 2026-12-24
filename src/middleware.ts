import { createServerClient } from "@supabase/ssr";
import { NextResponse, type NextRequest } from "next/server";

// /walkthrough is the public product video (synthetic demo data only).
// /sign/<token> is a signer's own link; /welcome/<token> is an invitation. /api/cron, /api/calendar and /api/docusign check their own secrets.
const PUBLIC_PATHS = ["/login", "/walkthrough", "/sign", "/welcome", "/api/cron", "/api/calendar", "/api/docusign"];

export async function middleware(request: NextRequest) {
  request.headers.set("x-path", request.nextUrl.pathname);
  let response = NextResponse.next({ request });
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
  if (!url || !key) return response;

  const supabase = createServerClient(url, key, {
    cookies: {
      getAll: () => request.cookies.getAll(),
      setAll: (toSet) => {
        toSet.forEach(({ name, value }) => request.cookies.set(name, value));
        response = NextResponse.next({ request });
        toSet.forEach(({ name, value, options }) => response.cookies.set(name, value, options));
      },
    },
  });

  // Refreshes the session cookie; must run before any redirect decision.
  const { data: { user } } = await supabase.auth.getUser();
  const path = request.nextUrl.pathname;
  const isPublic = PUBLIC_PATHS.some((p) => path === p || path.startsWith(`${p}/`));

  // A form sent after the session ended: the action checks the session itself and sends the person to sign in. A redirect here breaks the page instead.
  const isAction = request.method === "POST" && request.headers.has("next-action") && !path.startsWith("/api/");

  if (!user && !isPublic && !isAction) {
    const login = request.nextUrl.clone();
    login.pathname = "/login";
    login.search = path === "/" ? "" : `?next=${encodeURIComponent(path + request.nextUrl.search)}`;
    return NextResponse.redirect(login);
  }
  // Someone whose access was removed stays here and reads why; sending them on would loop.
  if (user && path === "/login" && request.nextUrl.searchParams.get("error") !== "no_access") {
    const home = request.nextUrl.clone();
    home.pathname = "/dashboard";
    home.search = "";
    return NextResponse.redirect(home);
  }
  return response;
}

export const config = {
  matcher: ["/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp|ico)$).*)"],
};
