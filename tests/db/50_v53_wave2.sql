-- =============================================================================
-- V5.3 Wave 2 acceptance: split rules, closed-period adjustments, partner loss
-- carry-forward, file 05 deposits, payee document holds, simulated payouts,
-- TIER pricing cases and the restore manifest.
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned

\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set iso_a '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'

\echo '--- Split rules: ordered steps, preview, over-allocation ---'
select tests.ok((public.compute_split(1000, '[{"seq":1,"pct":40,"basis":"remainder","payee_kind":"iso","payee_id":"a"},
                                              {"seq":2,"pct":25,"basis":"remainder","payee_kind":"referral","payee_id":"b"}]')
                 -> 'allocations') @> '[{"amount":400},{"amount":150}]'
            and (public.compute_split(1000, '[{"seq":1,"pct":40,"basis":"remainder","payee_kind":"iso","payee_id":"a"},
                                               {"seq":2,"pct":25,"basis":"remainder","payee_kind":"referral","payee_id":"b"}]') ->> 'retained')::numeric = 450,
  '40% first, then 25% of the remainder: 400 / 150, house keeps 450');
select tests.ok((public.compute_split(1000, '[{"seq":1,"pct":40,"basis":"remainder","payee_kind":"iso","payee_id":"a"},
                                              {"seq":2,"pct":25,"basis":"original","payee_kind":"referral","payee_id":"b"}]') ->> 'retained')::numeric = 350,
  'Preview with 25% of the original: house keeps 350');

-- ===========================================================================
-- Fixture (operator): designated owner, ISO A, processor Alpha, accounts 001-003,
-- files 01 + 03 for November (backend imports publish immediately).
begin;
set constraints all immediate;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.iso_partners (code, name, default_split_pct) values ('A', 'ISO A (test)', 50);
select id as part_a from public.iso_partners where code = 'A' \gset
update public.profiles set iso_partner_id = :'part_a' where id = '00000000-0000-4000-a000-000000000003';
insert into public.referral_partners (code, name) values ('R1', 'Referral One (test)');
select id as r1 from public.referral_partners where code = 'R1' \gset
insert into public.processors (name, visibility) values ('Alpha', 'open');
select id as alpha from public.processors where name = 'Alpha' \gset
select public.import_accounts('[
  {"processor":"Alpha","mid":"001","location":"East","partner":"A","split_pct":"40","house_approved":"no"},
  {"processor":"Alpha","mid":"002","location":"West","partner":"","split_pct":"","house_approved":"yes"},
  {"processor":"Alpha","mid":"003","location":"North","partner":"","split_pct":"","house_approved":"yes"}]') \g /dev/null
select id as m002 from public.merchants where processor_id = :'alpha' and mid = '002' \gset
select id as m003 from public.merchants where processor_id = :'alpha' and mid = '003' \gset
select public.import_statement('01_original.csv', repeat('1', 64), 'Alpha', '2026-11-01',
  '[{"mid":"001","source_line_id":"A1","amount":100},{"mid":"001","source_line_id":"A2","amount":100},{"mid":"001","source_line_id":"A3","amount":50}]',
  '{"partial":true}') \g /dev/null
select public.import_statement('03_revision.csv', repeat('3', 64), 'Alpha', '2026-11-01',
  '[{"mid":"001","source_line_id":"A1","amount":100},{"mid":"001","source_line_id":"A2","amount":90},{"mid":"001","source_line_id":"A3","amount":50}]',
  '{"partial":true}') \g /dev/null

set local role authenticated;
set local request.jwt.claims = :'owner';
select public.decide_correction((select id from public.correction_requests where status = 'pending' and proposed_amount = 90), true, 'Notice received') \g /dev/null
select tests.ok(public.payee_earnings('iso', :'part_a', '2026-11-01') = 96, 'Fixture: after file 03, A earns $96 for November');

-- ===========================================================================
\echo '--- Split rules posted on published lines; partial month held ---'
insert into public.split_rules (name, merchant_id, effective_from) values ('Referral on 002', :'m002', '2026-12-01');
select id as rule2 from public.split_rules where merchant_id = :'m002' \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) values (:'rule2', 1, 'referral', :'r1', 25, 'original');
select tests.ok(tests.error_of(format($q$insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis)
                                         values (%L, 2, 'referral', %L, 90, 'original')$q$, :'rule2', :'r1')) like '%more than 100%',
  'Over-allocation is blocked without an owner reason');
