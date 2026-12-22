# V5.3 — Waves 1 and 2: what is built and how it is proven

Branch `wave-1-2`. Everything runs on synthetic data. Payouts are **simulated**:
releasing creates a reference (`SIM-YYYYMM-xxxxxxxx`) and no money moves.

## Migrations (apply in order, after the existing ones)

| File | Contents |
|---|---|
| `20261220000001_referral_role.sql` | `referral` role |
| `20261220000002_wave1_registry_access.sql` | Processor/program registry (open · selective · locked), designated owner + two-factor for private providers, legal entities, contacts, terminals, account-work fields, owner-only My Comments, private audit rows |
| `20261220000003_wave1_pipeline_imports.sql` | Exception queue, layout versions, leads + stage history + referral claims, tasks (sanitized release), staged statement import (`import_statement`), publish/hold, account file import |
| `20261221000001_wave2_money.sql` | Split rules (ordered steps, preview, over-allocation reason, partial-month hold), closed-month adjustments, partner statements with loss carry-forward, bank deposits + reconciliation, payee document/bank holds, payout runs (approve, release once, outcomes), pricing schedules (tiered, all-volume, flat, % + fixed, weighted split), restore manifest |

## The brief's acceptance files

The files are in `samples/v53/`. Each one has a SQL test in `tests/db/40_v53_wave1.sql` / `50_v53_wave2.sql`.

| File | Expected | Result |
|---|---|---|
| 00 accounts | MID kept as text; A and B separate read-only ISOs | ✓ |
| 01 original | 3 rows, $250 net, A earns $100 | ✓ |
| 02 reordered | 0 new rows | ✓ |
| 03 revision | A2 staged for review; after approval $240, A earns $96; replay adds 0 | ✓ |
| 04 beta (cents) | $330 gross; B1 pays B $60; B4 $30 house; B2/B3/B5 held ($100 unresolved); no publication until reviewed | ✓ |
| 05 bank | gap $5 → $0; document hold; owner releases once | ✓ |
| TIER | 2,400 units → $2,700; F02/F04 fee cases; 900/800/700 weights → $1,012.50 / $900 / $787.50; savings $180 (owner only) | ✓ |

## Screens

| Screen | Who | What |
|---|---|---|
| `/processors` | owner (staff see open ones) | Registry, programs, visibility, named-staff grants |
| `/leads`, `/leads/[id]` | staff | Pipeline stages with reasons, referral claims, convert to account |
| `/tasks` | staff | Tasks, incl. sanitized tasks on selective providers (neutral reference only) |
| `/search` | staff, ISO | One search across what the user may see |
| `/imports` | staff | Statement file (layout check, control total, original kept), account file, deposit file |
| `/exceptions` | staff; owner decides | Unknown/ambiguous accounts, missing assignment, zero split, missing rows, layout changes; publish the month |
| `/rules` | owner (staff view) | Split rules with preview |
| `/money` | staff; owner closes | Reconciliation (expected · statement · deposited) and partner statements |
| `/payouts` | staff record; owner verifies and releases | Document/bank holds, payout runs, simulated release, outcomes |
| `/pricing` | staff; owner sees reference + savings | Schedules and calculator |
| `/referrals` | referral partner | Only their own introductions and earnings |
| `/comments`, `/restore` | designated owner with two-factor | Private comments; restore manifest |

## Behaviour changes to be aware of

- Files imported by **staff or the owner are held unpublished** until the owner publishes the month on `/exceptions`. Partners don't see them before that. Backend imports (seed) publish automatically.
- **Unknown MIDs are no longer created as merchants.** They are held as "Unknown account" exceptions until linked.
- A file whose **column names differ** from the processor's approved layout posts nothing until the owner approves the new layout, with a reason. A reordered file with the same columns is fine.
- Without line IDs, two identical rows are **both kept** (grouped counts). Line IDs are strongly recommended.
- A revision to a **closed month** becomes an adjustment in the next open month and never edits the closed statement.

## Restore / handoff check

1. Before a backup or migration: sign in as the designated owner (with two-factor), open **Restore check**, and download the manifest JSON. It has a row count and a content fingerprint for every business table.
2. After restoring into the new project: download it again and compare the two files. Every `row_count` and `content_hash` must match.
3. Run `npm run verify:isolation` against the restored project.

## Tests

```bash
npm run test:db                      # all SQL suites incl. 40_v53_wave1 and 50_v53_wave2
node tests/e2e/walkthrough.mjs       # original acceptance walkthrough (updated for staged imports)
node tests/e2e/v53.mjs               # every new screen per role + TIER in the browser
node tests/e2e/mfa.mjs
```

Last local run (fresh `supabase db reset` + `npm run demo:users`): all four pass.
