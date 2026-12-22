-- =============================================================================
-- Database acceptance tests. Each check prints PASS or aborts with FAIL.
-- Covers exactly what the client asked to see:
--   1. Two read-only ISO partners each see only their own merchants, even via
--      a direct link / direct API call to the other partner's record.
--   2. Importing the same file twice changes nothing.
--   3. Correcting an amount never overwrites the original.
--   + roles, audit log, append-only tables.
-- Run with: npm run test:db
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned

create schema if not exists tests;
create or replace function tests.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond is distinct from true then raise exception 'FAIL: %', msg; end if;
  raise notice 'PASS: %', msg;
end $$;
-- Runs SQL and returns the error message it raised (or NULL if it succeeded).
create or replace function tests.error_of(stmt text) returns text language plpgsql as $$
begin
  execute stmt;
  return null;
exception when others then
  return sqlerrm;
end $$;
-- Runs a write and returns how many rows it actually changed (RLS filters silently).
create or replace function tests.rows_affected(stmt text) returns int language plpgsql as $$
declare n int;
begin
  execute stmt;
  get diagnostics n = row_count;
  return n;
end $$;
-- True when a write is refused outright (permission error) or silently affects 0 rows.
create or replace function tests.blocked(stmt text) returns boolean language plpgsql as $$
declare n int;
begin
  execute stmt;
  get diagnostics n = row_count;
  return n = 0;
exception when others then
  return true;
end $$;
grant usage on schema tests to anon, authenticated;
grant execute on all functions in schema tests to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Test users (on Supabase these are created by `npm run demo:users`)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, raw_app_meta_data) values
  ('00000000-0000-4000-a000-000000000001', 'owner.demo@example.com',     '{"role":"owner","full_name":"Olivia Owner"}'),
  ('00000000-0000-4000-a000-000000000002', 'staff.demo@example.com',     '{"role":"staff","full_name":"Sam Staff"}'),
  ('00000000-0000-4000-a000-000000000003', 'iso.alpha.demo@example.com', '{"role":"iso","iso_partner_code":"ALPHA","full_name":"Alex Alpha"}'),
  ('00000000-0000-4000-a000-000000000004', 'iso.beta.demo@example.com',  '{"role":"iso","iso_partner_code":"BETA","full_name":"Bailey Beta"}'),
  -- Someone who self-signed-up and tried to grant themselves owner via user_metadata:
  ('00000000-0000-4000-a000-000000000005', 'intruder@example.com',       '{}')
on conflict do nothing;
-- New employees start with no access (V6.6.1); this one gets the standard set.
select public.set_module_grants('00000000-0000-4000-a000-000000000002', public.standard_grants(), 'Test setup');
update auth.users set raw_user_meta_data = '{"role":"owner"}' where email = 'intruder@example.com';

select id as alpha_id from public.iso_partners where code = 'ALPHA' \gset
select id as beta_id  from public.iso_partners where code = 'BETA' \gset
select id as alpha_merchant from public.merchants where iso_partner_id = :'alpha_id' order by mid limit 1 \gset
select id as beta_merchant  from public.merchants where iso_partner_id = :'beta_id'  order by mid limit 1 \gset
select id as beta_line from public.residual_lines where iso_partner_id = :'beta_id' order by mid, period limit 1 \gset
select count(*) as alpha_merchants from public.merchants where iso_partner_id = :'alpha_id' \gset
select count(*) as beta_merchants  from public.merchants where iso_partner_id = :'beta_id' \gset
select count(*) as all_merchants   from public.merchants \gset

select tests.ok(
  (select role from public.profiles where email = 'intruder@example.com') is null,
  'Self-signup cannot grant itself a role via user_metadata (profile has NO access)');

-- ===========================================================================
\echo '--- ISO partner ALPHA (read-only) ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated"}';

select tests.ok((select count(*) from public.partner_merchants) = :alpha_merchants,
  format('Alpha sees exactly its own %s merchants', :alpha_merchants));
select tests.ok(not exists (select 1 from public.partner_merchants where iso_partner_id is distinct from :'alpha_id'),
  'Alpha sees no Beta, Gamma or unassigned merchants');
select tests.ok((select count(*) from public.partner_merchants where id = :'beta_merchant') = 0,
  'Direct link / API call to a Beta merchant id returns nothing');
select tests.ok((select count(*) from public.residual_lines where id = :'beta_line') = 0,
  'Direct API call to a Beta residual line returns nothing');
select tests.ok((select count(*) from public.residuals_view where iso_partner_id is distinct from :'alpha_id') = 0,
  'Residual report contains only Alpha residuals');
