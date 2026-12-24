-- Money fixes from the December audit. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000099","role":"authenticated","aal":"aal2"}'
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values ('00000000-0000-4000-a000-000000000099', 'admin99@example.com', '{"role":"owner","full_name":"Bo Admin"}');
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.processors (name, visibility) values ('F99 Pay', 'open') returning id as proc \gset
select id as prog from public.programs where processor_id = :'proc' \gset
insert into public.iso_partners (code, name, default_split_pct) values ('F9A', 'F99 A', 40) returning id as a \gset
insert into public.iso_partners (code, name, default_split_pct) values ('F9B', 'F99 B', 30) returning id as b \gset
insert into public.referral_partners (code, name) values ('F9R', 'F99 Ref') returning id as ref \gset
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status) select m, 'F99 ' || m, :'prog', i::uuid, 'pending' from (values ('M1', :'a'), ('M2', :'a'), ('M3', :'b')) x(m, i);
select id as m1 from public.merchants where mid = 'M1' and program_id = :'prog' \gset
select id as m2 from public.merchants where mid = 'M2' and program_id = :'prog' \gset
select id as m3 from public.merchants where mid = 'M3' and program_id = :'prog' \gset
-- M1 pays 40% to the ISO partner, then 25% of the rest to a referrer.
insert into public.split_rules (name, merchant_id, effective_from) values ('F99 rule', :'m1', '2040-01-01') returning id as rule \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) values (:'rule', 1, 'iso', :'a', 40, 'original'), (:'rule', 2, 'referral', :'ref', 25, 'remainder');
create function pg_temp.as_(p text) returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', p, true); if p <> '' then perform set_config('role', 'authenticated', true); end if; end $$;
create function pg_temp.st(p_name text, p_period date, p_lines jsonb, p_meta jsonb default '{"partial":true}', p_proc text default 'F99 Pay') returns jsonb language sql as $$
  select public.import_statement(p_name || '.csv', md5(p_name) || md5(p_name), p_proc, p_period, p_lines, p_meta) $$;
create function pg_temp.line(p_sid text, p_period date) returns uuid language sql security definer as $$ select id from public.residual_lines where source_line_id = p_sid and period = p_period and not voided $$;
create function pg_temp.fix(p_sid text, p_period date, p_amount numeric) returns jsonb language plpgsql as $$
begin return public.decide_correction(public.request_correction(pg_temp.line(p_sid, p_period), p_amount, 'Late correction'), true, 'Checked'); end $$;
create function pg_temp.paid(p_kind text, p_payee uuid, p_period date) returns numeric language sql as $$ select public.payee_earnings(p_kind, p_payee, p_period) $$;

\echo --- A correction reaches every payee of a split line [H1] ---
select pg_temp.as_('');
select pg_temp.st('h1', '2040-01-01', '[{"mid":"M1","source_line_id":"a","amount":1000}]') \g /dev/null
select pg_temp.as_(:'owner');
select public.allocate_period(:'proc', '2040-01-01') \g /dev/null
select tests.ok(pg_temp.paid('iso', :'a', '2040-01-01') = 400 and pg_temp.paid('referral', :'ref', '2040-01-01') = 150, '$1,000 pays 400 and 150');
select pg_temp.fix('a', '2040-01-01', 100) \g /dev/null
select tests.ok(pg_temp.paid('iso', :'a', '2040-01-01') = 40 and pg_temp.paid('referral', :'ref', '2040-01-01') = 15, 'Corrected to $100: 40 and 15');
select tests.ok((select array_agg(amount order by id) from public.line_allocations where residual_line_id = pg_temp.line('a', '2040-01-01')) = '{400,150,-360,-135}', 'The first shares stay on record and the difference is posted next to them');
select tests.ok((select gross = 100 and partner_shares = 55 and retained = 45 from public.owner_profit('2040-01-01', '2040-01-31')), 'Owner profit follows: 100, 55, 45');
select tests.ok((public.allocate_period(:'proc', '2040-01-01') ->> 'lines_allocated')::int = 0, 'Applying the rules again adds nothing');