update public.split_rules set over_allocation_reason = 'Promotional double payout approved' where id = :'rule2';
select tests.ok(tests.error_of(format($q$insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis)
                                         values (%L, 2, 'referral', %L, 90, 'original')$q$, :'rule2', :'r1')) is null,
  'With a recorded owner reason the over-allocation is allowed');
update public.split_rules set over_allocation_reason = null where id = :'rule2';
insert into public.split_rules (name, merchant_id, effective_from) values ('Mid-month rule on 003', :'m003', '2026-12-15');
select id as rule3 from public.split_rules where merchant_id = :'m003' \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) values (:'rule3', 1, 'referral', :'r1', 10, 'original');
reset role;
set local request.jwt.claims = '{}';
select public.import_statement('dec.csv', repeat('d', 64), 'Alpha', '2026-12-01',
  '[{"mid":"002","source_line_id":"C1","amount":1000},{"mid":"003","source_line_id":"C2","amount":500}]', '{"partial":true}') \g /dev/null
set local role authenticated;
set local request.jwt.claims = :'owner';
create temp table al as select public.allocate_period(:'alpha', '2026-12-01') as res;
select tests.ok((select (res->>'lines_allocated')::int from al) = 1 and (select (res->>'partial_month_held')::int from al) = 1,
  'One line is allocated; the line whose rule starts mid-month is held, not prorated');
select tests.ok((select sum(amount) from public.line_allocations where payee_kind = 'referral' and payee_id = :'r1') = 250 + 900,
  'Posted allocations follow the steps in order');
select tests.ok(exists (select 1 from public.statement_exceptions where kind = 'partial_month' and merchant_id = :'m003' and status = 'open'),
  'The partial month appears in the exception queue');
select tests.ok((public.allocate_period(:'alpha', '2026-12-01') ->> 'lines_allocated')::int = 0, 'Allocating again posts nothing twice');

-- ===========================================================================
\echo '--- File 05: deposits close the gap from $5 to zero ---'
set local request.jwt.claims = :'staff';
select public.import_deposits('Alpha', '[{"period":"2026-11-01","reference":"D1","amount":235,"received_on":"2026-12-05"}]', '05_bank.csv') \g /dev/null
select tests.ok((public.reconciliation(:'alpha', '2026-11-01') ->> 'deposit_gap')::numeric = 5
            and (public.reconciliation(:'alpha', '2026-11-01') ->> 'expected')::numeric = 240, 'After D1 the gap is $5 (expected $240)');
select public.import_deposits('Alpha', '[{"period":"2026-11-01","reference":"D2","amount":5,"received_on":"2026-12-06"}]', '05_bank.csv') \g /dev/null
select tests.ok((public.reconciliation(:'alpha', '2026-11-01') ->> 'deposit_gap')::numeric = 0, 'After D2 the gap is zero');
select tests.ok((public.import_deposits('Alpha', '[{"period":"2026-11-01","reference":"D1","amount":235,"received_on":"2026-12-05"}]') ->> 'duplicates')::int = 1
            and (public.reconciliation(:'alpha', '2026-11-01') ->> 'deposited')::numeric = 240, 'Replaying a deposit adds nothing');

-- ===========================================================================
\echo '--- Payee documents hold the $96 payout; owner releases once ---'
set local request.jwt.claims = :'owner';
select tests.ok((public.close_payee_period('iso', :'part_a', '2026-11-01') ->> 'payable')::numeric = 96, 'November statement: A is owed $96');
select (public.build_payout_batch('2026-11-01', 'monthly') ->> 'batch_id') as batch \gset
select id as item from public.payout_items where batch_id = :'batch' \gset
select tests.ok(tests.error_of(format($q$select public.release_payout_item(%s)$q$, :item)) like '%approve%',
  'An unapproved batch cannot be released');
select public.approve_payout_batch(:'batch') \g /dev/null
select tests.ok(tests.error_of(format($q$select public.release_payout_item(%s)$q$, :item)) like '%document hold%',
  'The payee is on document hold until ID, agreement, W-9 and bank proof are verified');
set local request.jwt.claims = :'staff';
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name)
select 'iso', :'part_a', t, t || '.pdf' from unnest(array['id', 'agreement', 'w9', 'bank_proof']) t;
insert into public.payee_bank_accounts (payee_kind, payee_id, bank_name, account_last4) values ('iso', :'part_a', 'Test Bank', '4321');
set local request.jwt.claims = :'owner';
select public.verify_payee_document(id, true, null) from public.payee_documents where payee_id = :'part_a' \g /dev/null
insert into public.payee_bank_accounts (payee_kind, payee_id, bank_name, account_last4) values ('iso', :'part_a', 'Other Bank', '9999');
select tests.ok(tests.error_of(format($q$select public.verify_bank_account(%s, true, 'Called the number on file')$q$,
                (select id from public.payee_bank_accounts where payee_id = :'part_a' and account_last4 = '9999'))) like '%someone other%',
  'Bank details cannot be verified by the person who entered them');