select tests.ok((select count(*) from public.residuals_view) > 0, 'Alpha does see its own residuals');
select tests.ok((select count(*) from public.period_summary where iso_partner_id is distinct from :'alpha_id') = 0,
  'Period summary totals contain only Alpha');
select tests.ok((select count(*) from public.iso_partners) = 1, 'Alpha sees only its own partner record');
select tests.ok((select count(*) from public.profiles) = 1, 'Alpha sees only its own user profile');
select tests.ok((select count(*) from public.residual_imports) = 0, 'Alpha cannot see import batches');
select tests.ok((select count(*) from public.audit_log) = 0, 'Alpha cannot see the audit log');

select tests.ok(tests.error_of(format(
  $q$insert into public.merchants (mid, dba_name, iso_partner_id) values ('X1', 'Sneaky', %L)$q$, :'alpha_id')) is not null,
  'Alpha cannot create merchants (read-only)');
select tests.ok(tests.rows_affected(format(
  $q$update public.merchants set dba_name = 'hacked' where id = %L$q$, :'alpha_merchant')) = 0
  and (select dba_name from public.partner_merchants where id = :'alpha_merchant') <> 'hacked',
  'Alpha cannot edit even its own merchant (update affects 0 rows)');
select tests.ok(tests.error_of(format(
  $q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
     select id, 0, 1, 'sneaky' from public.residual_lines limit 1$q$)) is not null,
  'Alpha cannot record corrections');
select tests.ok(tests.error_of($q$select public.import_residuals('x.csv', repeat('a', 64), 'P', '2026-12-01', '[]')$q$) is not null,
  'Alpha cannot import residual files');
select tests.ok(tests.rows_affected(
  $q$update public.profiles set role = 'owner' where id = '00000000-0000-4000-a000-000000000003'$q$) = 0
  and public.my_role() = 'iso',
  'Alpha cannot promote itself to owner');
rollback;

-- ===========================================================================
\echo '--- ISO partner BETA (read-only) ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated"}';
select tests.ok((select count(*) from public.partner_merchants) = :beta_merchants,
  format('Beta sees exactly its own %s merchants', :beta_merchants));
select tests.ok((select count(*) from public.partner_merchants where id = :'alpha_merchant') = 0,
  'Direct link to an Alpha merchant id returns nothing for Beta');
select tests.ok((select count(*) from public.residual_lines where id = :'beta_line') = 1,
  'Beta can open its own residual line');
rollback;

-- ===========================================================================
\echo '--- Anonymous (no login) ---'
begin;
set local role anon;
select tests.ok(tests.error_of('select count(*) from public.merchants') like '%permission denied%',
  'Anonymous API access to merchants is denied');
select tests.ok(tests.error_of('select count(*) from public.residual_lines') like '%permission denied%',
  'Anonymous API access to residuals is denied');
rollback;

-- ===========================================================================
\echo '--- Signed up but never invited (no role) ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000005","role":"authenticated"}';
select tests.ok((select count(*) from public.merchants) = 0 and (select count(*) from public.residual_lines) = 0,
  'Uninvited account sees no data');
rollback;

-- ===========================================================================
\echo '--- Staff editor: duplicate import prevention ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';

select tests.ok((select count(*) from public.merchants) = :all_merchants, 'Staff sees all merchants');

select processor as test_proc from public.merchants where id = :'alpha_merchant' \gset
select tests.ok(tests.error_of($q$select public.import_residuals('t.csv', repeat('9', 64), 'Brand New Processor', '2026-12-01', '[]')$q$)
  like '%Unknown processor%', 'Staff cannot introduce a new processor through an import');

create temp table r1 as select public.import_residuals('test_2026-12.csv', repeat('b', 64), :'test_proc', '2026-12-01',
  format('[{"row":2,"mid":%s,"dba_name":"x","volume":1000,"transactions":10,"amount":12.34},
           {"row":3,"mid":"TEST-NEW-1","dba_name":"New Merchant","amount":"5.00"},
           {"row":4,"mid":"","amount":1},
           {"row":5,"mid":"TEST-NEW-2","amount":"oops"}]',
         to_json((select mid from public.merchants where id = :'alpha_merchant')))::jsonb) as res;
select tests.ok((select res->>'status' from r1) = 'ok', 'First import succeeds');
select tests.ok((select (res->>'inserted')::int from r1) = 2, 'First import records the 2 valid rows');
select tests.ok((select (res->>'errors')::int from r1) = 2, 'Rows with a missing MID / bad amount are rejected and reported');
select tests.ok((select (res->>'new_merchants')::int from r1) = 0
            and not exists (select 1 from public.merchants where mid = 'TEST-NEW-1'),
  'An unknown MID never creates an account by itself');
