# Deploying to Supabase Cloud + Vercel

About 15 minutes.

## 1. Supabase project

1. Create a project at supabase.com (choose a US East region for Eastern-time users).
2. **SQL Editor → New query** → paste and run each file in `supabase/migrations/` in name order, one at a time, all of them.
   (Or with the CLI: `npx supabase link --project-ref <ref>` then `npx supabase db push`.)
3. **For a demo instance only:** run `supabase/seed.sql` the same way. Skip it for production.
4. **Authentication → Sign In / Providers → Email:** turn **off** "Allow new users to sign up".
   (Even if left on, a self-signed-up account gets no role and sees nothing, but there's no reason to allow it.)
5. **Project Settings → API:** copy the Project URL, the `anon` public key and the `service_role` secret key.

## 2. Demo logins

```bash
cp .env.example .env.local   # paste URL + keys
npm install
npm run demo:users           # 7 demo logins (password BloomDemo!2026)
# then run supabase/seed-launch.sql and supabase/seed-v66.sql in the SQL editor (demo only)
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
   | `NEXT_PUBLIC_SITE_URL` | Public address, used in signing links and calendar feeds |
   | `VAULT_ENCRYPTION_KEY` | `openssl rand -base64 32` (**Sensitive**). Keep a copy away from the backups: without it, vault files cannot be opened |
   | `CRON_SECRET` | At least 24 random characters (**Sensitive**) |
   | `NEXT_PUBLIC_DEMO_MODE` | `true` for the demo (lists demo emails on the login page), `false` in production |

3. Deploy. Then in Supabase, go to **Authentication → URL Configuration** and set the Site URL to the Vercel URL.

Mail, mailbox, AI, transcription and lookup settings are optional. They are listed in `.env.example`. No mail is sent until `MAIL_LIVE=true`.

### Calendar sync (optional)

Each person connects their own calendar on My day. Set up Google, Microsoft or both; without keys the screen says it is not set up.

- Google: an OAuth client of type "web". Set `GOOGLE_CALENDAR_CLIENT_ID` and `GOOGLE_CALENDAR_CLIENT_SECRET` (**Sensitive**). Scopes: `openid`, `email`, `calendar.app.created`.
- Microsoft: an app registration of type "web". Set `MS_CALENDAR_TENANT_ID`, `MS_CALENDAR_CLIENT_ID` and `MS_CALENDAR_CLIENT_SECRET` (**Sensitive**). Delegated permissions: `openid`, `email`, `offline_access`, `Calendars.ReadWrite`.
- Return address for both: `https://<your site>/api/calendar-sync/callback`. `NEXT_PUBLIC_SITE_URL` and `VAULT_ENCRYPTION_KEY` must be set.

The CRM adds one calendar, "Merchant Bloom CRM", to the person's account and reads only that one. It was tested against pretend services; try it with one real account of each kind before the team uses it.

### Scheduled job

Something must call `POST https://<your site>/api/cron/tick` **every 5 minutes** with the header `Authorization: Bearer <CRON_SECRET>`. It reads the mailbox, syncs the connected calendars, raises alerts, seals signed agreements and sends queued mail. Use any scheduler (an uptime service, a server's crontab, or the `scheduler` service in `docker-compose.yml`). Without it, those things only happen when the job is called by hand.

### Connecting a processor

Until a processor gives written access, its statements come in as files and the Connections page says it is waiting. The feed has only been tested against a pretend server, so treat the first real pull as a test.

1. Get the processor's written approval for read-only access, its API guide and a key. Keep the key out of e-mail and out of the CRM.
2. On **Connections → Change**, set API access to *confirmed* and the route to *API with file fallback*. Write down the fallback.
3. On **Connections → Statements by API → Settings** (designated owner, signed in with two steps) enter the address, how the key is sent, how the month and pages are asked for, and the processor's name for each column. Leave "Read on schedule" off.
4. On the server, add two variables and deploy again:

   | Name | Value |
   |---|---|
   | `PROCESSOR_FEED_HOSTS` | Host names the server may call, comma separated, such as `api.example.com`. Exact names only |
   | `PROCESSOR_FEED_KEY_…` | The key (**Sensitive**). The settings show the exact name. For user name and password, write `name:password` |

5. Press **Test connection**. It reads one page, shows the field names and saves nothing.
6. Press **Fetch now** for a month that you also have as a file. The import must show every row as already on file. Record this under **Record test**, then turn on "Read on schedule".

What to expect:

- The job reads last month again every day until that month is closed. The same rows are never added twice, by file or by API. A changed amount waits for approval.
- Access refused (401, 403): one alert, one new try a day. Replace the key on the server, then press **Fetch now**. Meanwhile import the file.
- Too many calls (429): the server waits as long as the processor asks. There is an alert only after a day.
- Changed fields: nothing is saved. Approve the new layout under **Exceptions**, and correct the column names in the settings if they changed.
- One row that cannot be read holds the whole pull, as does a page that fails halfway.
- Limits: 100 pages, 20,000 rows and 16 MB in one pull. A scheduled pull has about 12 seconds; **Fetch now** has 45.

## 4. Backups

Backups use **Supabase's automatic daily backups** (Pro plan: Supabase → Database → Backups). There is no GitHub backup job. For finer recovery (restore to any minute), add Point-in-Time Recovery in the same screen.

**Restore drill** (do it once before go-live, then monthly, and record how long it took):
1. Supabase → Database → Backups → pick the latest backup → **Restore to a new project**. Production is not touched.
2. In both projects' SQL editor, run `scripts/backup/manifest.sql`. Every count and total must match.
3. Point the isolation check at the new project and run it: `NEXT_PUBLIC_SUPABASE_URL=<new project url> NEXT_PUBLIC_SUPABASE_ANON_KEY=<its publishable key> npm run verify:isolation`. Every check must pass (each ISO still sees only its own merchants).
4. Pause or delete the drill project afterwards.

**Optional extra copy outside Supabase:** `npm run backup` (needs `DATABASE_URL` and `postgresql-client-17`) writes a `pg_dump` you can keep on your own storage. Set `BACKUP_PASSPHRASE` to encrypt it, `BACKUP_REMOTE` for an off-site copy with rclone, and `BACKUP_KEEP_DAYS` to remove old local files. The vault key is not in the dump, so store it separately. `npm run backup:test-restore` restores such a dump into any empty Postgres 17 server and runs the same checks:

```bash
SOURCE_DATABASE_URL=<supabase url> SCRATCH_SERVER_URL=postgresql://postgres:pw@localhost:5432/postgres npm run backup:test-restore
```

## Resetting the demo between calls

SQL editor: run `scripts/reset-demo.sql`, then `supabase/seed.sql`. Then `npm run demo:users`, then `supabase/seed-launch.sql` and `supabase/seed-v66.sql`. **Never on production.**