\echo --- A closed statement is settled in the next one, once [H2] ---
select pg_temp.as_('');
select pg_temp.st('h2', '2040-01-01', '[{"mid":"M3","source_line_id":"b","amount":1000}]') \g /dev/null
select pg_temp.as_(:'owner');
select tests.ok(public.close_payee_period('iso', :'b', '2040-01-01') @> '{"payable":300}', 'January: 300 paid');
select pg_temp.fix('b', '2040-01-01', 500) \g /dev/null
select pg_temp.as_('');
select pg_temp.st('h2b', '2040-02-01', '[{"mid":"M3","source_line_id":"b","amount":1000}]') \g /dev/null
select pg_temp.as_(:'owner');
select tests.ok(public.close_payee_period('iso', :'b', '2040-02-01') @> '{"earnings":300,"true_up":-150,"payable":150,"true_ups":[{"period":"2040-01-01","amount":-150}]}', 'February: 300 earned, 150 of January taken back on its own line');
select tests.ok(public.close_payee_period('iso', :'b', '2040-03-01') @> '{"earnings":0,"true_up":0,"payable":0,"carried_out":0}', 'March: nothing is taken twice');
select public.void_import((select import_id from public.residual_lines where id = pg_temp.line('b', '2040-02-01')), 'Wrong file') \g /dev/null
select tests.ok(public.close_payee_period('iso', :'b', '2040-04-01') @> '{"true_up":-300,"payable":0,"carried_out":300}', 'A file voided after the close becomes a loss to recover');
select tests.ok((select sum(payable) from public.payee_periods where payee_id = :'b') = 450 and (select earnings from public.payee_periods where payee_id = :'b' and period = '2040-01-01') = 300, 'Closed statements themselves never change');

\echo --- Months close in order [H3] ---
select pg_temp.as_('');
select pg_temp.st('h3a', '2040-05-01', '[{"mid":"M3","source_line_id":"c","amount":1000}]'), pg_temp.st('h3b', '2040-06-01', '[{"mid":"M3","source_line_id":"c","amount":2000}]') \g /dev/null
select pg_temp.as_(:'owner');
select tests.ok(tests.error_of(format('select public.close_payee_period(''iso'', %L, ''2040-06-01'')', :'b')) like 'Close May 2040 first%', 'June waits while May has unpaid earnings');
select tests.ok(public.close_payee_period('iso', :'b', '2040-05-01') @> '{"recovered":300,"payable":0}' and public.close_payee_period('iso', :'b', '2040-06-01') @> '{"payable":600}', 'In order both are paid');
select tests.ok(tests.error_of(format('select public.close_payee_period(''iso'', %L, ''2040-07-01'')', :'a')) like 'Close Jan 2040 first%', 'The same for a partner with no statement yet');
savepoint opening;
select public.set_opening_balance('iso', :'a', '2040-07-01', 0);
select tests.ok(public.close_payee_period('iso', :'a', '2040-07-01') @> '{"true_up":0,"payable":0}', 'An opening balance, even zero, marks earlier months as settled elsewhere');
rollback to opening;

\echo --- Late corrections of a closed month [H4, H5] ---
select pg_temp.as_('');
select pg_temp.st('h4', '2041-01-01', '[{"mid":"M2","source_line_id":"d","amount":240},{"mid":"M1","source_line_id":"e","amount":1000}]') \g /dev/null
select pg_temp.as_(:'owner');
select public.allocate_period(:'proc', '2041-01-01') \g /dev/null
insert into public.period_locks (period, note) values ('2041-01-01', 'Closed');
select pg_temp.fix('d', '2041-01-01', 230) \g /dev/null
select tests.ok(tests.error_of($$select pg_temp.fix('d', '2041-01-01', 220)$$) like '%waiting for a decision%', 'A second correction waits for the first adjustment');
select public.decide_adjustment(id, true, 'Reviewed') from public.line_adjustments where status = 'pending' and from_period = '2041-01-01' \g /dev/null
select tests.ok(tests.error_of($$select pg_temp.fix('d', '2041-01-01', 230)$$) like '%same as the current%', 'The same amount again is refused');
select pg_temp.fix('d', '2041-01-01', 220) \g /dev/null
select public.decide_adjustment(id, true, 'Reviewed') from public.line_adjustments where status = 'pending' and from_period = '2041-01-01' \g /dev/null
select tests.ok((select sum(amount_delta) = -20 and sum(partner_delta) = -8 from public.line_adjustments where residual_line_id = pg_temp.line('d', '2041-01-01')), '240 to 230 to 220 is -20 in all, -8 for the partner');
delete from public.period_locks where period = '2041-01-01';
select tests.ok(pg_temp.fix('d', '2041-01-01', 200) ->> 'adjustment_id' is not null, 'Reopened month: the line keeps its month and the change goes to the next one');
select public.decide_adjustment(id, true, 'Reviewed') from public.line_adjustments where status = 'pending' and from_period = '2041-01-01' \g /dev/null
select tests.ok((select sum(gross) from public.owner_profit('2041-01-01', '2041-02-28')) = 1200, 'Nothing is counted twice after reopening: 200 + 1,000');
insert into public.period_locks (period, note) values ('2041-01-01', 'Closed');
select pg_temp.fix('e', '2041-01-01', 500) \g /dev/null
insert into public.period_locks (period, note) values ('2041-02-01', 'Closed while it waited');
select public.decide_adjustment(id, true, 'Reviewed') from public.line_adjustments where status = 'pending' and from_period = '2041-01-01' \g /dev/null
select tests.ok(pg_temp.paid('iso', :'a', '2041-03-01') = -200 and pg_temp.paid('referral', :'ref', '2041-03-01') = -75, '$1,000 to $500 under the rule: -200 for the partner and -75 for the referrer, in the next open month');
select tests.ok(pg_temp.paid('iso', :'a', '2041-01-01') = 496 and pg_temp.paid('referral', :'ref', '2041-01-01') = 150 and (select partner_shares from public.owner_profit('2041-03-01', '2041-03-31')) = -275, 'The closed month is untouched and owner profit carries both');

