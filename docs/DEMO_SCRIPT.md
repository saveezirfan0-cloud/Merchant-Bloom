# Demo script: Saturday call (about 40 min)

Before the call: run `scripts/reset-demo.sql` then `supabase/seed.sql` (Supabase SQL editor) so December 2026 is not yet imported and no proposals are waiting.
Open 4 browser profiles (or normal + private windows): **Owner**, **Staff**, **ISO Alpha**, **ISO Beta**. Have the `samples/` folder ready.
Demo password for all four: `BloomDemo!2026`.

Each section maps to one of Vladimir's requests.

## 1. Partner isolation, about 5 min
1. **Alpha** signs in: Dashboard, then Merchants (14). There are no edit buttons.
2. **Beta** signs in and sees 13 *different* merchants.
3. In Alpha, open a merchant and **copy the URL**. Paste it into **Beta**'s window: **"Record not found"**. Repeat with a residual-line URL.
4. Why: the database (Row Level Security) returns no row for Beta. Hiding a button would not be enough.

## 2. Repeat and re-exported residual import, about 6 min
1. **Staff → Imports.** Upload `1_northline_residuals_2026-12.csv`, processor *Northline Processing*, month *Dec 2026*: 17 rows added.
2. Upload **the same file again**: *"Duplicate file — nothing was imported"*.
3. Upload `2_northline_residuals_2026-12_REEXPORT.csv` (same data, different column order and formatting): **0 added, 17 duplicates skipped**.
4. **Multiple legitimate lines for one MID in a month:** upload `4_northline_fees_2026-12_multi_line.csv` (same processor and month). It has the base residual for 3 MIDs again **plus** a monthly fee, PCI fee, equipment-lease bonus and chargeback adjustment for the same MIDs. Result: **5 added, 3 duplicates skipped**. The duplicate key is *merchant + processor + month + line type*, so real extra lines go in and repeats don't.
5. Open a merchant (e.g. Aspen Hardware): Dec 2026 now shows the residual plus its fee/bonus lines.
6. Optional: `3_harbor_residuals_2026-12_with_errors.csv` (*Harbor Pay*) shows rejected rows with reasons.

## 3. Staff can only propose, the owner approves (the gap you found), about 8 min
1. **Staff → Residuals → Dec 2026** → open a line. The form now says **"Send for owner approval"**.
2. Enter `400.00`, reason "Processor credit memo CM-1001", send.
3. Point out: **Current amount and ISO payout did not change.** The card says *Waiting for owner approval*. Staff has no Approve button.
4. In **Alpha's** window, the same line shows nothing pending: partners never see unapproved numbers.
5. **Owner → Approvals** (badge shows 1): the proposal with old amount, new amount, reason and who proposed it.
6. Click **Reject…** to show a reason is required, then go **Back** and **Approve**.
7. Open the line: Original unchanged, Current updated, History reads *"proposed by Sam Staff · approved by Olivia Owner"*.
8. Alpha now sees the correction and its reason.
9. Correction history: propose a second change and reject it. It stays listed under *Proposals not applied* with the owner's reason.

## 4. Per-merchant split override (owner-approved), about 4 min
1. **Staff →** open a merchant → *Propose ISO / split change* → tick *Change the split override* → `55` → reason → send.
2. Nothing changes yet. **Owner → Approvals → Approve.**
3. The merchant now shows *55% (merchant override)* and the change history shows who proposed and who approved.
4. Past months keep the split they were imported with; new imports use 55%.
5. Staff creating a new merchant cannot set a split either (only the owner).

## 5. Owner-only controls, about 6 min
- **Full exports are owner-only.** Staff has no Export buttons, and calling the export URL directly returns *403*. The owner exports everything; an ISO can export only its own statement.
- **Deletion is owner-only.** Owner → a merchant with no residuals → Edit → *Delete merchant* (type DELETE). Residual lines are never deleted; a wrong import is **voided** with a reason instead.
- **Logs:** Owner → Audit log → filter *Sign-ins & downloads*: sign-ins, failed sign-ins and every export with who/when. Other filters show every change with before/after.
- **Close a month:** Settings → close *Dec 2026*; imports, corrections and approvals for that month are then refused by the database.

## 6. Mandatory MFA for all roles, about 4 min
1. **Owner → Your account** → set up an authenticator app (scan the QR, enter the code).
2. **Settings → Two-factor policy → "Required for everyone"**. The owner must have MFA on to turn this on.
3. Sign in as **Alpha**: she is sent to set up two-factor and sees **no data** until she does. This is enforced in the database (JWT `aal2`), not just the screen.
4. Set the policy back to *Optional* after the demo (or run the reset script).

## 7. Daily backup, restored into a fresh environment, about 5 min
- Supabase takes an automatic **daily backup** of the database (Supabase → Database → Backups). It is separate from the app and runs whether or not anyone is logged in.
- Show the restore drill done before the call: a backup restored into a **brand-new Supabase project** ("Restore to new project"). In that project, `scripts/backup/manifest.sql` gives the same counts and totals as production, and `npm run verify:isolation` (pointed at the new project) passes: each ISO still sees only its own merchants.
- Point out what is restored: all residuals, corrections, proposals, audit log and logins (hashed passwords).
- Extra copy outside Supabase, if wanted: `npm run backup` writes a `pg_dump` file to storage Merchant Bloom controls.

## 8. Ownership, access and documents, about 2 min
- Production Supabase, Vercel (or own server), GitHub repo and keys are created in **Merchant Bloom's** name. The developer gets temporary access only when invited and is removed after each job.
- Sensitive documents (applications, IDs, bank letters) stay outside the CRM; it stores only the data needed for residuals.
- See `docs/CLIENT_ANSWERS.md` and `docs/SELF_HOSTING.md`.
