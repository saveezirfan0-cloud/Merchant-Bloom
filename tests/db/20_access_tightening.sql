-- =============================================================================
-- Access tightening, period close, import void, MFA requirement, audit events.
-- Runs after 10_security_and_integrity.sql (reuses its helpers and test users).
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned

select id as alpha_id from public.iso_partners where code = 'ALPHA' \gset
select id as beta_id  from public.iso_partners where code = 'BETA' \gset
select id as alpha_merchant from public.merchants where iso_partner_id = :'alpha_id' order by mid limit 1 \gset
select id as nov_line from public.residual_lines where iso_partner_id = :'alpha_id' and period = '2026-11-01' order by mid limit 1 \gset
select id as nov_import from public.residual_imports where period = '2026-11-01' order by file_name limit 1 \gset
select id as test_import, processor as test_proc from public.residual_imports where file_sha256 = repeat('b', 64) \gset

-- A staff note on an Alpha merchant (written as the database owner).
insert into public.merchant_notes (merchant_id, notes) values (:'alpha_merchant', 'INTERNAL: renegotiating pricing')
on conflict (merchant_id) do update set notes = excluded.notes;

-- ===========================================================================
\echo '--- ISO users cannot see internal data ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated"}';
select tests.ok(not exists (select 1 from information_schema.columns
                            where table_schema = 'public' and table_name = 'merchants' and column_name = 'notes'),
  'Merchants no longer carry internal notes');
select tests.ok((select count(*) from public.merchant_notes) = 0,
  'Alpha cannot read internal notes, even on its own merchant');
select tests.ok(tests.error_of(format($q$insert into public.merchant_notes (merchant_id, notes) values (%L, 'x')
                                         on conflict do nothing$q$, :'alpha_merchant')) is not null,
  'Alpha cannot write internal notes');
select tests.ok((select count(*) from public.residuals_view) > 0
  and (select count(*) from public.residuals_view where house_net is not null) = 0,
  'House net is blank for ISO users in the API, not just hidden in the UI');
select tests.ok((select count(*) from public.residuals_view where iso_payout is null) = 0,
  'ISO still sees its own payout');
select tests.ok((select count(*) from public.period_summary where house_net_total is not null) = 0,
  'Period summary shows no house totals to ISO users');
select tests.ok((select count(*) from public.period_locks) = 0, 'Alpha cannot see period locks');
select tests.ok(tests.error_of($q$insert into public.period_locks (period) values ('2026-10-01')$q$) is not null,
  'Alpha cannot close a month');
select tests.ok(tests.error_of(format($q$select public.void_import(%L, 'because')$q$, :'nov_import')) is not null,
  'Alpha cannot void imports');
select tests.ok(tests.blocked($q$update public.app_settings set require_staff_mfa = true$q$),
  'Alpha cannot change security settings');
select tests.ok(tests.error_of('select count(*) from public.rate_limit_hits') like '%permission denied%',
  'Rate-limit table is not readable through the API');
select tests.ok(tests.blocked(format($q$delete from public.iso_partners where id = %L$q$, :'alpha_id')),
  'Alpha cannot delete its partner record');
select tests.ok((select count(*) from public.audit_log) = 0 and tests.error_of($q$select public.log_event('sign_in', '{}', auth.uid())$q$) like '%permission denied%', 'Alpha can neither read the audit log nor write its own entries');
rollback;

-- ===========================================================================
\echo '--- Anonymous callers ---'
begin;
set local role anon;
select tests.ok(tests.error_of($q$select public.log_event('sign_in', '{}', null)$q$) like '%permission denied%', 'Anonymous cannot write audit events');
select tests.ok(tests.error_of('select count(*) from public.merchant_notes') like '%permission denied%',
  'Anonymous cannot read internal notes');
select tests.ok(tests.error_of('select public.rate_limit(''x'', 5, 60)') is not null, 'Anonymous cannot call the rate limiter');
rollback;

-- ===========================================================================
\echo '--- Staff editor: least privilege ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select tests.ok((select notes from public.merchant_notes where merchant_id = :'alpha_merchant') like 'INTERNAL%',
  'Staff can read internal notes');