\echo --- Closed and published lines keep their split [H7, H8] ---
select tests.ok(tests.error_of(format('select public.allocate_period(%L, ''2041-01-01'')', :'proc')) like '%is closed%', 'Rules cannot be applied to a closed month');
select pg_temp.as_('');
insert into public.merchants (mid, dba_name, program_id, status, house_approved) values ('M5', 'F99 House', :'prog', 'pending', true) returning id as m5 \gset
select pg_temp.st('h7', '2041-04-01', '[{"mid":"M5","source_line_id":"f","amount":1000}]') \g /dev/null
select pg_temp.as_(:'staff');
select pg_temp.st('h7b', '2041-04-01', '[{"mid":"M5","source_line_id":"f2","amount":100}]') \g /dev/null
select pg_temp.as_(:'owner');
update public.merchants set iso_partner_id = :'b' where id = :'m5';
select tests.ok((select iso_payout = 0 and iso_partner_id is null from public.residuals_view where id = pg_temp.line('f', '2041-04-01')), 'A partner set later does not take a share of a published house line');
select tests.ok((select iso_payout = 30 from public.residuals_view where id = pg_temp.line('f2', '2041-04-01')), 'A line that is not published yet does follow the new partner');

\echo --- A refused transfer can be sent again [H6] ---
select pg_temp.as_('');
alter table public.payee_documents disable trigger user; alter table public.payee_bank_accounts disable trigger user;
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name, status) select 'iso', :'b', t, 'f', 'verified' from unnest(array['id', 'agreement', 'w9', 'bank_proof']) t;
insert into public.payee_bank_accounts (payee_kind, payee_id, bank_name, account_last4, status) values ('iso', :'b', 'T', '1234', 'verified');
alter table public.payee_documents enable trigger user; alter table public.payee_bank_accounts enable trigger user;
select pg_temp.as_(:'owner');
select (public.build_payout_batch('2040-06-01') ->> 'batch_id')::uuid as batch \gset
select public.approve_payout_batch(:'batch') \g /dev/null
select id as item from public.payout_items where batch_id = :'batch' and payee_id = :'b' \gset
select public.release_payout_item(:item) ->> 'reference' as ref1 \gset
select public.record_transfer_outcome(:'ref1', 'unknown') \g /dev/null
select tests.ok(public.release_payout_item(:item) @> jsonb_build_object('reference', :'ref1', 'repeat', true), 'No second payment while the first is not confirmed as failed');
select public.record_transfer_outcome(:'ref1', 'failed', 'Account closed') \g /dev/null
select public.release_payout_item(:item) as again \gset
select tests.ok(not (:'again'::jsonb ->> 'repeat')::boolean and :'again'::jsonb ->> 'reference' = :'ref1' || '-2', 'After a confirmed failure one new transfer, with a new reference');
select tests.ok(public.release_payout_item(:item) @> jsonb_build_object('reference', :'ref1' || '-2', 'repeat', true) and (select count(*) from public.payout_transfers where item_id = :item) = 2, 'Clicking again returns the same one');
select public.record_transfer_outcome(:'ref1' || '-2', 'confirmed') \g /dev/null
select tests.ok((public.release_payout_item(:item) ->> 'repeat')::boolean and (select sum(amount) from public.payout_transfers where item_id = :item and outcome = 'confirmed') = 600, 'Paid once');

