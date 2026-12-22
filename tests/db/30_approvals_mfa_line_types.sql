-- =============================================================================
-- Owner approvals, MFA for every role, multiple residual lines per MID/month.
-- Runs after 20_access_tightening.sql (reuses its helpers and test users).
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned

select id as alpha_id from public.iso_partners where code = 'ALPHA' \gset
select id as beta_id  from public.iso_partners where code = 'BETA' \gset
select id as alpha_merchant, mid as alpha_mid from public.merchants where iso_partner_id = :'alpha_id' order by mid limit 1 \gset
select l.id as line, l.original_amount as orig from public.residual_lines l
 where l.iso_partner_id = :'alpha_id' and l.period = '2026-10-01' and not l.voided
   and not exists (select 1 from public.residual_corrections c where c.residual_line_id = l.id)
 order by l.mid limit 1 \gset

-- ===========================================================================
\echo '--- Staff propose a correction; nothing changes until the owner approves ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select current_amount as before_amt, iso_payout as before_payout from public.residuals_view where id = :'line' \gset
select public.request_correction(:'line', :orig + 50, 'Processor credit memo CM-2001') as req \gset
select tests.ok((select current_amount from public.residuals_view where id = :'line') = :before_amt
            and (select iso_payout from public.residuals_view where id = :'line') = :before_payout,
  'A staff proposal does not change the current amount or the ISO payout');
select tests.ok((select status from public.correction_requests where id = :req) = 'pending', 'The proposal is pending');
select tests.ok(tests.error_of(format($q$select public.request_correction(%L, 1, 'second')$q$, :'line')) like '%already waiting%',
  'Only one pending proposal per line');
select tests.ok(tests.error_of(format($q$select public.decide_correction(%s, true)$q$, :req)) like '%Only the owner%',
  'Staff cannot approve their own proposal');
select tests.ok(tests.error_of(format($q$select public.request_correction(%L, %s, 'no change')$q$, :'line', :orig)) is not null,
  'A proposal equal to the current amount is refused');
select tests.ok(tests.blocked(format($q$update public.correction_requests set status = 'approved' where id = %s$q$, :req)),
  'Staff cannot mark a request approved through the API');
commit;

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated"}';
select tests.ok((select count(*) from public.correction_requests) = 0, 'ISO partners cannot see pending proposals');
select tests.ok((select current_amount from public.residuals_view where id = :'line') = :orig,
  'Alpha still sees the original amount while the proposal is pending');
rollback;

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select tests.ok(tests.error_of(format($q$select public.decide_correction(%s, false, '')$q$, :req)) like '%reason%',
  'Rejecting needs a reason');
select tests.ok((public.decide_correction(:req, true, 'Checked against CM-2001') ->> 'status') = 'approved', 'Owner approves');
select tests.ok((select current_amount from public.residuals_view where id = :'line') = :orig + 50,
  'After approval the current amount changes');
select tests.ok((select original_amount from public.residual_lines where id = :'line') = :orig,
  'The original amount is still unchanged');
select tests.ok((select c.created_by from public.residual_corrections c join public.correction_requests r on r.correction_id = c.id
                  where r.id = :req) = '00000000-0000-4000-a000-000000000001',
  'The correction is stamped with the approving owner');
select tests.ok((select requested_by from public.correction_requests where id = :req) = '00000000-0000-4000-a000-000000000002',
  'The request keeps who proposed it');
select tests.ok(tests.error_of(format($q$select public.decide_correction(%s, true)$q$, :req)) like '%already approved%',
  'A request can only be decided once');
select tests.ok((select count(*) from public.audit_log where table_name = 'correction_requests' and record_id = :'req') >= 2,
  'Proposal and approval are in the audit log');
commit;

begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select public.request_correction(:'line', :orig + 75, 'Second memo') as req2 \gset
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select tests.ok((public.decide_correction(:req2, false, 'Memo not received yet') ->> 'status') = 'rejected', 'Owner rejects');
select tests.ok((select current_amount from public.residuals_view where id = :'line') = :orig + 50,
  'A rejected proposal changes nothing');
select tests.ok((select decision_note from public.correction_requests where id = :req2) = 'Memo not received yet',
  'The rejection reason is kept');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select public.request_correction(:'line', :orig + 80, 'Third memo') as req3 \gset
select public.cancel_correction_request(:req3);
select tests.ok((select status from public.correction_requests where id = :req3) = 'cancelled', 'Staff can withdraw their own proposal');
rollback;

-- ===========================================================================
\echo '--- Staff propose ISO / split changes; only the owner applies them ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select tests.ok(tests.error_of($q$insert into public.merchants (mid, dba_name, split_pct_override) values ('STAFF-SPLIT-1', 'x', 80)$q$)
  like '%Only the owner%', 'Staff cannot create a merchant with a split override');