select tests.ok((select (res->>'held')::int from r1) = 1 and (select (res->>'held_amount')::numeric from r1) = 5.00
            and exists (select 1 from public.statement_exceptions where mid = 'TEST-NEW-1' and kind = 'unknown_account' and status = 'open'),
  'The unknown MID is held in the exception queue ($5.00 unresolved)');
select tests.ok((select (res->>'control_total')::numeric from r1) = 17.34, 'The control total of the file is kept');

create temp table r2 as select public.import_residuals('test_2026-12 (copy).csv', repeat('b', 64), :'test_proc', '2026-12-01', '[]'::jsonb) as res;
select tests.ok((select res->>'status' from r2) = 'duplicate_file', 'Same file imported twice is refused');
select tests.ok((select count(*) from public.residual_imports where file_sha256 = repeat('b', 64)) = 1,
  'Second import of the same file creates no new batch');

create temp table r3 as select public.import_residuals('reexport.csv', repeat('c', 64), :'test_proc', '2026-12-01',
  format('[{"row":2,"mid":%s,"amount":12.34}]', to_json((select mid from public.merchants where id = :'alpha_merchant')))::jsonb) as res;
select tests.ok((select (res->>'inserted')::int from r3) = 0 and (select (res->>'duplicates')::int from r3) = 1,
  'A re-exported file (different bytes, same rows) adds no duplicate residuals');
create temp table r4 as select public.import_residuals('changed.csv', repeat('7', 64), :'test_proc', '2026-12-01',
  format('[{"row":2,"mid":%s,"amount":99.99}]', to_json((select mid from public.merchants where id = :'alpha_merchant')))::jsonb) as res;
select tests.ok((select (res->>'inserted')::int from r4) = 0 and (select (res->>'ambiguous')::int from r4) = 1,
  'A changed amount without a line ID is held for a decision, never guessed');
select tests.ok((select original_amount from public.residual_lines
                  where merchant_id = :'alpha_merchant' and processor = :'test_proc' and period = '2026-12-01') = 12.34,
  'The held change did not touch the original amount (still 12.34)');

-- =========================================================================
\echo '--- Corrections keep the original amount (staff propose, owner records) ---'
select id as line_id, original_amount as orig from public.residual_lines where id = :'beta_line' \gset
select tests.ok(tests.error_of(format(
  $q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason) values (%L, 0, 1, 'staff direct')$q$,
  :'line_id')) is not null, 'Staff cannot write a correction directly (owner approval required)');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
values (:'line_id', 999999, :orig + 25, 'Processor credit memo #1');
insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
values (:'line_id', 0, :orig + 10, 'Credit memo #1 revised');

select tests.ok((select original_amount from public.residual_lines where id = :'line_id') = :orig,
  'Original amount is unchanged after two corrections');
select tests.ok((select current_amount from public.residuals_view where id = :'line_id') = :orig + 10,
  'Current amount reflects the latest correction');
select tests.ok((select correction_count from public.residuals_view where id = :'line_id') = 2,
  'Both corrections are kept in history');
select tests.ok((select previous_amount from public.residual_corrections where residual_line_id = :'line_id' order by id limit 1) = :orig,
  'Server sets previous_amount (client-supplied 999999 was ignored)');
select tests.ok((select created_by from public.residual_corrections where residual_line_id = :'line_id' order by id desc limit 1)
  = '00000000-0000-4000-a000-000000000001', 'Correction is stamped with the owner who recorded it');
select tests.ok((select iso_payout from public.residuals_view where id = :'line_id')
  = round((:orig + 10) * (select split_pct from public.residual_lines where id = :'line_id') / 100, 2),
  'ISO split is calculated on the corrected amount');

select tests.ok(tests.blocked(format('update public.residual_lines set original_amount = 1 where id = %L', :'line_id'))
  and (select original_amount from public.residual_lines where id = :'line_id') = :orig,
  'Staff cannot overwrite an original amount via the API');
select tests.ok(tests.blocked(format('delete from public.residual_lines where id = %L', :'line_id')),
  'Staff cannot delete residual lines via the API');
select tests.ok(tests.blocked(format('update public.residual_corrections set corrected_amount = 1 where residual_line_id = %L', :'line_id'))
  and (select count(*) from public.residual_corrections where residual_line_id = :'line_id' and corrected_amount = 1) = 0,
  'Corrections cannot be edited');
