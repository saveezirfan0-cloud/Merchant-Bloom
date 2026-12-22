# Running everything on your own server

Nothing in this system depends on the developer's accounts. There are two parts, and both are open source:

| Part | What runs | Options |
|---|---|---|
| Web app | Next.js (this repo) | Vercel **or** the Docker image in this repo on any Linux server |
| Database + login | PostgreSQL + Supabase Auth + Supabase REST API | Supabase Cloud **or** self-hosted Supabase (Apache-2.0, Docker) on your server |

## Option A: fully self-hosted (app + database on one server)

Suggested minimum: 2 vCPU, 4 GB RAM, 40 GB disk, Ubuntu 24.04, with Docker installed.

1. **Supabase stack.** Follow the official guide (https://supabase.com/docs/guides/self-hosting/docker):
   ```bash
   git clone --depth 1 https://github.com/supabase/supabase
   cp -r supabase/docker ./supabase-stack && cd supabase-stack
   cp .env.example .env   # set POSTGRES_PASSWORD, JWT_SECRET, ANON_KEY, SERVICE_ROLE_KEY, SITE_URL, DISABLE_SIGNUP=true
   docker compose up -d
   ```
2. **Schema.** Run every file in `supabase/migrations/` in name order:
   ```bash
   for f in supabase/migrations/*.sql; do psql "postgresql://postgres:<POSTGRES_PASSWORD>@localhost:5432/postgres" -v ON_ERROR_STOP=1 -f "$f"; done
   ```
3. **App.** From this repo, with `NEXT_PUBLIC_SUPABASE_URL` set to your Supabase API URL (e.g. `https://api.yourdomain.com`), `NEXT_PUBLIC_SITE_URL`, `VAULT_ENCRYPTION_KEY` and `CRON_SECRET` in `.env` (optional mail, mailbox and AI settings go in `.env.server`):
   ```bash
   docker compose up -d --build app scheduler
   ```
4. **First owner login.** Set `.env.local` to point at your stack, then run `npm run demo:users` and change the passwords, or create one user in Supabase Studio with app_metadata `{"role":"owner"}`.
5. **TLS.** Put Caddy or nginx on this server in front of ports 3000 (app) and 8000 (Supabase API). It is required: port 3000 answers only on the server itself, and the proxy adds the visitor's address (`X-Forwarded-For`) that the signing record keeps. With nginx, set `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`.
6. **Backups.** Set `BACKUP_DATABASE_URL` in `.env`, then run `docker compose --profile backup up -d backup`. This writes a nightly dump to `./backups` and keeps 30 days (`BACKUP_KEEP_DAYS`). Set `BACKUP_PASSPHRASE` to encrypt it. Copy `./backups` off the server (rsync, S3, etc.).

## Option B: Supabase Cloud database + your server for the app

Do step 3 only, pointing at your Supabase Cloud project.

## Moving between hosts

Use `scripts/backup/backup.sh` on the old database, then `scripts/backup/restore.sh` into the new one. Logins (hashed passwords) move with it, and the restore verifies that every row and total matches.

**Two-factor:** make sure authenticator-app (TOTP) MFA is enabled in your Supabase Auth settings (self-hosted: `GOTRUE_MFA_TOTP_ENROLL_ENABLED=true` and `GOTRUE_MFA_TOTP_VERIFY_ENABLED=true`). It is on by default in Supabase Cloud and in this repo's `supabase/config.jsonc`. Without it nobody can turn on two-factor, and the owner can't require it.
