-- The restored copy: same state, same limits, and running every job again adds nothing.
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
create schema tests;
create function tests.ok(cond boolean, msg text) returns void language plpgsql as $$ begin if cond is not true then raise exception 'FAIL: %', msg; end if; raise notice 'PASS: %', msg; end $$;
create function tests.error_of(stmt text) returns text language plpgsql as $$ begin execute stmt; return null; exception when others then return sqlerrm; end $$;
grant usage on schema tests to authenticated; grant execute on all functions in schema tests to authenticated;
begin;
select id as dp from public.processors where name = 'DrillPay' \gset
select id as part from public.iso_partners where code = 'DRILL' \gset
select id as item from public.payout_items where payee_id = :'part' and period = '2035-01-01' \gset
create temp table mail as select count(*) n from public.outbox_messages;
create temp table paid as select count(*) n from public.payout_transfers;
select tests.ok((select string_agg(status, ',' order by id) from public.line_adjustments) = 'approved,pending' and (select sum(original_amount) from public.residual_lines where source_line_id in ('X1', 'X2')) = 150,
  '[X11] The approved and the pending adjustment, and the original amounts, are back');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select public.release_payout_item(%s)', :item)) like '%document hold%', '[X11] The held payout is still held');
select tests.ok(tests.error_of(format('select public.close_payee_period(''iso'', %L, ''2035-01-01'')', :'part')) like '%already closed%' and (select payable from public.payee_periods where payee_id = :'part' and period = '2035-01-01') = 60,
  '[F12] The closed month keeps its 60 and cannot be closed twice');
select tests.ok((public.build_payout_batch('2035-01-01', 'weekly') ->> 'already_in_another_run')::int = 1, '[F32] A weekly run after the restore does not add the payout again');
select public.import_items(:'dp', '[{"item":"Z1","mid":"970001","status":"success","date":"2035-02-02"},{"item":"Z1","mid":"970001","status":"reversed","date":"2035-02-04"}]', 'api') \g /dev/null
select tests.ok((select count(*) = 2 and sum(amount) = 0 from public.item_payouts where payee_id = :'part'), '[F33] The same reversal by another route after the restore: still one negative payment');
reset role; set local request.jwt.claims = '{}';
create temp table again as select tests.error_of($q$select public.import_statement('r1.csv', repeat('1', 64), 'DrillPay', '2035-01-01', '[{"mid":"970001","source_line_id":"X1","amount":100}]', '{}')$q$) e;
select tests.ok((select count(*) from public.residual_lines where source_line_id in ('X1', 'X2')) = 2, '[F12] The same statement file again adds no line');
select public.run_monitors() \g /dev/null
select tests.ok((select count(*) from public.payout_transfers) = (select n from paid) and not exists (select 1 from public.outbox_messages where status = 'sent')
            and not exists (select 1 from public.outbox_messages where concat(subject, body) like '%Sealed%'), '[X11] The jobs run on the copy without a payment or a sent message');
select public.feed_claim() is null as busy \gset
update public.feed_runs set lease_until = now() - interval '1 second';
select public.feed_claim() is null as waits \gset
select tests.ok(:'busy' and :'waits' and (select count(*) = 1 and min(outcome) = 'failed' from public.feed_runs) and not exists (select 1 from public.residual_imports where source = 'api'), '[X11] A statement pull that was running at the backup saved nothing, is closed, and is not started twice');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(not exists (select 1 from public.processors where name = 'SealedPay') and not exists (select 1 from public.merchants where mid = '970009')
            and not public.has_program_grant((select id from public.programs limit 1)) and not exists (select 1 from public.alerts where concat(title, detail) like '%Sealed%') and not exists (select 1 from public.audit_log where new_data::text like '%SealedPay%'),
  '[N43] The relocked provider stays hidden from staff in records, alerts and the log');
select tests.ok(tests.error_of($q$select public.import_statement('x.csv', repeat('2', 64), 'SealedPay', '2035-02-01', '[]', '{}')$q$) = replace(tests.error_of($q$select public.import_statement('x.csv', repeat('2', 64), 'NoSuchPay', '2035-02-01', '[]', '{}')$q$), 'NoSuchPay', 'SealedPay'),
  '[N22] On the copy the sealed provider answers like one that does not exist');
rollback;