select tests.ok(tests.error_of(format(
  $q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason) values (%L, 0, %s, 'same')$q$,
  :'line_id', :orig + 10)) like '%same as the current%', 'A no-op correction is refused');
select tests.ok(tests.error_of(format(
  $q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason) values (%L, 0, 1, '')$q$,
  :'line_id')) is not null, 'A correction needs a reason');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';

-- Staff cannot manage users or partners
select tests.ok(tests.rows_affected($q$update public.profiles set role = 'owner'
  where id = '00000000-0000-4000-a000-000000000002'$q$) = 0
  and public.my_role() = 'staff', 'Staff cannot change roles');
select tests.ok(tests.error_of($q$insert into public.iso_partners (name, code) values ('Rogue', 'ROGUE')$q$) is not null,
  'Staff cannot create ISO partners (owner only)');

select tests.ok((select count(*) from public.audit_log where table_name = 'residual_corrections') >= 2,
  'Corrections are written to the audit log');
select tests.ok(tests.blocked('delete from public.audit_log'), 'Staff cannot delete the audit log');
commit;

-- ===========================================================================
\echo '--- ISO sees the correction on its own line, but not the original row of others ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated"}';
select tests.ok((select count(*) from public.residual_corrections where residual_line_id = :'line_id') = 2,
  'Beta sees the correction history for its own line (transparency)');
rollback;
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated"}';
select tests.ok((select count(*) from public.residual_corrections where residual_line_id = :'line_id') = 0,
  'Alpha cannot see corrections on Beta lines');
rollback;

-- ===========================================================================
\echo '--- Owner: assigning an unassigned merchant attributes its history ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select id as unknown_ex from public.statement_exceptions where mid = 'TEST-NEW-1' and kind = 'unknown_account' \gset
insert into public.merchants (mid, dba_name, processor, status) values ('TEST-NEW-1', 'New Merchant', :'test_proc', 'active');
select id as new_merchant from public.merchants where mid = 'TEST-NEW-1' \gset
select tests.ok(tests.error_of(format($q$select public.resolve_exception(%s, 'link', '', %L)$q$, :unknown_ex, :'new_merchant')) like '%reason%',
  'Resolving an exception needs a reason');
select tests.ok((public.resolve_exception(:unknown_ex, 'link', 'Processor confirmed the new MID', :'new_merchant') ->> 'still_held') = 'missing_assignment',
  'Linking the unknown MID to an unassigned account keeps it held (missing assignment)');
update public.merchants set iso_partner_id = :'alpha_id' where mid = 'TEST-NEW-1';
select tests.ok((select iso_partner_id from public.residual_lines where mid = 'TEST-NEW-1') = :'alpha_id',
  'Unassigned residuals move to the ISO once the merchant is assigned');
select id as assign_ex from public.statement_exceptions where mid = 'TEST-NEW-1' and kind = 'missing_assignment' and status = 'open' \gset
select public.resolve_exception(:assign_ex, 'recheck', 'Assigned to Alpha') \g /dev/null
select tests.ok(not (select held from public.residual_lines where mid = 'TEST-NEW-1'),
  'After the owner assigns the account and rechecks, the line is released');
select tests.ok(tests.error_of(format($q$update public.merchants set iso_partner_id = %L where mid = 'TEST-NEW-1'$q$, :'beta_id')) is null
  and (select iso_partner_id from public.residual_lines where mid = 'TEST-NEW-1') = :'alpha_id',
  'Re-assigning the merchant later does not rewrite historical attribution');
select tests.ok(tests.error_of($q$insert into public.iso_partners (name, code) values ('Delta (demo)', 'DELTA')$q$) is null,
  'Owner can create ISO partners');
rollback;

-- ===========================================================================
\echo '--- Even the service role / database admin cannot overwrite history ---'
begin;
select tests.ok(tests.error_of(format('update public.residual_lines set original_amount = 1 where id = %L', :'line_id'))
  like '%cannot be overwritten%', 'Overwriting an original amount is blocked at the database level');
select tests.ok(tests.error_of(format('delete from public.residual_lines where id = %L', :'line_id'))
  like '%cannot be deleted%', 'Deleting a residual line is blocked at the database level');
select tests.ok(tests.error_of('delete from public.residual_corrections') like '%append-only%',
  'Deleting corrections is blocked at the database level');
select tests.ok(tests.error_of('delete from public.audit_log') like '%append-only%',
  'Deleting the audit log is blocked at the database level');
select tests.ok(tests.error_of('delete from public.residual_imports') like '%append-only%',
  'Deleting import batches is blocked at the database level');
rollback;

\echo 'Security and integrity suite passed'