select tests.ok(tests.error_of(format($q$update public.merchant_notes set notes = 'updated by staff' where merchant_id = %L$q$,
  :'alpha_merchant')) is null, 'Staff can edit internal notes');
select tests.ok(tests.error_of(format($q$update public.merchants set dba_name = dba_name || '' , city = 'Austin' where id = %L$q$,
  :'alpha_merchant')) is null, 'Staff can edit merchant details');
select tests.ok(tests.error_of(format($q$update public.merchants set iso_partner_id = %L where id = %L$q$, :'beta_id', :'alpha_merchant'))
  like '%Only the owner%', 'Staff cannot move a merchant to another ISO');
select tests.ok(tests.error_of(format($q$update public.merchants set split_pct_override = 90 where id = %L$q$, :'alpha_merchant'))
  like '%Only the owner%', 'Staff cannot change a merchant''s split');
select tests.ok((select count(*) from public.residuals_view where house_net is null) = 0, 'Staff sees house net');
select tests.ok(tests.error_of(format($q$select public.void_import(%L, 'because')$q$, :'nov_import')) like '%Only the owner%',
  'Staff cannot void imports');
select tests.ok(tests.error_of($q$insert into public.period_locks (period) values ('2026-10-01')$q$) is not null,
  'Staff cannot close a month');
select tests.ok(tests.blocked($q$update public.app_settings set require_staff_mfa = true$q$),
  'Staff cannot change security settings');
select tests.ok(tests.error_of($q$select public.log_event('export', '{}', auth.uid())$q$) like '%permission denied%', 'Staff cannot write their own audit entries');
reset role; set local request.jwt.claims = '';
select tests.ok(tests.error_of($q$select public.log_event('drop_tables', '{}', null)$q$) like '%Unknown audit event%', 'Only known audit events can be logged');
select public.log_event('export', '{"what":"residuals","rows":12}', '00000000-0000-4000-a000-000000000002');
set local role authenticated; set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select tests.ok((select count(*) from public.audit_log where action = 'export'
                  and actor_id = '00000000-0000-4000-a000-000000000002') = 1, 'Exports are written to the audit log');
select tests.ok(public.rate_limit('test', 2, 60) and public.rate_limit('test', 2, 60) and not public.rate_limit('test', 2, 60),
  'Rate limiter allows 2 calls in the window and refuses the 3rd');
rollback;

-- ===========================================================================
\echo '--- Owner: period close ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
insert into public.period_locks (period, note) values ('2026-11-01', 'Paid out');
select tests.ok((select locked_by from public.period_locks where period = '2026-11-01') = '00000000-0000-4000-a000-000000000001',
  'Owner closes November (stamped with the owner)');
select tests.ok(tests.error_of(format($q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
                                         values (%L, 0, 1.23, 'late fix')$q$, :'nov_line')) like '%closed%',
  'Corrections into a closed month are refused');
select tests.ok(tests.error_of($q$select public.import_residuals('late.csv', repeat('d', 64), 'Northline Processing', '2026-11-01',
                                   '[{"row":2,"mid":"LATE-1","amount":1}]')$q$) like '%closed%',
  'Imports into a closed month are refused');
select tests.ok(tests.error_of(format($q$select public.void_import(%L, 'wrong file')$q$, :'nov_import')) like '%closed%',
  'Voiding an import in a closed month is refused');
delete from public.period_locks where period = '2026-11-01';
select tests.ok(tests.error_of(format($q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
                                         values (%L, 0, 1.23, 'late fix')$q$, :'nov_line')) is null,
  'After reopening the month, corrections work again');
select tests.ok((select count(*) from public.audit_log where table_name = 'period_locks') = 2,
  'Closing and reopening a month are both audited');
rollback;

-- ===========================================================================
\echo '--- Owner: void an import ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select count(*) as test_lines from public.residual_lines where import_id = :'test_import' \gset
select tests.ok(tests.error_of(format($q$select public.void_import(%L, '')$q$, :'test_import')) like '%reason%',
  'Voiding needs a reason');
select tests.ok((public.void_import(:'test_import', 'Wrong processor file') ->> 'lines_voided')::int = :test_lines,
  'Owner voids the test import');
