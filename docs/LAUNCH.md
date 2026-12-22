# Launch phase and options

Branch `launch`, on top of `wave-1-2`. All data is synthetic, and payouts are **simulated**: a release creates a reference and moves no money.

## Not proven yet

Read this first. These parts are built, but nobody has run them against the real service, because that needs the company's own accounts.

| Part | What has been tested | What is missing |
|---|---|---|
| Shared mailbox (Gmail or Microsoft 365) | Sorting messages into cases, using test messages | Read access to the real mailbox |
| Outgoing e-mail | Messages reach the outbox. Nothing is sent until `MAIL_LIVE=true` | A sending account and a verified domain |
| AI drafts | The rules around a draft: fresh data only, no invented cause, a person approves | An API key and a monthly cap |
| Voice notes | A typed or browser transcript becomes a task after confirmation, with day, hour, time zone, person and account | A real microphone, and a transcription service, if wanted |
| Processor lookups by API | File route only | Each processor's written confirmation of access |
| Real statement layouts | Synthetic files | One real sample file per program |
| Docker image | The image builds, starts and serves the app: 40 launch checks passed against it and 2 failed on the phone chart, since fixed, before a time limit stopped the run | The whole compose stack (database, scheduler, backups) on the company's server |
| Separation from a sister company (X16) | Two test installations refuse each other's sign-ins, sessions, exports and schedulers | The same check on the real pair, see below |

## Migrations

Apply in name order after the `wave-1-2` ones.

| File | Contents |
|---|---|
| `20261222000001_launch_roles.sql` | `cpa` and `merchant` roles |
| `20261222000002_launch_operations.sql` | Alerts, cases, mailbox, absences, tasks, meetings, renewals, feed checks |
| `20261222000003_launch_signing_vault.sql` | Agreements, signing, encrypted vault, retention |
| `20261222000004_launch_finance_migration.sql` | Owner profit, expenses, accounting export, history migration |
| `20261222000005_options_and_closeout.sql` | Per-item payments, comparisons, schedule audit, portfolios, portals, replay, offboarding |
| `20261222000006_contract_rules.sql` | Dated earnings, referral terms, terms per account, pooled cost, contract check, bill checks |

## Screens

| Scope item | Screen |
|---|---|
| Signing and vault | `/agreements`, `/signing`, `/vault` |
| History migration and switch-over | `/migration` |
| Support cases, mailbox, drafts | `/cases`, `/mailbox` |
| Partner questions | `/questions` |
| My day, tasks, meetings, calendar feed, two-way calendar sync (needs Google or Microsoft keys) | `/my-day`, `/tasks`, `/meetings` |
| Owner profit and accounting export | `/profit`, `/cpa` |
| Program routes and feed health | `/connections` |
| Split rules, per-item payments, contract check | `/rules`, `/items`, `/money` |
| Compare schedules, read a PDF, check the first bills | `/compare` |
| Schedule audit | `/schedule-audit` |
| Outage or real loss of activity | `/activity` |
| Portfolio purchase analysis | `/portfolios` |
| Partner and merchant portals | `/submit-lead`, `/portal` |
| Replay closed months with other terms | `/replay` |
| Location profit after service cost | `/locations` |
| Expected, accepted, received | `/daily` |
| Cover when a feed or person is away | `/continuity` |
| Who can see what | `/overview` |

## Rules worth knowing

- **Statement total** is what the payer stated: the latest file of each program, added up. It does not include our own corrections.
- **Contract check** needs a source other than the payer's statement. Without one the month stays *unverified*. An open gap blocks payout approval until the owner settles it with a note.
- **Terms per account** (a switch on each program): an account without its own split rule is held. It inherits neither the partner's rule nor the default split. Switch this on for bank-debit programs.
- **Fixed-payout programs** pay no staff commission. An employee who brought the account in is paid only under recorded referral terms.
- **Losses** are never taken from staff. A partner's loss share is recovered from later earnings and never exceeds them.
- **A statement cannot be closed** while the split rules for that month have not been applied.

## The 18 programs

Each program has one file layout. An API route is optional and needs that processor's confirmation first. Private providers keep neutral names here.

PayArc · WOW / Netevia · Luqra · Global Payments · Payment Bridge · Private A · Private B B2C · Private B B2B · Private B ATM · PayArc ACH · Netevia ACH · Payment Bridge ACH · Private A ACH · Private B ACH · Private A low risk · Private A medium risk · Private B low risk · Private B medium risk

Register each one on `/processors`, set its route on `/connections`, then import one real sample. The owner approves the layout once.

## Acceptance map

This is the developer's own evidence from automated tests on synthetic data. It is not a witnessed acceptance.

- **Tested**: an automated test covers the main expected result.
- **Partly**: some of the expected result is tested; the note says what is left.
- **Open**: not demonstrated.

### X01 to X26