\echo --- New York dates [M7] ---
select pg_temp.as_('');
update public.payout_transfers set released_at = '2043-01-01 02:00+00' where reference = :'ref1' || '-2';
select pg_temp.as_(:'owner');
select tests.ok((public.cpa_summary('2042-01-01', '2042-12-31') ->> 'paid')::numeric = 600 and (public.cpa_summary('2043-01-01', '2043-12-31') ->> 'paid')::numeric = 0
            and (public.money_summary('2042-12-01', '2042-12-31') ->> 'paid')::numeric = 600 and exists (select 1 from public.owner_cash_days('2042-12-31', '2042-12-31') where paid_out = 600)
            and exists (select 1 from public.cpa_export('2042-12-31', '2042-12-31') where amount = -600), '9 pm on 31 December in New York belongs to the old year everywhere');

\echo --- Two programs on one processor [H9] ---
select pg_temp.as_('');
insert into public.programs (processor_id, name, owner_only) values (:'proc', 'F99 Second', false) returning id as prog2 \gset
insert into public.programs (processor_id, name, owner_only) values (:'proc', 'F99 Private', true) returning id as prog3 \gset
insert into public.merchants (mid, dba_name, program_id, status, iso_partner_id) values ('M3', 'F99 M3 second', :'prog2', 'pending', :'b'), ('M8', 'F99 M8 second', :'prog2', 'pending', :'b');
insert into public.merchants (mid, dba_name, program_id, status, iso_partner_id) values ('P1', 'F99 Private one', :'prog3', 'pending', :'b') returning id as p1 \gset
select pg_temp.as_(:'staff');
create temp table two as select
  pg_temp.st('p1', '2041-05-01', '[{"mid":"M3","source_line_id":"1","amount":100},{"mid":"M1","amount":50}]', jsonb_build_object('program_id', :'prog')) r1,
  pg_temp.st('p2', '2041-05-01', '[{"mid":"M3","source_line_id":"1","amount":100},{"mid":"M8","source_line_id":"2","amount":70}]', jsonb_build_object('program_id', :'prog2')) r2;
select tests.ok((select r1 @> '{"inserted":2,"held":0,"errors":0}' and r2 @> '{"inserted":2,"held":0,"errors":0,"duplicates":0,"revisions":0,"missing_rows":0}' from two), 'The same MID, line ID and amount in two programs are two lines, and neither file flags the other');
select tests.ok((select sum(original_amount) from public.residuals_view where processor_id = :'proc' and period = '2041-05-01') = 320, 'Both programs are counted: 320');
select tests.ok((public.reconciliation(:'proc', '2041-05-01') ->> 'statement')::numeric = 320, 'and both statement totals');

