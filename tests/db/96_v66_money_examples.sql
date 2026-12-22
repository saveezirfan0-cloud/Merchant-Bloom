-- V6.6.1 money examples with the brief's own numbers. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set isob '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\pset tuples_only on
begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.processors (name, visibility) values ('G66 Card', 'open') returning id as proc \gset
select id as prog from public.programs where processor_id = :'proc' \gset
insert into public.iso_partners (code, name, default_split_pct) values ('G66', 'G66 Partner', 40) returning id as iso \gset
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, live_since, status) values ('G1', 'G66 One', :'prog', :'iso', '2033-01-01', 'active');
create function pg_temp.st(p_sha text, p_period date, p_lines jsonb) returns jsonb language sql as $$ select public.import_statement(p_sha || '.csv', md5(p_sha) || md5(p_sha), 'G66 Card', p_period, p_lines, '{"partial":true}') $$;

\echo --- Closed month and a late correction [U65-05] ---
select pg_temp.st('g1', '2033-01-01', '[{"mid":"G1","source_line_id":"g1","amount":240}]') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(public.close_payee_period('iso', :'iso', '2033-01-01') @> '{"payable":96}', 'Month one: 40% of $240 is $96');
insert into public.period_locks (period, note) values ('2033-01-01', 'Closed');
select id as line from public.residual_lines where source_line_id = 'g1' \gset
select tests.ok(tests.error_of(format('update public.residual_lines set original_amount = 230 where id = %L', :'line')) is not null and tests.error_of(format('update public.payee_periods set payable = 92 where payee_id = %L', :'iso')) is not null, 'Nobody can overwrite the closed line or the closed statement');
reset role; set local request.jwt.claims = '';
select tests.ok(tests.error_of($$select pg_temp.st('g1b', '2033-01-01', '[{"mid":"G1","source_line_id":"g1","amount":230}]')$$) is not null, 'The changed statement cannot be imported into the closed month');
set local role authenticated; set local request.jwt.claims = :'staff';
select public.request_correction(:'line', 230, 'Late processor correction') as req \gset
set local request.jwt.claims = :'owner';
select public.decide_correction(:req, true, 'Checked with the processor') ->> 'adjustment_id' as adj \gset
select tests.ok((select amount_delta = -10 and partner_delta = -4 and status = 'pending' and from_period = '2033-01-01' and to_period = '2033-02-01' and reason = 'Late processor correction' from public.line_adjustments where id = :adj), 'The -$10 waits as -$4 for the partner in the next open month');
select public.decide_adjustment(:adj, true, 'Reviewed') \g /dev/null
select tests.ok(tests.error_of(format('select public.decide_adjustment(%s, true, %L)', :adj, 'Again')) is not null, 'The adjustment is decided once');
reset role; set local request.jwt.claims = '';
select pg_temp.st('g2', '2033-02-01', '[{"mid":"G1","source_line_id":"g2","amount":85}]') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(public.close_payee_period('iso', :'iso', '2033-02-01') @> '{"payable":30}', 'Month two: $34 less the $4 once is $30');
select tests.ok((select payable from public.payee_periods where payee_id = :'iso' and period = '2033-01-01') = 96 and (select current_amount from public.residuals_view where id = :'line') = 240, 'Month one still shows $240 and $96');

\echo --- One payment for one approval [U65-03] ---
set local role authenticated; set local request.jwt.claims = :'staff';
insert into public.payee_bank_accounts (payee_kind, payee_id, bank_name, account_last4) values ('iso', :'iso', 'Test Bank', '1234') returning id as bank \gset
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name) select 'iso', :'iso', t, t || '.pdf' from unnest(array['id', 'agreement', 'w9', 'bank_proof']) t;
set local request.jwt.claims = :'owner';
select public.verify_bank_account(:bank, true, 'Called the number on file') \g /dev/null
select public.verify_payee_document(id, true, null) from public.payee_documents where payee_id = :'iso' \g /dev/null
select tests.ok(public.payee_hold_reasons('iso', :'iso') = '{}', 'The payee is cleared');
select public.build_payout_batch('2033-02-01', 'monthly') \g /dev/null
select id as item, batch_id as batch from public.payout_items where payee_id = :'iso' and period = '2033-02-01' \gset
select tests.ok((select amount from public.payout_items where id = :item) = 30, 'The run holds the $30');
select tests.ok(tests.error_of(format('select public.release_payout_item(%s)', :item)) like '%never approved%', 'Nothing is released before approval');
select public.approve_payout_batch(:'batch') \g /dev/null
savepoint approved;
reset role; set local request.jwt.claims = '';
update public.payout_items set amount = 31 where id = :item;
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select public.release_payout_item(%s)', :item)) like '%changed after approval%' and (select count(*) from public.payout_transfers where item_id = :item) = 0, '$31 after approving $30: the approval is void and nothing is released');
rollback to approved;
set local role authenticated; set local request.jwt.claims = :'owner';
select public.release_payout_item(:item) as one \gset
select public.release_payout_item(:item) as two \gset
select tests.ok((:'one'::jsonb ->> 'repeat') = 'false' and (:'two'::jsonb ->> 'repeat') = 'true' and :'one'::jsonb ->> 'reference' = :'two'::jsonb ->> 'reference' and (select count(*) = 1 and sum(amount) = 30 from public.payout_transfers where item_id = :item), 'Submitting twice gives one $30 payment with one reference');
select public.build_payout_batch('2033-02-01', 'weekly') \g /dev/null
select tests.ok((select count(*) from public.payout_items where payee_id = :'iso' and period = '2033-02-01' and status <> 'removed') = 1, 'A second run does not pay the month again');
set local request.jwt.claims = :'isob';
select tests.ok((select count(*) from public.payout_items where payee_id = :'iso') = 0 and (select count(*) from public.payout_transfers) = 0, 'Another ISO sees none of it');
rollback;