select public.request_merchant_change(:'alpha_merchant', false, null, true, 55, 'Partner renegotiated to 55%') as mreq \gset
select tests.ok((select split_pct_override from public.merchants where id = :'alpha_merchant') is distinct from 55,
  'A proposed split does not change the merchant');
select tests.ok(tests.error_of(format($q$select public.decide_merchant_change(%s, true)$q$, :mreq)) like '%Only the owner%',
  'Staff cannot approve a split change');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select public.decide_merchant_change(:mreq, true, 'Agreed by email');
select tests.ok((select split_pct_override from public.merchants where id = :'alpha_merchant') = 55, 'Owner approval applies the split');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select public.request_merchant_change(:'alpha_merchant', true, :'beta_id', false, null, 'Moved to Beta') as mreq2 \gset
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated"}';
select public.decide_merchant_change(:mreq2, false, 'Not agreed');
select tests.ok((select iso_partner_id from public.merchants where id = :'alpha_merchant') = :'alpha_id',
  'A rejected reassignment leaves the merchant with its ISO');
select tests.ok((select count(*) from public.audit_log where table_name = 'merchant_change_requests') >= 4,
  'Merchant change requests are audited');
rollback;

-- ===========================================================================
\echo '--- Two-factor required for every role ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}';
select tests.ok(tests.error_of('update public.app_settings set require_mfa_all = true') like '%two-factor%',
  'Owner without 2FA cannot require it for everyone');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}';
update public.app_settings set require_mfa_all = true;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal1"}';
select tests.ok((select count(*) from public.partner_merchants) = 0 and (select count(*) from public.residuals_view) = 0,
  'ISO partner without 2FA sees nothing (enforced in the database)');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}';
select tests.ok((select count(*) from public.partner_merchants) > 0, 'ISO partner with 2FA sees its merchants');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal1"}';
select tests.ok(not public.is_staff() and (select count(*) from public.merchants) = 0, 'Staff without 2FA sees nothing');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}';
select tests.ok(not public.is_owner(), 'Even the owner needs 2FA once it is required');
rollback;

-- ===========================================================================
\echo '--- Several legitimate lines for one MID in one month ---'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated"}';
select processor as multi_proc from public.merchants where id = :'alpha_merchant' \gset
create temp table m1 as select public.import_residuals('multi_2027-01.csv', repeat('e', 64), :'multi_proc', '2027-01-01',
  format('[{"row":2,"mid":%1$s,"line_type":"Residual","amount":100.00},
           {"row":3,"mid":%1$s,"line_type":"Monthly Fee","amount":-15.00},
           {"row":4,"mid":%1$s,"line_type":"  monthly   fee ","amount":-15.00},
           {"row":5,"mid":%1$s,"line_type":"Adjustment","amount":7.50}]', to_json(:'alpha_mid'::text))::jsonb) as res;
select tests.ok((select (res->>'inserted')::int from m1) = 4 and (select (res->>'duplicates')::int from m1) = 0,
  'Two identical legitimate rows in one file are both kept (grouped counts, no silent dedupe)');
select tests.ok((select count(*) from public.residuals_view where mid = :'alpha_mid' and period = '2027-01-01') = 4
            and (select sum(current_amount) from public.residuals_view where mid = :'alpha_mid' and period = '2027-01-01') = 77.50,
  'All four lines count toward the month total');
create temp table m2 as select public.import_residuals('multi_2027-01_reexport.csv', repeat('f', 64), :'multi_proc', '2027-01-01',
  format('[{"row":2,"mid":%1$s,"line_type":"MONTHLY FEE","amount":-15},
           {"row":3,"mid":%1$s,"line_type":"residual","amount":100},
           {"row":4,"mid":%1$s,"line_type":"adjustment","amount":7.5},
           {"row":5,"mid":%1$s,"line_type":"Monthly fee","amount":-15}]', to_json(:'alpha_mid'::text))::jsonb) as res;
select tests.ok((select (res->>'inserted')::int from m2) = 0 and (select (res->>'duplicates')::int from m2) = 4,
  'A re-exported copy with different formatting and order adds nothing');
create temp table m3 as select public.import_residuals('multi_2027-01_short.csv', repeat('0', 64), :'multi_proc', '2027-01-01',
  format('[{"row":2,"mid":%1$s,"line_type":"Monthly Fee","amount":-15}]', to_json(:'alpha_mid'::text))::jsonb) as res;
select tests.ok((select (res->>'missing_rows')::int from m3) = 3
            and (select count(*) from public.statement_exceptions where kind = 'missing_row' and mid = :'alpha_mid' and period = '2027-01-01' and status = 'open') = 3,
  'A full file without the residual, the adjustment and one of the fees flags all three missing rows');
select tests.ok(tests.error_of(format($q$update public.residual_lines set line_type = 'other' where mid = %L and period = '2027-01-01'$q$,
  :'alpha_mid')) is not null, 'A line type cannot be changed after import');
rollback;

\echo 'Approvals, MFA and line-type suite passed'