select tests.ok(tests.error_of(format($q$select public.release_payout_item(%s)$q$, :item)) like '%bank%',
  'Unverified bank details keep the hold');
select public.verify_bank_account((select id from public.payee_bank_accounts where payee_id = :'part_a' and account_last4 = '4321'), true,
                                  'Call-back to the phone number on the signed agreement') \g /dev/null
select tests.ok(tests.error_of(format($q$select public.release_payout_item(%s)$q$, :item)) like '%waiting for verification%',
  'A pending bank change still holds the payout');
reset role;
set local request.jwt.claims = '{}';
update public.payee_bank_accounts set status = 'rejected' where payee_id = :'part_a' and account_last4 = '9999';
-- A change to the batch after approval voids the approval.
update public.payout_items set amount = 97 where id = :item;
set local role authenticated;
set local request.jwt.claims = :'owner';
select tests.ok((select status from public.payout_batches where id = :'batch') = 'draft'
            and tests.error_of(format($q$select public.release_payout_item(%s)$q$, :item)) like '%approve%',
  'Changing an item after approval invalidates the approval');
reset role;
set local request.jwt.claims = '{}';
update public.payout_items set amount = 96 where id = :item;
set local role authenticated;
set local request.jwt.claims = :'owner';
select public.approve_payout_batch(:'batch') \g /dev/null
create temp table rel1 as select public.release_payout_item(:item) as res;
create temp table rel2 as select public.release_payout_item(:item) as res;
select tests.ok((select (res->>'simulated')::boolean from rel1) and (select res->>'reference' from rel1) = (select res->>'reference' from rel2)
            and (select (res->>'repeat')::boolean from rel2) and (select count(*) from public.payout_transfers) = 1
            and (select amount from public.payout_transfers) = 96,
  'One simulated $96 release; a retry returns the same reference');
select tests.ok((public.build_payout_batch('2026-11-01', 'weekly') ->> 'already_in_another_run')::int = 1,
  'An overlapping weekly run does not pay A again');
select public.record_transfer_outcome((select res->>'reference' from rel1), 'unknown', 'Bank did not answer') \g /dev/null
select tests.ok((select outcome from public.payout_transfers) = 'pending', 'An unknown outcome stays pending');
select public.record_transfer_outcome((select res->>'reference' from rel1), 'confirmed') \g /dev/null
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.approve_payout_batch(%L)$q$, :'batch')) like '%Only the owner%'
            and tests.error_of(format($q$select public.release_payout_item(%s)$q$, :item)) like '%Only the owner%',
  'Staff cannot approve or release payouts');

-- ===========================================================================
\echo '--- Closed month: $40 paid then revised to $36 becomes a -$4 adjustment ---'
set local request.jwt.claims = :'owner';
insert into public.period_locks (period, note) values ('2026-11-01', 'Paid');
set local request.jwt.claims = :'staff';
select public.request_correction((select id from public.residual_lines where source_line_id = 'A1'), 90, 'Late chargeback notice') as req \gset
set local request.jwt.claims = :'owner';
create temp table adj as select public.decide_correction(:req, true, 'Confirmed with processor') as res;
select tests.ok((select res->>'adjustment_id' from adj) is not null
            and (select current_amount from public.residuals_view where source_line_id = 'A1') = 100,
  'The closed month keeps what was paid (A1 still $100)');
select tests.ok((select partner_delta from public.line_adjustments) = -4 and (select to_period from public.line_adjustments) = '2026-12-01'
            and (select status from public.line_adjustments) = 'pending',
  'A linked -$4 adjustment waits for review in December');
select public.decide_adjustment((select id from public.line_adjustments), true, 'Reviewed') \g /dev/null

\echo '--- Partner loss carried forward and recovered from later earnings ---'
select public.close_payee_period('iso', :'part_a', '2026-12-01') \g /dev/null
select tests.ok((select carried_out from public.payee_periods where payee_id = :'part_a' and period = '2026-12-01') = 4
            and (select payable from public.payee_periods where payee_id = :'part_a' and period = '2026-12-01') = 0,
  'December: -$4 is carried forward, nothing payable');
reset role;
set local request.jwt.claims = '{}';
select public.import_statement('jan.csv', repeat('e', 64), 'Alpha', '2027-01-01', '[{"mid":"001","source_line_id":"J1","amount":50}]',
  '{"partial":true}') \g /dev/null