\echo --- Private accounts stay private [scope 1 and 2] ---
create temp table pr as select pg_temp.st('q1', '2041-06-01', '[{"mid":"P1","source_line_id":"1","amount":70},{"mid":"M3","source_line_id":"2","amount":10}]', jsonb_build_object('partial', true, 'program_id', :'prog')) r;
select tests.ok((select r @> '{"inserted":2,"held":1,"held_amount":70}' from pr) and exists (select 1 from public.statement_exceptions where mid = 'P1' and kind = 'unknown_account' and merchant_id is null and status = 'open'), 'A MID of another, private program is held as an ordinary unknown account');
select tests.ok(not exists (select 1 from public.alerts where kind = 'private_account'), 'Staff see no sign of why');
select pg_temp.st('q1b', '2041-07-01', '[{"mid":"P1","source_line_id":"1","amount":70}]') \g /dev/null
select tests.ok((select count(*) from public.statement_exceptions where mid = 'P1' and kind = 'unknown_account') = 2, 'The same when no program was chosen');
select pg_temp.as_(:'admin2');
select tests.ok(not exists (select 1 from public.alerts where kind = 'private_account'), 'A second administrator is not told either');
select pg_temp.as_(:'owner');
select tests.ok((select count(*) from public.alerts where kind = 'private_account' and detail like '%P1%') = 2, 'The designated owner is told which account it is');
select tests.ok(public.resolve_exception((select id from public.statement_exceptions where mid = 'P1' and period = '2041-06-01'), 'link', 'Private account', :'p1') ->> 'status' = 'resolved', 'and can link the row to it');
update public.merchants set restricted = true where id = :'m2';
select pg_temp.as_(:'staff');
select pg_temp.st('q2', '2041-08-01', '[{"mid":"M2","source_line_id":"9","amount":44}]', jsonb_build_object('partial', true, 'program_id', :'prog')) as r \gset
select tests.ok(:'r'::jsonb @> '{"held":1,"held_amount":44}' and exists (select 1 from public.statement_exceptions where mid = 'M2' and kind = 'unknown_account'), 'A restricted account is held the same way');
insert into public.merchants (mid, dba_name, processor) values ('M2', 'Try', 'F99 Pay');
select tests.ok(not exists (select 1 from public.merchants where mid = 'M2' and dba_name = 'Try') and tests.error_of($$insert into public.merchants (mid, dba_name, processor) values ('M2', 'Try', 'F99 Pay')$$) is null, 'Adding a private MID saves nothing and gives no database error');
select tests.ok(public.register_account(jsonb_build_object('mid', 'M2', 'dba_name', 'Try again', 'program_id', :'prog', 'issuance_ref', 'letter 1')) is null, 'Registering it is held for the owner');
select pg_temp.as_(:'admin2');
select tests.ok(public.import_accounts('[{"row":2,"processor":"F99 Pay","mid":"M2","dba_name":"X","split_pct":"5"}]') @> '{"created":0,"updated":0}', 'An account file from a second administrator cannot change it');
select pg_temp.as_(:'owner');
select tests.ok(exists (select 1 from public.alerts where kind = 'private_account' and title like 'Someone tried%' and detail like 'staff.demo%M2%'), 'The designated owner is told who tried');
select tests.ok((select split_pct_override is null from public.merchants where id = :'m2'), 'The private account is unchanged');
-- The owner imports a file with a public and a private account.
select pg_temp.st('q3', '2041-09-01', '[{"mid":"M2","source_line_id":"1","amount":1000},{"mid":"M3","source_line_id":"2","amount":100}]', jsonb_build_object('program_id', :'prog', 'original', 'mid,amount')) as r \gset
select public.publish_period(:'proc', '2041-09-01') \g /dev/null
select public.void_import(import_id, 'Not needed') from public.residual_lines where period = '2041-08-01' and mid = 'M2' \g /dev/null
select tests.ok(:'r'::jsonb @> '{"inserted":2,"control_total":1100}' and public.reconciliation(:'proc', '2041-09-01') @> '{"expected":1100,"statement":1100,"excludes_private":false}', 'The designated owner sees all of it');
select pg_temp.as_(:'staff');
select tests.ok((select total_rows = 1 and inserted_rows = 1 and inserted_amount = 100 and control_total = 100 and public.import_issues(id) = '[]' from public.residual_imports where file_name = 'q3.csv') and (select count(*) from public.import_private_parts) = 0
            and not exists (select 1 from public.residual_import_files f join public.residual_imports i on i.id = f.import_id where i.file_name = 'q3.csv'), 'Staff see the file without the private row, and cannot open the original');
select tests.ok(public.reconciliation(:'proc', '2041-09-01') @> '{"expected":100,"statement":100,"statement_gap":0,"excludes_private":true}', 'Reconciliation leaves it out and says so');

\echo --- Totals do not reveal a private account, the partner is paid in full [DB audit M1] ---
select tests.ok(public.payee_earnings('iso', :'a', '2041-09-01') = 0 and (public.money_summary('2041-09-01', '2041-09-30') ->> 'expected')::numeric = 100 and (public.money_summary('2041-09-01', '2041-09-30') ->> 'excludes_private')::boolean, 'Staff totals leave it out');
select pg_temp.as_(:'admin2');
select tests.ok(public.payee_earnings('iso', :'a', '2041-09-01') = 0 and not exists (select 1 from public.payee_statement('iso', :'a', '2041-09-01')), 'So do the second administrator''s');
select public.set_opening_balance('iso', :'a', '2041-09-01', 0);
select tests.ok(public.close_payee_period('iso', :'a', '2041-09-01') @> '{"earnings":400,"payable":400}', 'The second administrator closes the statement and the partner still gets the full 400');
select pg_temp.as_('');
insert into auth.users (id, email, raw_app_meta_data) values ('00000000-0000-4000-a000-000000000098', 'f99iso@example.com', '{"role":"iso","full_name":"F Partner"}');
update public.profiles set role = 'iso', iso_partner_id = :'a' where id = '00000000-0000-4000-a000-000000000098';
select pg_temp.as_('{"sub":"00000000-0000-4000-a000-000000000098","role":"authenticated","aal":"aal2"}');
select tests.ok(public.payee_earnings('iso', :'a', '2041-09-01') = 400 and (select sum(amount) from public.payee_statement('iso', :'a', '2041-09-01')) = 400, 'The partner''s own statement adds up to the full total [M1]');
select tests.ok(public.payee_earnings('iso', :'b', '2041-09-01') is null and not exists (select 1 from public.payee_statement('iso', :'b', '2041-09-01')), 'and shows nothing of another partner');