select tests.ok((select count(*) from public.residuals_view where import_id = :'test_import') = 0,
  'Voided lines drop out of reports and totals');
select tests.ok((select count(*) from public.residual_lines where import_id = :'test_import') = :test_lines,
  'Voided lines are kept, not deleted');
select tests.ok(tests.error_of(format($q$select public.void_import(%L, 'again')$q$, :'test_import')) like '%already voided%',
  'An import can only be voided once');
create temp table rv as select public.import_residuals('test_2026-12 (fixed).csv', repeat('b', 64), :'test_proc', '2026-12-01',
  format('[{"row":2,"mid":%s,"amount":11.11}]', to_json((select mid from public.merchants where id = :'alpha_merchant')))::jsonb) as res;
select tests.ok((select res->>'status' from rv) = 'ok' and (select (res->>'inserted')::int from rv) = 1,
  'After a void, the same file/month can be imported again without false duplicates');
create temp table rv2 as select public.import_residuals('test_2026-12 (fixed again).csv', repeat('b', 64), :'test_proc', '2026-12-01',
  '[]'::jsonb) as res;
select tests.ok((select res->>'status' from rv2) = 'duplicate_file', 'Duplicate-file protection still applies to the new import');
select tests.ok(tests.error_of(format($q$insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
     select id, 0, 1, 'fix' from public.residual_lines where import_id = %L and voided limit 1$q$, :'test_import')) like '%voided%',
  'Voided lines cannot be corrected');
rollback;

begin;
select tests.ok(tests.error_of(format('update public.residual_lines set voided = true where import_id = %L', :'test_import')) is null
  and tests.error_of(format('update public.residual_lines set voided = false where import_id = %L', :'test_import')) like '%cannot be restored%',
  'A voided line can never be un-voided, even by the database admin');
rollback;

-- ===========================================================================
\echo '--- Owner: reassignment and partners ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select tests.ok(tests.error_of(format($q$update public.merchants set split_pct_override = 42 where id = %L$q$, :'alpha_merchant')) is null,
  'Owner can change a merchant''s split');
select tests.ok(tests.blocked(format($q$delete from public.iso_partners where id = %L$q$, :'beta_id')),
  'Even the owner cannot delete an ISO partner with history');
rollback;

-- ===========================================================================
\echo '--- Two-factor requirement for owner/staff ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}';
select tests.ok(tests.error_of('update public.app_settings set require_staff_mfa = true') like '%two-factor%',
  'Owner cannot require 2FA before setting it up on their own account');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}';
update public.app_settings set require_staff_mfa = true;
select tests.ok((select require_staff_mfa from public.app_settings), 'Owner with 2FA turns the requirement on');

set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal1"}';
select tests.ok(not public.is_staff() and (select count(*) from public.merchants) = 0,
  'Staff signed in without 2FA gets no staff access (enforced in the database)');
select tests.ok(tests.error_of($q$select public.import_residuals('x.csv', repeat('e', 64), 'P', '2026-12-01', '[]')$q$)
  like '%Only staff%', 'Staff without 2FA cannot import');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}';
select tests.ok(public.is_staff() and (select count(*) from public.merchants) > 0, 'Staff with 2FA works normally');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal1"}';
select tests.ok((select count(*) from public.partner_merchants) > 0, 'ISO users are not affected by the staff 2FA rule');
rollback;

-- ===========================================================================
\echo '--- Forced password change ---'
begin;
update public.profiles set must_change_password = true where id = '00000000-0000-4000-a000-000000000002';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select tests.ok(tests.blocked($q$update public.profiles set must_change_password = false
                                 where id = '00000000-0000-4000-a000-000000000002'$q$),
  'Users cannot clear the flag by editing their profile directly');
select public.password_changed();
select tests.ok(not (select must_change_password from public.profiles where id = '00000000-0000-4000-a000-000000000002'),
  'Changing the password clears the flag');
select tests.ok((select count(*) from public.audit_log where action = 'password_changed') = 1, 'Password change is audited');
rollback;

\echo 'Access tightening suite passed'
