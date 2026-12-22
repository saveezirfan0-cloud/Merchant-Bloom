-- State before the backup: one of everything that must survive, half finished on purpose.
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.processors (name, visibility) values ('DrillPay', 'open'), ('SealedPay', 'selective');
select id as dp from public.processors where name = 'DrillPay' \gset
select id as sp from public.processors where name = 'SealedPay' \gset
insert into public.iso_partners (name, code, default_split_pct) values ('Drill Partner', 'DRILL', 40);
select id as part from public.iso_partners where code = 'DRILL' \gset
insert into public.merchants (mid, dba_name, processor, iso_partner_id, status) values ('970001', 'Drill One', 'DrillPay', :'part', 'active');
insert into public.merchants (mid, dba_name, processor, house_approved, status) values ('970009', 'Sealed Shop', 'SealedPay', true, 'active');
select public.import_statement('r1.csv', repeat('1', 64), 'DrillPay', '2035-01-01', '[{"mid":"970001","source_line_id":"X1","amount":100},{"mid":"970001","source_line_id":"X2","amount":50}]', '{}') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'owner';
-- A paid-out month is closed, then one correction is approved and one still waits.
select public.close_payee_period('iso', :'part', '2035-01-01') \g /dev/null
insert into public.period_locks (period, note) values ('2035-01-01', 'Closed');
set local request.jwt.claims = :'staff';
select public.request_correction((select id from public.residual_lines where source_line_id = 'X1'), 90, 'Late notice') as r1 \gset
select public.request_correction((select id from public.residual_lines where source_line_id = 'X2'), 40, 'Second notice') as r2 \gset
set local request.jwt.claims = :'owner';
select public.decide_correction(:r1, true, 'Confirmed'), public.decide_correction(:r2, true, 'Confirmed') \g /dev/null
select public.decide_adjustment((select min(id) from public.line_adjustments), true, 'Reviewed') \g /dev/null
-- A payout run that is held because the payee has no verified documents.
select public.approve_payout_batch((public.build_payout_batch('2035-01-01', 'monthly') ->> 'batch_id')::uuid) \g /dev/null
-- A fixed payment, reversed once by file.
insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from) select program_id, 'iso', :'part', 0.40, '2035-01-01' from public.merchants where mid = '970001';
select public.import_items(:'dp', '[{"item":"Z1","mid":"970001","status":"success","date":"2035-02-02"},{"item":"Z1","mid":"970001","status":"reversed","date":"2035-02-03"}]', 'file') \g /dev/null
-- Access granted on a sealed provider, then locked again.
select public.grant_program_access((select id from public.programs where processor_id = :'sp'), '00000000-0000-4000-a000-000000000002') \g /dev/null
update public.processors set visibility = 'locked' where id = :'sp';
-- A statement pull that is running while the backup is made.
reset role; set local request.jwt.claims = '{}';
update public.connection_routes set route = 'both', api_status = 'confirmed' where program_id = (select program_id from public.merchants where mid = '970001');
insert into public.processor_feeds (program_id, enabled, url, auth, body, paging, period_param, period_format, fields, amount_unit)
select program_id, true, 'https://api.drillpay.example/r', 'bearer', 'json', 'none', 'month', 'YYYY-MM', '{"mid":"mid","amount":"net"}', 'dollars' from public.merchants where mid = '970001';
select public.feed_claim() \g /dev/null
select tests.ok((select string_agg(status, ',' order by id) from public.line_adjustments) = 'approved,pending', 'Before: one approved and one pending adjustment');
commit;