select pg_temp.as_('');
savepoint modules;
update public.module_grants set revoked_at = now() where profile_id = '00000000-0000-4000-a000-000000000002' and module = 'money' and revoked_at is null;
select pg_temp.as_(:'staff');
select tests.ok(public.payee_earnings('iso', :'b', '2040-06-01') is null and (select sum(amount) from public.payee_statement('iso', :'b', '2040-06-01')) = 600, 'Staff with residuals but not money still see the lines of a statement');
select pg_temp.as_('');
update public.module_grants set revoked_at = now() where profile_id = '00000000-0000-4000-a000-000000000002' and module = 'residuals' and revoked_at is null;
select pg_temp.as_(:'staff');
select tests.ok(not exists (select 1 from public.payee_statement('iso', :'b', '2040-06-01')), 'and without residuals nothing');
select pg_temp.as_('');
rollback to modules;
\echo --- Files: dropped rows, parts, line IDs, wrong month [M4, M5, L1, L2] ---
select pg_temp.as_(:'staff');
select pg_temp.st('f1', '2042-01-01', '[{"mid":"M3","source_line_id":"1","amount":100},{"mid":"M3","source_line_id":"2","amount":50},{"mid":"M5","amount":20}]', jsonb_build_object('program_id', :'prog')) \g /dev/null
select pg_temp.st('f2', '2042-01-01', '[{"mid":"M3","source_line_id":"1","amount":100}]', '{"partial":true}') as r \gset
select tests.ok(:'r'::jsonb @> '{"missing_rows":0,"duplicates":1}', 'A partial file flags nothing');
select pg_temp.st('f3', '2042-01-01', '[{"mid":"M3","source_line_id":"1","amount":100.00}]', jsonb_build_object('program_id', :'prog')) as r \gset
select tests.ok(:'r'::jsonb @> '{"missing_rows":2}' and (select array_agg(amount order by amount) from public.statement_exceptions where kind = 'missing_row' and period = '2042-01-01' and processor_id = :'proc') = '{20,50}', 'A full file without a line ID and without a whole account flags both');
select pg_temp.st('f4', '2042-02-01', '[{"mid":"M3","source_line_id":"1","amount":1000}]'), pg_temp.st('f5', '2042-02-01', '[{"mid":"M3","source_line_id":"2","amount":200}]') \g /dev/null
select tests.ok((public.reconciliation(:'proc', '2042-02-01') ->> 'statement')::numeric = 1200, 'Two partial files make one statement of 1,200');
select pg_temp.st('f6', '2042-02-01', '[{"mid":"M3","source_line_id":"2","amount":200.0},{"mid":"M3","source_line_id":"3","amount":5}]') \g /dev/null
select tests.ok(public.reconciliation(:'proc', '2042-02-01') @> '{"statement":1205,"statement_gap":0}', 'Rows sent again in a later part are not counted twice');
select pg_temp.st('f7', '2042-03-01', '[{"mid":"M3","amount":100}]') \g /dev/null
select pg_temp.st('f8', '2042-03-01', '[{"mid":"M3","source_line_id":"N1","amount":100}]') as r \gset
select pg_temp.st('f9', '2042-03-01', '[{"mid":"M3","source_line_id":"N1","amount":90}]') as r2 \gset
select tests.ok(:'r'::jsonb @> '{"inserted":0,"duplicates":1}' and :'r2'::jsonb @> '{"inserted":0,"ambiguous":1}' and (select sum(original_amount) from public.residuals_view where processor_id = :'proc' and period = '2042-03-01') = 100, 'When a processor starts sending line IDs the lines are not doubled; a changed amount asks');
select pg_temp.st('f10', '2042-04-01', '[{"row":2,"mid":"M3","amount":100,"processor":"F99-Pay","period":"2042-04-01"},{"row":3,"mid":"M3","amount":5,"processor":"Other Pay"},{"row":4,"mid":"M3","amount":6,"period":"2042-03-01"}]') as r \gset
select tests.ok(:'r'::jsonb @> '{"inserted":1,"errors":2,"inserted_amount":100}', 'Rows that name another processor or month are refused');

