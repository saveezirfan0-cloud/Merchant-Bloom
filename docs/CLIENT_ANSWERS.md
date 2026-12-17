# Answers to Merchant Bloom's questions (draft — review prices/terms before sending)

> Internal note: prices below are list prices as last known. **Check supabase.com/pricing and vercel.com/pricing before quoting.** The earlier message said "$20 for each service". Supabase Pro was $25/month, and Vercel's free Hobby plan is for non-commercial use only. Correct the quote if needed.

**Can we run the entire system on our own server without relying on your accounts?**
Yes. The app is a standard Next.js application (Dockerfile included). The database and login layer is Supabase, which is open source and self-hostable with Docker. You can run both on one Linux server you control (see `docs/SELF_HOSTING.md`). Alternatively, you can use Supabase Cloud and Vercel accounts **created in your company's name**. Either way, nothing runs on my accounts.

**What source code and usage rights do we receive?** *(confirm terms yourself)*
The complete source code in a GitHub repository owned by you: app, database schema and security policies, migrations, tests, backup scripts and documentation. On payment, full ownership/unrestricted rights to use, modify and host it, with no licence fees. Third-party open-source components (Next.js, Supabase client libraries, PostgreSQL) remain under their own permissive licences (MIT/Apache/PostgreSQL).

**Itemised running costs (hosted option)**

| Item | What it covers | Approx. monthly |
|---|---|---|
| Supabase Pro | PostgreSQL database, user login, API, daily backups (7-day retention), 8 GB DB | ~$25 |
| Vercel Pro | Web app hosting, SSL, deployments (Hobby is non-commercial only) | ~$20 per member |
| Independent backups | Nightly `pg_dump` via GitHub Actions (free tier) or your own server | $0 |
| **Total** | | **~$45/month** |

Self-hosted option: the cost is your server only (roughly $20–40/month for a 2 vCPU / 4 GB VPS).

**Do costs increase as we add partners?**
No per-user or per-partner fees in the software. Supabase Pro includes 100,000 monthly active users. Costs would only grow if data volume exceeded the included database size (8 GB, far beyond years of monthly residual files), or with extra Vercel team seats.

**Does the pilot include the full merchant/ISO + residual scope?**
The current demo ($350) covers: two read-only ISO accounts with database-level (API/URL) isolation; owner, staff and ISO roles; CSV residual import with duplicate prevention (same file, re-exported file) and multiple legitimate lines per MID per month; per-merchant split overrides; original-preserving corrections; staff proposals that only the owner can approve; owner-only full exports, deletion and approvals; sign-in, change and download logs; mandatory two-factor for all roles; and a nightly independent backup that is restored into a fresh database and verified.

Anything beyond that (the full CRM, a referral status-only portal, 24/7 inbox monitoring) is quoted separately based on scope.

**Who controls production?**
All production accounts (Supabase, Vercel or your server, GitHub, keys) are created in Merchant Bloom's name. The developer has no permanent access: you invite them for a job and remove them afterwards. Sensitive documents stay outside the CRM.
