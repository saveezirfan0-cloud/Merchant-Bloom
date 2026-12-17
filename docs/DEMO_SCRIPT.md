# 30-minute demo script (Upwork call)

Before the call: run `scripts/reset-demo.sql` + `supabase/seed.sql` so December 2026 is not yet imported. Open 3 browser profiles (or 1 normal + 2 private windows): **Staff**, **ISO Alpha**, **ISO Beta**. Have the `samples/` folder ready.

## 1. Partner isolation (the main test), about 8 min
1. **Alpha** signs in. Show the dashboard, then Merchants (14). Point out there are no edit buttons.
2. **Beta** signs in and sees 13 *different* merchants.
3. In Alpha, open any merchant and **copy the URL from the address bar**.
4. Paste it into **Beta**'s window. Beta sees **"Record not found"**.
5. Do the same with a residual-line URL.
6. Explain *why*: the database (RLS) returns no row for Beta, so the page has nothing to show. Hiding a button would not be enough.
7. Optional, for the technical audience: run `npm run verify:isolation`. It signs in as each partner and calls the API directly by ID, bypassing the app.

## 2. Import the same file twice, about 7 min
1. **Staff → Imports.** Upload `1_northline_residuals_2026-12.csv`, processor *Northline Processing*, month *Dec 2026*. Result: 17 rows added.
2. Upload **the same file again**. Result: *"Duplicate file — nothing was imported"*, with a link to the original import.
3. Upload `2_northline_residuals_2026-12_REEXPORT.csv`. Same data, but the processor changed the column order and formatting, so it's a different file. Result: **0 added, 17 duplicates skipped**.
4. Upload `3_harbor_residuals_2026-12_with_errors.csv` (choose *Harbor Pay*). It shows a rejected bad amount, a rejected missing MID, a new MID created as *Unassigned*, and accepted `$1,234.56` / `(14.20)` formats. Open **Review import details** to show the per-row notes.

## 3. Correction keeps the original, about 6 min
1. **Staff → Residuals → Dec 2026** → click a merchant.
2. Record a correction, for example `400.00` with reason "Processor credit memo CM-1001".
3. Show: *Original (as imported)* is unchanged, *Current* updates, and History shows original → correction with author, time and reason.
4. Record a second correction to show the chain (superseded → current).
5. In **Alpha's** window (if the line is Alpha's), open the same line. Alpha sees the original and the correction with its reason, but has no form.
6. **Audit log** shows the entries.

## 4. Splits, export, backup, about 5 min
- **ISO partners:** default split per partner. Merchants can override it (see "override" in the list). Past months keep the split they were imported with.
- **Residuals → Export CSV** in Staff (all partners, with house net) vs Alpha (only Alpha rows, no house net).
- **Backup:** show `npm run backup:test-restore` output, i.e. "RESTORE VERIFIED … ISO user sees N own merchants and 0 others on the restored copy".

## 4b. Controls the owner has (optional, about 4 min)
- **Statements:** Alpha → Statements → Print / save as PDF. Staff can pick any partner.
- **Void a wrong import:** Owner → Imports → open the Dec 2026 Northline import → *Void this import* with a reason. Totals drop; the lines are still in the database; the same file can now be imported again.
- **Close a month:** Owner → Settings → Close month *Dec 2026*. Then try a correction or an import for that month: the database refuses it. Reopen it (logged in the audit log).
- **Staff can't move money:** as Staff, edit a merchant: the ISO partner and split fields are locked (owner only).
- **Two-factor:** Your account → set up an authenticator app; the owner can then require it for all staff in Settings.

## 5. Ownership and hosting, about 4 min
See `docs/CLIENT_ANSWERS.md`.