\echo --- Voiding clears what was waiting; a second upload does not ask twice [M9] ---
select pg_temp.st('v1', '2042-05-01', '[{"mid":"M3","amount":100},{"mid":"M3","amount":50}]') \g /dev/null
select pg_temp.st('v2', '2042-05-01', '[{"mid":"M3","amount":100},{"mid":"M3","amount":60}]') as r \gset
select pg_temp.st('v3', '2042-05-01', '[{"mid":"M3","amount":60},{"mid":"M3","amount":100}]') as r2 \gset
select tests.ok(:'r'::jsonb @> '{"ambiguous":1}' and :'r2'::jsonb @> '{"ambiguous":0,"inserted":0,"duplicates":2}' and (select count(*) from public.statement_exceptions where kind = 'ambiguous_change' and period = '2042-05-01' and processor_id = :'proc' and status = 'open') = 1, 'One question for one changed row');
select pg_temp.as_(:'owner');
select id as ex from public.statement_exceptions where kind = 'ambiguous_change' and period = '2042-05-01' and processor_id = :'proc' \gset
select public.void_import((select import_id from public.statement_exceptions where id = :ex), 'Wrong file') \g /dev/null
select tests.ok(tests.error_of(format('select public.decide_ambiguous_row(%s, ''add'', null, ''Add it'')', :ex)) is not null and not exists (select 1 from public.statement_exceptions where period = '2042-05-01' and processor_id = :'proc' and kind = 'ambiguous_change' and status = 'open'), 'Voiding the file closes its questions, so nothing can be posted from it');
select public.request_correction(l.id, 1, 'Waiting') from public.residual_lines l where period = '2042-05-01' and processor_id = :'proc' and original_amount = 50 \g /dev/null
select public.void_import((select import_id from public.residual_lines where period = '2042-05-01' and processor_id = :'proc' and original_amount = 50), 'Wrong too') \g /dev/null
select tests.ok(public.period_blockers(:'proc', '2042-05-01') @> '{"open_exceptions":0,"pending_revisions":0}', 'A voided file leaves nothing that blocks the month');

\echo --- Per-item payouts [M2, M3, L3] ---
select pg_temp.as_(:'owner');
select set_config('mb.account_state', 'on', true) \g /dev/null
insert into public.merchants (mid, dba_name, program_id, status, iso_partner_id, live_since) values ('M9', 'F99 Items', :'prog', 'pending', :'b', '2042-08-01') returning id as m9 \gset
select set_config('mb.account_state', '', true) \g /dev/null
insert into public.item_rates (program_id, merchant_id, payee_kind, payee_id, rate, effective_from) values (:'prog', :'m9', 'referral', :'ref', 0.025, '2042-01-01'), (:'prog', :'m9', 'staff', '00000000-0000-4000-a000-000000000002', 0.004, '2042-01-01');
select public.import_items(:'proc', (select jsonb_agg(jsonb_build_object('item', 'b' || n, 'mid', 'M1', 'status', 'success', 'date', '2042-06-02')) from generate_series(1, 10) n)) as r \gset
select tests.ok(:'r'::jsonb @> '{"new":10,"held":10,"net_payout":0}', 'Items without a rate are held');
insert into public.item_rates (program_id, merchant_id, payee_kind, payee_id, rate, effective_from) values (:'prog', :'m1', 'iso', :'b', 0.5, '2042-01-01');
select public.import_items(:'proc', (select jsonb_agg(jsonb_build_object('item', 'b' || n, 'mid', 'M1', 'status', 'success', 'date', '2042-06-02')) from generate_series(1, 10) n)) as r \gset
select tests.ok(:'r'::jsonb @> '{"new":0,"released":10,"net_payout":5}' and pg_temp.paid('iso', :'b', '2042-06-01') = 5, 'After the rate is added the same file releases them, once');
select tests.ok(public.import_items(:'proc', '[{"item":"b1","mid":"M1","status":"success","date":"2042-06-02"}]') @> '{"released":0,"net_payout":0}', 'and never again');
select public.import_items(:'proc', '[{"item":"r1","mid":"M1","status":"reversed","date":"2042-07-02"},{"item":"r1","mid":"M1","status":"success","date":"2042-06-30"}]') as r \gset
select tests.ok(:'r'::jsonb @> '{"net_payout":0}' and pg_temp.paid('iso', :'b', '2042-07-01') = -0.5 and pg_temp.paid('iso', :'b', '2042-06-01') = 5.5, 'A reversal listed before its payment is applied when the payment comes');
select public.import_items(:'proc', (select jsonb_agg(jsonb_build_object('item', 'm' || n, 'mid', 'M9', 'status', 'success', 'date', '2042-08-02')) from generate_series(1, 2800) n)) as r \gset
select tests.ok(:'r'::jsonb @> '{"net_payout":81.2}' and pg_temp.paid('referral', :'ref', '2042-08-01') = 70 and pg_temp.paid('staff', '00000000-0000-4000-a000-000000000002', '2042-08-01') = 11.20, '2,800 items at 0.025 is 70.00 and at 0.004 is 11.20: rounded once, not per item');
select pg_temp.st('i1', '2042-08-01', '[{"mid":"M9","source_line_id":"1","amount":1000}]') \g /dev/null
select public.publish_period(:'proc', '2042-08-01') \g /dev/null
select tests.ok((public.value_portfolio('2042-08-31', 1, 10, 'Test') ->> 'monthly')::numeric = 618.80, 'A valuation takes per-item payouts off: 1,000 - 300 - 81.20');