set local role authenticated;
set local request.jwt.claims = :'owner';
create temp table jan as select public.close_payee_period('iso', :'part_a', '2027-01-01') as res;
select tests.ok((select (res->>'earnings')::numeric from jan) = 20 and (select (res->>'recovered')::numeric from jan) = 4
            and (select (res->>'payable')::numeric from jan) = 16 and (select (res->>'carried_out')::numeric from jan) = 0,
  'January: $20 earned, $4 recovered (min of loss and earnings), $16 payable');
select tests.ok(tests.error_of(format($q$select public.close_payee_period('iso', %L, '2026-12-01')$q$, :'part_a')) like '%already closed%',
  'A closed statement cannot be closed again');
set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.payee_periods) = 3 and (select count(*) from public.payout_transfers) = 0,
  'ISO A reads its own statements but not transfer internals');
rollback;

-- ===========================================================================
\echo '--- TIER pricing ---'
\set bands '[{"upto":1000,"rate":1.20},{"upto":2000,"rate":1.10},{"upto":null,"rate":1.00}]'
select tests.ok(public.tier_cost(2400, :'bands') = 2700, 'Marginal bands: 2,400 units cost 2,700');
select tests.ok(public.tier_cost(0, :'bands') = 0 and public.tier_cost(1000, :'bands') = 1200 and public.tier_cost(1001, :'bands') = 1201.10
            and public.tier_cost(2000, :'bands') = 2300 and public.tier_cost(2001, :'bands') = 2301.00,
  'F02 boundaries: 0, 1200, 1201.10, 2300, 2301.00');
select tests.ok(public.tier_cost_all_volume(2400, :'bands') = 2400 and public.tier_cost_all_volume(1500, :'bands') = 1650,
  'All-volume mode prices every unit at the reached band');
select tests.ok(public.txn_fee(100, 0.50, 0.20, 1) + public.txn_fee(400, 0.50, 0.20, 1) = 3.20,
  'F04: 0.50% + $0.20 with a $1 minimum on 100 and 400 = 1 + 2.20 = 3.20');
select tests.ok(public.allocate_weighted(2700, array[900, 800, 700]) = array[1012.50, 900.00, 787.50]::numeric[],
  'Weighted allocation 900/800/700 -> 1012.50 / 900 / 787.50');
select tests.ok(public.allocate_weighted(100, array[1, 1, 1]) = array[33.34, 33.33, 33.33]::numeric[],
  'Leftover cents go to the largest remainder, totals always add up');

begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.processors (name, visibility) values ('Alpha', 'open');
select id as alpha from public.processors where name = 'Alpha' \gset
set local role authenticated;
set local request.jwt.claims = :'owner';
insert into public.pricing_schedules (name, processor_id, mode, bands, reference_rate) values ('Alpha tiers', :'alpha', 'marginal', :'bands', 1.20);
select id as sched from public.pricing_schedules where name = 'Alpha tiers' \gset
select tests.ok(public.schedule_savings(:'sched', 2400) = '{"actual": 2700.00, "savings": 180.00, "reference": 2880.00}'::jsonb,
  'Owner sees savings: 2,880 reference vs 2,700 actual = 180');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format('select public.schedule_cost(%L, 2400)', :'sched')) like 'Schedule not found%', '[F23] A schedule holding the owner''s real cost does not exist for staff');
select tests.ok(tests.error_of(format($q$select public.schedule_savings(%L, 2400)$q$, :'sched')) is not null
            and tests.error_of('select reference_rate from public.pricing_schedules') like '%permission denied%'
            and (select reference_rate from public.pricing_schedules_view where id = :'sched') is null,
  'Savings and the reference rate are owner-only');
rollback;

-- ===========================================================================
\echo '--- Restore check compares content, not just counts ---'
begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
create temp table m_before as select * from public.data_manifest();
update public.merchants set dba_name = dba_name || ' ' where id = (select id from public.merchants order by mid limit 1);
create temp table m_after as select * from public.data_manifest();
select tests.ok((select row_count from m_before where table_name = 'merchants') = (select row_count from m_after where table_name = 'merchants')
            and (select content_hash from m_before where table_name = 'merchants') <> (select content_hash from m_after where table_name = 'merchants'),
  'Same row count, different content: the manifest catches it');
set local role authenticated;
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of('select * from public.data_manifest()') like '%designated owner%', 'Only the designated owner runs the restore check');
rollback;

\echo 'V5.3 Wave 2 suite passed'