| ID | Status | Note |
|---|---|---|
| X01 | Tested | |
| X02 | Tested |  |
| X03 to X10 | Tested | X03 in `99_day_and_scope.sql` |
| X11 | Tested | Backup, restore and rerun in `tests/db/restore.sh` |
| X12 | Tested | |
| X13 | Tested | The same month by file and by API, in either order, adds nothing twice. Synthetic data, in `99d_processor_feeds.sql` |
| X14, X15 | Tested | |
| X16 | Tested | Two test installations with their own database, keys and secrets. Repeat on the real pair |
| X17 to X19 | Tested | |
| X20 | Partly | Rules tested without a live AI service |
| X21 | Tested |  |
| X22 to X24 | Tested | |
| X25 | Tested | Expected, accepted, received, and one task with an owner for the gap, in `99e_remaining_scope.sql` |
| X26 | Tested | Synthetic feed and staff member |

### F01 to F34

| ID | Status | Note |
|---|---|---|
| F01 to F06 | Tested | |
| F07 | Tested |  |
| F08 to F11 | Tested | |
| F12 | Tested |  |
| F13 to F27 | Tested | F13 covers one case per gap |
| F28 | Tested |  |
| F29 | Tested |  |
| F30 to F32 | Tested | |
| F33 | Tested |  |
| F34 | Tested | |

### N01 to N45

| ID | Status | Note |
|---|---|---|
| N01 | Open | Handover step |
| N02 to N06 | Tested | N03 was also witnessed on the demo call |
| N07 | Partly | Access removal tested. An independent restart is a handover step |
| N08 | Tested | |
| N09 | Tested | 36 synthetic months. The company's own history is loaded at migration |
| N10 to N19 | Tested | |
| N20 | Tested |  |
| N21 | Tested | |
| N22 | Tested |  |
| N23 | Tested | The file is refused and its rows are not kept. The designated owner gets its name, columns and sender (`99_day_and_scope.sql`) |
| N24 to N32 | Tested | N30 and N32 in `99_day_and_scope.sql` |
| N33 | Partly | Status per program tested. Real claims need real evidence at go-live |
| N34 to N36 | Tested | |
| N37 | Tested | Every connection the server opened during the launch suite went to its own database |
| N38 to N40 | Tested | N38 and N39 in `99_day_and_scope.sql` |
| N41, N42 | Tested | Fixed in `20261224000003_money_fixes.sql`, tested in `99_money_fixes.sql` |
| N43 | Tested |  |
| N44, N45 | Tested | |

## Tests

```bash
npm run test:db                      # 443 checks
bash tests/db/restore.sh             # 10 checks: half-finished work through a real backup and restore
node tests/e2e/launch.mjs            # 76 browser checks; needs CRON_SECRET in the environment
node tests/e2e/walkthrough.mjs       # fresh demo data
node tests/e2e/v53.mjs               # fresh demo data
node tests/e2e/companies.mjs         # two installations; see the top of the file
node tests/e2e/mfa.mjs               # run last: it turns two-factor on
npm run verify:isolation
npm run backup:test-restore
```

## Runbook

**Every day.** Open *My day*: overdue cases, missed meetings, late feeds and failed jobs appear there.

**Every month.** Import each program's file, clear `/exceptions`, publish, apply split rules, enter deposits, settle the contract check, close partner statements, then approve payouts. Statements close in order, month by month. A partner who was paid before the CRM needs an opening balance first (0 is fine). A change to an earlier closed statement is settled in the next one, on its own line.

**A feed is late.** Check the feed before contacting merchants. Import the file by hand; the case closes with a note.

**The scheduled job stopped.** Call `POST /api/cron/tick` with `Authorization: Bearer <CRON_SECRET>`. The reply names the step that failed. 503 means a setting is missing, 401 a wrong secret.

**Someone leaves.** Users → offboard. Choose who takes over. Access ends at once, commission stops, and earned amounts and signed shares stay.

## If something goes wrong

1. **Contain.** Deactivate the account concerned. For a leaked key, replace it in Supabase or the hosting settings and redeploy.
2. **Keep the evidence.** Do not delete anything. Export the audit log and note times in Eastern time.
3. **Assess.** The audit log shows sign-ins, exports and refused file access.
4. **Recover.** Restore into a **new** project, compare the manifests, then switch over.
5. **Tell people.** The owner decides who must be informed, with legal advice. Write down cause and fix.

## Keeping and removing data

- Financial records, audit entries and signed agreements are never deleted by the app.
- A vault file has a retention date. Purging earlier needs a written reason, and the record of the file stays.
- Local backup files older than `BACKUP_KEEP_DAYS` are removed. Remote copies follow the storage provider's own rules.
- Retention periods are a decision for the company and its adviser.

## Two companies

Do not put a sister company in this database. Give it its own deployment, database, mailbox, storage and keys, and test X16 between the two before either goes live.

## Before going live

- [ ] New production database, all migrations, **no** seed files
- [ ] `NEXT_PUBLIC_DEMO_MODE=false`, public sign-up off, two-factor required
- [ ] `VAULT_ENCRYPTION_KEY`, `CRON_SECRET` and `NEXT_PUBLIC_SITE_URL` set; the vault key also stored away from the backups
- [ ] Scheduler calling every 5 minutes
- [ ] Encrypted off-site backup running, and one restore drill timed and recorded
- [ ] One real sample file approved per program
- [ ] Two past months compared by MID, partner and cash on `/migration`
- [ ] Agreement templates reviewed by a lawyer
- [ ] Owner walks through the acceptance list and signs it