\echo --- Deposits [M6] ---
select pg_temp.as_(:'staff');
select public.import_deposits('F99 Pay', '[{"reference":"X1","amount":100,"period":"2042-08-01","received_on":"2042-09-03"},{"reference":"X2","amount":5,"period":"2042-08-01"}]') as r \gset
select tests.ok(:'r'::jsonb @> '{"inserted":1,"problems":[{"reference":"X2"}]}', 'A deposit without a date is refused by name');
select public.import_deposits('F99 Pay', '[{"reference":"X1","amount":100,"period":"2042-08-01","received_on":"2042-09-03"},{"reference":"X1","amount":250,"period":"2042-09-01","received_on":"2042-10-03"}]') as r \gset
select tests.ok(:'r'::jsonb @> '{"inserted":0,"duplicates":1,"problems":[{"reference":"X1"}]}', 'The same deposit again is a duplicate; the same reference with another amount is reported');
select pg_temp.as_('');
select tests.ok(tests.error_of(format('insert into public.deposits (processor_id, period, reference, amount) values (%L, ''2042-08-01'', ''X3'', 1)', :'proc')) like 'Enter the date%', 'No new deposit can be stored without a date');
alter table public.deposits disable trigger deposit_needs_date;
insert into public.deposits (processor_id, period, reference, amount) values (:'proc', '2042-08-01', 'OLD', 33);
select pg_temp.as_('{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}');
select tests.ok((public.cpa_summary('2042-08-01', '2042-09-30') @> '{"received":100,"undated":33}') and exists (select 1 from public.cpa_export('2042-08-01', '2042-09-30') where entry_type = 'deposit_undated' and reference = 'OLD' and amount = 33), 'Old undated deposits are listed for the accountant, outside the total');

\echo --- Summary and owner profit agree [M8] ---
select pg_temp.as_(:'staff');
select pg_temp.st('s1', '2042-10-01', '[{"mid":"M9","source_line_id":"1","amount":1000},{"mid":"ZZ1","source_line_id":"2","amount":50},{"mid":"ZZ2","source_line_id":"3","amount":30}]') \g /dev/null
select pg_temp.as_(:'owner');
select public.resolve_exception((select id from public.statement_exceptions where mid = 'ZZ1' and period = '2042-10-01'), 'exclude', 'Not ours') \g /dev/null
select pg_temp.fix('3', '2042-10-01', 20) \g /dev/null
select tests.ok(public.money_summary('2042-10-01', '2042-10-31') @> '{"expected":1020,"held":20}', 'Excluded rows are not expected income, and a held row counts at its corrected amount');

\echo --- Fee solver parts add up [L5] ---
select tests.ok(not exists (select 1 from generate_series(1, 400) n cross join lateral public.solve_item_fee(n, 1000 + n * 1.37, 33.3, 100 + n) x
                 where (x ->> 'fees')::numeric + (x ->> 'partner')::numeric + (x ->> 'retained')::numeric <> 1000 + n * 1.37), 'Fees, partner share and what is kept always make the whole');
rollback;
\echo 'Money fixes passed'
