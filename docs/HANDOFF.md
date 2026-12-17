# Session handoff: Merchant Bloom CRM

_Last updated 2026-12-17_

## Where things stand

**Repo:** https://github.com/saveezirfan0-cloud/Merchant-Bloom (branch `main`)
**Client:** Vladimir Kaminsky, Merchant Bloom (Upwork). He wants a live demo with synthetic data, in Eastern time.

### Built and tested (all in the repo)
- Next.js 15 + Supabase app. Roles: **owner**, **staff editor**, **ISO partner (read-only)**.
- **ISO isolation in the database (RLS).** A direct link or a raw API call to another partner's record returns nothing.
- **CSV residual import** with flexible headers. Duplicate prevention works at 2 levels: the SHA-256 of the file, and a unique key on (merchant, processor, month).
- **Corrections preserve the original.** `original_amount` is immutable (enforced by trigger), and corrections are append-only with a required reason, author and time.
- **Splits.** Each partner has a default %, and a merchant can override it. The split is snapshotted per line at import.
- **CSV exports** (respect RLS), an **audit log**, and **backup / restore / restore-drill scripts**.
- Dockerfile and docker-compose for self-hosting, plus GitHub Actions for CI (lint/typecheck/build/DB tests) and a nightly backup.
- Synthetic seed: 3 ISO partners, 34 merchants, 6 months of residuals, and sample CSVs in `samples/` for the live demo.
- Docs: `README.md`, `docs/DEPLOYMENT.md`, `docs/SELF_HOSTING.md`, `docs/DEMO_SCRIPT.md`, `docs/CLIENT_ANSWERS.md`, and 15 screenshots in `docs/screenshots/`.

### Verification results (local Supabase stack)
- DB acceptance tests: 60+ checks pass (`npm run test:db`)
- API isolation as each ISO: 10/10 (`npm run verify:isolation`)
- Browser E2E of the client's scenarios: 18/18 (`npm run test:e2e`)
- Backup → restore into empty PG17: data fingerprint matches exactly, and RLS plus immutability still work on the restored copy
- Lint, typecheck and build are clean
- **Not verified:** `docker build`. The sandbox blocked npm inside Docker. The standalone server it runs was verified directly.

