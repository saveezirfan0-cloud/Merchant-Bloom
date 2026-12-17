# Deploying to Supabase Cloud + Vercel

About 15 minutes.

## 1. Supabase project

1. Create a project at supabase.com (choose a US East region for Eastern-time users).
2. **SQL Editor → New query** → paste and run each file in `supabase/migrations/` in name order (`…0001_core_schema`, `…0002_harden_functions`, `…0003_access_tightening`).
   (Or with the CLI: `npx supabase link --project-ref <ref>` then `npx supabase db push`.)
3. **For a demo instance only:** run `supabase/seed.sql` the same way. Skip it for production.
4. **Authentication → Sign In / Providers → Email:** turn **off** "Allow new users to sign up".
   (Even if left on, a self-signed-up account gets no role and sees nothing, but there's no reason to allow it.)
5. **Project Settings → API:** copy the Project URL, the `anon` public key and the `service_role` secret key.

## 2. Demo logins

```bash
cp .env.example .env.local   # paste URL + keys
npm install
npm run demo:users           # owner, staff, iso.alpha, iso.beta (password BloomDemo!2026)
npm run verify:isolation     # should print ALL ISOLATION CHECKS PASSED
```

## 3. Vercel

1. Push this repo to GitHub, then on Vercel choose **Add New → Project → Import** the repo. The framework is auto-detected as Next.js.
2. Environment variables (Production + Preview):

   | Name | Value |
   |---|---|
   | `NEXT_PUBLIC_SUPABASE_URL` | Project URL |
   | `NEXT_PUBLIC_SUPABASE_ANON_KEY` | anon public key |
   | `SUPABASE_SERVICE_ROLE_KEY` | service_role key (**Sensitive**) |
   | `NEXT_PUBLIC_DEMO_MODE` | `true` for the demo (lists demo emails on the login page), `false` in production |

3. Deploy. Then in Supabase, go to **Authentication → URL Configuration** and set the Site URL to the Vercel URL.

## 4. Backups

Add the repository secret `BACKUP_DATABASE_URL` (Supabase → Project Settings → Database → Connection string → *Session pooler*). The **Nightly backup** GitHub Action then stores a `pg_dump` every night. You can also run `npm run backup` from any machine that has `postgresql-client-17`.

To prove restores work, run the drill against any empty Postgres 17 server:

```bash
SOURCE_DATABASE_URL=<supabase url> SCRATCH_SERVER_URL=postgresql://postgres:pw@localhost:5432/postgres npm run backup:test-restore
```

## Resetting the demo between calls

SQL editor: run `scripts/reset-demo.sql`, then `supabase/seed.sql`. **Never on production.**