### Live Supabase project (2026-12-17)
- **Project:** `merchant-bloom-demo`, ref `mmwwvxpwqoyhuzyqbxnd`, org **The Hospitality Company**, us-east-1
- **URL:** https://mmwwvxpwqoyhuzyqbxnd.supabase.co
- Both migrations applied (`core_schema`, `harden_functions`). Seed loaded: 3 partners, 36 merchants, 12 imports, 212 lines ($136,302.72), 2 corrections. Matches `supabase/seed.sql` exactly.
- Security advisor: only the 5 intended "signed-in users can execute" warnings remain (RLS helpers and `import_residuals`, which checks staff role itself).
- Performance advisor, left for hardening: index `profiles.iso_partner_id`, `residual_corrections.created_by` and `residual_imports.imported_by`; wrap `auth.uid()` in `(select auth.uid())` in `profiles_select`; split `iso_partners_owner_write` into insert/update/delete.
- **Live app:** https://merchant-bloom.vercel.app (Vercel team Skofi, project `merchant-bloom`). Env vars set: Supabase URL, anon key, demo mode.
- Demo logins created (password `BloomDemo!2026`). Against the live site, `verify:isolation` passed 10/10 and the browser walkthrough passed 18/18; the demo data was then reset to the seed.
- **Still to do:** add `SUPABASE_SERVICE_ROLE_KEY` (Sensitive) in Vercel and redeploy (only the owner's "Add user" form needs it); in Supabase Auth, turn off public sign-ups and set the Site URL to https://merchant-bloom.vercel.app.

### Not done yet
1. **Supabase project.** Decision: create `merchant-bloom-demo` in the hospitality company (THC) org via the dashboard; the Skofi org is at its free limit. Previously: The Skofi org was at its free-plan limit, so **"The Edit" was paused** to free a slot (restore it from the dashboard when needed). Pausing may not have been enough: the retry still reported the limit while the pause was in progress.
2. **Vercel project.** Creating a project in the Skofi team (`skofi1`) was refused with a 403 for the connector. Import the repo manually: Vercel → Skofi → Add New → Project.
3. **Client reply.** Before replying, fix the cost quote (Supabase Pro ≈ $25/mo; Vercel Hobby is non-commercial, so Pro ≈ $20 → ≈ $45/mo). Also decide whether $350 really covers this scope.

### Do NOT
- Apply this migration to **skofi-portal**. It's the live business DB, and the migration conflicts with its `audit_log` and `touch_updated_at()` and would change grants on every table.
- Use the "Al Das" Supabase/Vercel org. It belongs to another client.

---

## Prompts for Claude Code

Run these in a Claude Code session with this repo, the Supabase connector (Skofi org) and the Vercel connector (Skofi team).

### 1. Finish deployment (hospitality company org)
```
Read docs/HANDOFF.md and README.md in this repo first. Goal: get the Merchant Bloom demo live.

Context: the Supabase project "merchant-bloom-demo" lives in the hospitality company (THC) org, not Skofi.
I created it in the dashboard (us-east-1) and connected a Supabase connector for it. Vercel project
"merchant-bloom" is imported manually in the Skofi team from saveezirfan0-cloud/Merchant-Bloom.

Rules: only touch the merchant-bloom-demo project. Never touch skofi-portal, any other THC project
(THC Portal, Property Tracker, Staffing Demo) or the "Al Das" org. Never commit .env.local or print
the service_role key.

1. Confirm the connector points at merchant-bloom-demo (check project name + empty public schema) and
   that status is ACTIVE_HEALTHY. If it shows any other project, stop and tell me.
2. Apply supabase/migrations/20261217000001_core_schema.sql as a migration, then run supabase/seed.sql.
   Check counts: 3 iso_partners, 36 merchants, 12 residual_imports, 2 residual_corrections.
3. Run security + performance advisors; fix anything in our schema, report the rest.
4. Tell me to: disable "Allow new users to sign up" in Auth, set Site URL to the Vercel URL, and copy
   the project URL, anon key and service_role key into .env.local (I paste them, not you in chat).
5. Then run: npm run demo:users && npm run verify:isolation — both must pass against the live project.
6. Give me the exact Vercel env vars to add (Production + Preview): NEXT_PUBLIC_SUPABASE_URL,
   NEXT_PUBLIC_SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (sensitive), NEXT_PUBLIC_DEMO_MODE=true.
   After I redeploy, check the deployment build + runtime logs via the Vercel connector.
7. Smoke-test the live URL: add playwright as a devDependency, run BASE_URL=<url> npm run test:e2e,
   report each check. Then reset demo data (scripts/reset-demo.sql + supabase/seed.sql) and re-run
   npm run demo:users so the demo starts clean.
8. Update docs/HANDOFF.md "Where things stand" with the live URL and project ref; commit and push.
```

### 2. Draft the client reply
```
Using docs/CLIENT_ANSWERS.md and the live demo URL, draft my Upwork reply to Vladimir: confirm what the pilot
includes (two read-only ISO accounts with database-level isolation, staff editor, owner, CSV residual import and
splits, duplicate prevention, original-preserving corrections, export, tested independent backup restore),
an itemised monthly cost table using CURRENT Supabase and Vercel pricing (look it up), a clear yes on running app +
database on their own server, source code + usage rights, and two demo slots between 3:30–5:00 PM Eastern on
the next two weekdays. Price and timeline: leave placeholders [PRICE] [TIMELINE] for me. Keep it under 250 words.
```

### 3. Phase 2 features (after the client signs)
```
Read docs/HANDOFF.md. Plan, then implement, keeping the existing patterns: all access rules in Postgres RLS,
append-only history, server actions using the user's session client, tests added to tests/db and tests/e2e.
Features, in order — confirm the plan with me before step 3:
1. Password reset + email invite flow for new users (Supabase Auth), and optional TOTP MFA for owner/staff.
2. Per-ISO monthly statement: printable page + PDF download, showing original vs corrected amounts with reasons.
3. Period close: owner can lock a month; after lock, imports/corrections for that month are refused by the DB
   (corrections then go to the current open month as an adjustment line referencing the original).
4. Saved processor import profiles (column mapping per processor) with a preview step before committing an import.
5. Multi-level splits: agents/sub-ISOs under an ISO, with split chains snapshotted at import.
6. Merchant bulk import/update from CSV, with the same duplicate protections.
Run npm run lint, typecheck, build, test:db after each feature; update README and docs.
```

### 4. Production hardening (before real data)
```
Read docs/HANDOFF.md. Prepare Merchant Bloom for production data:
- Run Supabase security + performance advisors and fix findings (add missing indexes on FKs used by RLS).
- Rate-limit login and import endpoints; add Content-Security-Policy headers.
- Turn NEXT_PUBLIC_DEMO_MODE off, remove demo users, document owner bootstrap.
- Enable the nightly backup workflow (BACKUP_DATABASE_URL secret) and run backup:test-restore against it; document
  restore time.
- Verify `docker build` + docker-compose on a clean machine and update docs/SELF_HOSTING.md with exact steps.
```

### 5. Security and access tightening, plus improvements
```
You are improving Merchant Bloom CRM (Next.js 15 + Supabase). Read README.md, docs/HANDOFF.md,
docs/CLIENT_ANSWERS.md, supabase/migrations/*, tests/db/*, tests/e2e/walkthrough.mjs and
scripts/verify-isolation.ts before changing anything.

CLIENT REQUIREMENTS (non-negotiable — every change must keep these true and tested):
1. Two+ read-only ISO partners; each sees ONLY its own merchants and residuals — including via a
   direct link, the REST API (/rest/v1), RPC, CSV export, or any query string trick.
2. Roles: owner (everything), staff editor (merchants, imports, corrections, exports), ISO (read-only).
3. CSV residual import with ISO splits; importing the same file twice, or a re-exported copy, must
   not duplicate anything.
4. Corrections never overwrite the original amount; full history (who/when/why) is kept.
5. Export; a tested, independent backup + restore; self-hostable on the client's own server with
   no dependency on our accounts.

ENVIRONMENT RULES
- Live demo: Supabase project ref mmwwvxpwqoyhuzyqbxnd (org "The Hospitality Company"),
  Vercel project merchant-bloom (team Skofi, https://merchant-bloom.vercel.app).
- Never touch any other Supabase project (skofi-portal, THC Portal, etc.) or the "Al Das" org.
- Every DB change is a NEW numbered migration in supabase/migrations. Never edit applied ones.
- Workflow per change: write migration → add tests in tests/db (and tests/e2e if UI) → run
  `npm run lint && npm run typecheck && npm run build && npm run test:db` locally → only then
  apply to the live project via the Supabase connector → run get_advisors (security + performance)
  → `npm run verify:isolation` and `BASE_URL=https://merchant-bloom.vercel.app npm run test:e2e`
  → reset demo data to the seed afterwards (scripts/reset-demo.sql + supabase/seed.sql, or delete
  only rows created after a recorded timestamp).
- Never print, commit or ask me to paste secrets. Demo data stays synthetic.

PHASE 1 — AUDIT FIRST (report to me before fixing; rank by severity)
Review RLS, grants, SECURITY DEFINER functions, views, server actions, API routes, middleware
and exports, and attack each client requirement as a signed-in ISO user with only the anon key
and its own JWT. Specifically check and report:
- Column-level leaks to ISO users through /rest/v1: merchants.notes / split_pct_override /
  contact fields, residuals_view.house_net, iso_partners fields, residual_imports, audit_log.
  The UI hides some of these but the API may not. Decide what an ISO should see and enforce it
  in the database (separate ISO-safe views with security_invoker, or column grants), not the UI.
- Whether the merchant detail page shows internal notes to ISO users.
- Every table/view/function reachable by `authenticated` and `anon` via PostgREST; whether
  ISO users need direct table SELECT at all, or only narrow views.
- Server actions and /api/export/*: every one must re-check role server-side, validate input
  with zod, and never trust hidden form fields or query params for scope.
- Uses of the service-role (admin) client: must be limited to owner-only user management,
  with the caller's role checked first.
- Open redirects via /login?next=, CSRF on server actions, CSV/formula injection in exports,
  file upload size/type limits on imports, error messages leaking internals.
- Auth settings: public sign-ups, password strength, leaked-password protection, email
  confirmation, session lifetime, rate limits.

PHASE 2 — TIGHTEN (after I approve the Phase 1 list)
- ISO-safe access layer: ISO users read only through restricted views/columns; revoke direct
  table access where not needed. Add DB tests proving each blocked column/table returns
  nothing or a permission error for ISO, and still works for staff/owner.
- Least privilege for staff: staff cannot change roles, partners, splits on partners, or delete
  anything; only owner can change a merchant's ISO assignment or split override (log it).
- Owner/staff MFA (Supabase TOTP) required to reach the app (check AAL in middleware); ISO
  optional. Replace "temporary password" user creation with email invite + forced password set.
- Deactivating a user takes effect immediately (RLS already checks profiles.active — add a test
  that an active session loses access the moment it is deactivated; sign out other sessions).
- Audit: log sign-ins, failed sign-ins, exports (who, what filter, row count), and user/role
  changes, in the append-only audit_log. ISO users never see audit data. Owner-only audit
  export.
- Rate-limit login, import and export (per user + per IP); cap import rows and file size.
- Security headers: strict Content-Security-Policy (nonce-based), HSTS, frame-ancestors none,
  Referrer-Policy, Permissions-Policy. Verify no inline-script breakage.
- Period close/lock: owner locks a month; DB refuses imports/corrections into locked periods;
  later fixes become adjustment lines referencing the original (keeps requirement 4).
- Fix the performance advisor items: indexes on profiles.iso_partner_id,
  residual_corrections.created_by, residual_imports.imported_by; use (select auth.uid()) in
  policies; split iso_partners_owner_write into separate insert/update/delete policies.
- Backups: nightly backup workflow enabled with BACKUP_DATABASE_URL secret, backup files
  encrypted (age/gpg) at rest, retention policy, and a monthly scheduled restore drill
  (scripts/backup/test-restore.sh) that fails loudly. Document restore time.

PHASE 3 — PRODUCT IMPROVEMENTS (after Phase 2 is green)
- Per-ISO monthly statement page + PDF showing original vs corrected amounts with reasons.
- Saved per-processor column mappings with a preview/confirm step before import commits.
- Import rollback: owner can void a whole import (lines hidden, never deleted; audited).
- Dashboard: month-over-month trend per ISO, top merchants, unassigned MIDs needing action.
- Search/filter/pagination on merchants and residuals; CSV export respects the filters.
- Multi-level splits (agents/sub-ISOs) snapshotted at import.
- Accessibility pass (keyboard, labels, contrast) and mobile layout check.

DELIVERABLES
- Small, reviewable commits per item; update README, docs/SELF_HOSTING.md, docs/DEMO_SCRIPT.md
  and docs/HANDOFF.md (status + test results).
- Final report: what changed, the threat each change closes, test evidence (DB tests,
  verify:isolation, E2E on the live URL), advisor results, and anything left open.
- Confirm docker build + docker-compose still work for self-hosting.
```
