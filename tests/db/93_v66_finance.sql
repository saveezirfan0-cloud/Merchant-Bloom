-- V6.6.1 rates, reverse fee, performance and valuation. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set owner1 '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set isoa '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set isob '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000031","role":"authenticated","aal":"aal2"}'
\set newbie '{"sub":"00000000-0000-4000-a000-000000000032","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_admin2 00000000-0000-4000-a000-000000000031
\set u_newbie 00000000-0000-4000-a000-000000000032
\set u_iso_a 00000000-0000-4000-a000-000000000003
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('F66 Card', 'open'), ('F66 Dark', 'locked');
select g.id as g1, g.processor_id as p1 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'F66 Card' \gset
select g.id as g2, g.processor_id as p2 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'F66 Dark' \gset
insert into public.iso_partners (code, name, default_split_pct) values ('F66', 'F66 Partner', 20) returning id as iso \gset
update public.profiles set iso_partner_id = :'iso' where id = :'u_iso_a';

\echo --- Reverse fee [U63-10] ---
select tests.ok(public.solve_item_fee(1000, 2000, 25, 750) @> '{"result":"solved","max_fee":1,"before_share":1000,"partner":250,"retained":750}', '1,000 items, $2,000, 25% partner, $750 kept: at most $1.00 each');
select tests.ok(public.solve_item_fee(1000, 2000, null, 750) ->> 'result' = 'inconclusive' and public.solve_item_fee(1000, 900, 25, 750) @> '{"result":"impossible","best_possible":675}', 'A missing input is inconclusive and an unreachable target says so');

\echo --- Rate schedules [U60-12, U62-13, U62-14] ---
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.save_rate_schedule('{"program_id":"%s"}')$q$, :'g1')) like '%Only the owner%', 'Staff cannot set rates');
set local request.jwt.claims = :'owner';
select public.save_rate_schedule(jsonb_build_object('program_id', :'g1', 'side', 'merchant', 'name', 'Tiered', 'model', 'tiered', 'effective_from', '2026-01-01', 'source_ref', 'Schedule A', 'source_date', '2025-12-01', 'lines', '[
 {"fee":"discount","card":"credit","tier":"qualified","pct":"1.50","amount":"0.10"},{"fee":"discount","card":"credit","tier":"mid","pct":"2.00","amount":"0.10"},{"fee":"discount","card":"credit","tier":"nonqualified","pct":"2.75","amount":"0.10"},
 {"fee":"discount","card":"debit","pct":"0.50","amount":"0.20"},{"fee":"discount","brand":"amex","pct":"3.00","amount":"0.15"},{"fee":"discount","brand":"discover","state":"not_applicable"},
 {"fee":"authorization","amount":"0.05"},{"fee":"batch","amount":"0.25"},{"fee":"return_item","amount":"0.10"},{"fee":"system","amount":"0"},{"fee":"monthly","amount":"10","waived_until":"2026-06-30","waiver_note":"Launch offer"},{"fee":"minimum","amount":"25"},{"fee":"ach","pct":"0.5","amount":"0.30"},{"fee":"ach_return","amount":"3"}]'::jsonb)) as r1 \gset
\set act '{"on":"2026-03-15","sales":[{"brand":"visa","card":"credit","tier":"qualified","volume":1000,"count":10,"interchange":16},{"brand":"visa","card":"credit","tier":"nonqualified","volume":500,"count":5,"interchange":13},{"brand":"mastercard","card":"debit","tier":"qualified","volume":200,"count":4,"interchange":1},{"brand":"amex","card":"credit","tier":"qualified","volume":100,"count":1,"interchange":2}],"authorizations":22,"batches":4,"returns":2,"chargebacks":0,"ach_volume":1000,"ach_count":10,"ach_returns":1,"ach_unauthorized":0,"ach_notices":0}'
select tests.ok((public.price_activity(:'r1', :'act') ->> 'complete')::boolean = false, 'A draft cannot give a final answer');
select public.approve_rate_schedule(:'r1');
-- 16.00 + 14.25 + 1.80 + 3.15 = 35.20; auth 1.10, batch 1.00, returns 0.20, ACH 8.00 + 3.00
select tests.ok((public.price_activity(:'r1', :'act') ->> 'total')::numeric = 48.50, 'Tiered: $48.50, worked out by hand, with the waived monthly fee at zero');
select tests.ok((public.price_activity(:'r1', jsonb_set(:'act', '{on}', '"2026-07-01"')) ->> 'total')::numeric = 58.50, 'After the waiver ends the monthly fee returns');
select tests.ok((public.price_activity(:'r1', jsonb_set(:'act', '{sales}', '[{"brand":"visa","card":"credit","tier":"qualified","volume":100,"count":1}]')) -> 'lines') @> '[{"fee":"minimum","amount":23.40}]', 'The monthly minimum tops up once');
select tests.ok((public.price_activity(:'r1', jsonb_set(:'act', '{sales}', '[{"brand":"discover","card":"credit","tier":"qualified","volume":100,"count":1}]')) -> 'issues')::text like '%not accepted%', 'Not applicable is not a free rate');
select tests.ok((public.price_activity(:'r1', :'act'::jsonb - 'batches') ->> 'total') is null, 'A missing count gives no total');
select tests.ok(tests.error_of(format('update public.rate_lines set pct = 0 where schedule_id = %L', :'r1')) is not null or (select pct from public.rate_lines where schedule_id = :'r1' and tier = 'mid') = 2, 'An approved schedule cannot be edited');
create temp table ids (k text, id uuid) on commit drop;
insert into ids select 'icp', public.save_rate_schedule(jsonb_build_object('program_id', :'g1', 'side', 'merchant', 'name', 'IC plus', 'model', 'interchange_plus', 'effective_from', '2026-01-01', 'source_ref', 'Offer 2', 'source_date', '2025-12-01', 'lines', '[{"fee":"discount","pct":"0.30","amount":"0.10"}]'::jsonb));
insert into ids select 'err', public.save_rate_schedule(jsonb_build_object('program_id', :'g1', 'side', 'merchant', 'name', 'ERR', 'model', 'err', 'reference_pct', '1.8', 'effective_from', '2026-01-01', 'source_ref', 'Offer 3', 'source_date', '2025-12-01', 'lines', '[{"fee":"discount","tier":"qualified","pct":"2","amount":"0"},{"fee":"err_surcharge","pct":"0.25"}]'::jsonb));
insert into ids select 'flat', public.save_rate_schedule(jsonb_build_object('program_id', :'g1', 'side', 'merchant', 'name', 'Flat', 'model', 'flat', 'effective_from', '2026-01-01', 'source_ref', 'Offer 4', 'source_date', '2025-12-01', 'lines', '[{"fee":"discount","pct":"2.9","amount":"0.30"}]'::jsonb));
insert into ids select 'buy', public.save_rate_schedule(jsonb_build_object('program_id', :'g1', 'side', 'buy', 'name', 'Our cost', 'model', 'interchange_plus', 'effective_from', '2026-01-01', 'source_ref', 'Buy sheet', 'source_date', '2025-12-01', 'lines', '[{"fee":"discount","pct":"0.05","amount":"0.02"},{"fee":"monthly","state":"unknown"}]'::jsonb));
select public.approve_rate_schedule(id) from ids;
select tests.ok((public.price_activity((select id from ids where k = 'icp'), :'act') ->> 'total')::numeric = 39.40, 'Interchange plus: $32 passed through, $7.40 markup');
select tests.ok((public.price_activity((select id from ids where k = 'err'), :'act') ->> 'total')::numeric = 41.25, 'ERR: base rate, plus the downgrade above the reference and its surcharge');
select tests.ok((public.price_activity((select id from ids where k = 'flat'), :'act') ->> 'total')::numeric = 58.20, 'Flat: 2.9% and 30 cents');
select tests.ok(public.price_activity((select id from ids where k = 'buy'), :'act') @> '{"complete":false,"total":null}', 'An unknown cost keeps the result open');
select public.save_rate_schedule(jsonb_build_object('replaces_id', :'r1', 'program_id', :'g1', 'name', 'Tiered', 'model', 'tiered', 'effective_from', '2026-08-01', 'source_ref', 'Amendment 1', 'source_date', '2026-07-01', 'lines', '[{"fee":"discount","pct":"1.9"}]'::jsonb)) as r2 \gset
select public.approve_rate_schedule(:'r2');
select tests.ok((select effective_to from public.rate_schedules where id = :'r1') = '2026-07-31' and (public.price_activity(:'r1', :'act') ->> 'total')::numeric = 48.50, 'A new version ends the old one and the old month still prices the same');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.rate_schedules where side = 'buy') = 0 and tests.error_of(format('select public.price_activity(%L, ''{}'')', (select id from ids where k = 'buy'))) like '%not found%' and (select count(*) from public.rate_schedules) >= 4, 'Staff see merchant rates and not our cost');
set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.rate_schedules) = 0, 'A partner sees neither');

\echo --- Net receipts and carried losses [U63-09, U65-02] ---
reset role; set local request.jwt.claims = '';
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, live_since, status) values ('F1', 'F66 One', :'g1', :'iso', '2032-01-10', 'active') returning id as m1 \gset
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, live_since, status) values ('F2', 'F66 Two', :'g1', :'iso', '2032-01-10', 'active') returning id as m2 \gset
insert into public.merchants (mid, dba_name, program_id, live_since, status) values ('D1', 'F66 Hidden', :'g2', '2032-01-10', 'active') returning id as md \gset
create function pg_temp.st(p_sha text, p_proc text, p_period date, p_lines jsonb) returns void language sql as $$ select public.import_statement(p_sha || '.csv', md5(p_sha) || md5(p_sha), p_proc, p_period, p_lines, '{"partial":true}') $$;
select pg_temp.st('a1', 'F66 Card', '2032-01-01', '[{"mid":"F1","source_line_id":"j1","amount":800,"volume":50000,"transactions":900}]');
select tests.ok(public.payee_earnings('iso', :'iso', '2032-01-01') = 160, '20% of $800 net received in a part month is $160, with no daily proration or second deduction');
insert into public.iso_partners (code, name, default_split_pct) values ('F67', 'F66 Carry', 100) returning id as isoc \gset
update public.merchants set iso_partner_id = :'isoc' where id = :'m2';
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, live_since, status) values ('F3', 'F66 Three', :'g1', :'isoc', '2032-01-10', 'active');
select pg_temp.st('b1', 'F66 Card', '2032-02-01', '[{"mid":"F2","source_line_id":"f1","amount":-120},{"mid":"F3","source_line_id":"f2","amount":50}]');
select pg_temp.st('b2', 'F66 Card', '2032-03-01', '[{"mid":"F2","source_line_id":"m1","amount":40},{"mid":"F3","source_line_id":"m2","amount":60}]');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(public.close_payee_period('iso', :'isoc', '2032-02-01') @> '{"payable":0,"carried_out":70}', 'Month one: -$70 carried, nothing paid');
select tests.ok(public.close_payee_period('iso', :'isoc', '2032-03-01') @> '{"recovered":70,"payable":30,"carried_out":0}', 'Month two: $100 less the $70 once is $30');
select tests.ok(public.payee_earnings('iso', :'iso', '2032-02-01') = 0, 'The loss does not touch another partner');

\echo --- Performance [U60-25, U62-19, U62-20] ---
reset role; set local request.jwt.claims = '';
select pg_temp.st('d1', 'F66 Dark', '2032-03-01', '[{"mid":"D1","source_line_id":"d1","amount":500}]');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select gross = 100 and shares = 100 and live = 3 from public.processor_performance('2032-03-01') where processor = 'F66 Card' and scope = 'month') and (select gross = -70 from public.processor_performance('2032-03-01') where processor = 'F66 Card' and scope = 'prior')
             and (select gross = 830 and volume = 50000 from public.processor_performance('2032-03-01') where processor = 'F66 Card' and scope = 'lifetime'), 'Month, prior month and lifetime come from the same ledger lines');
select tests.ok((select sum(gross) from public.processor_performance('2032-03-01') where scope = 'month') = (select sum(gross) from public.owner_profit('2032-03-01', '2032-03-31')), 'and agree with the profit report');
select tests.ok((select costs is null and deposited is null from public.processor_performance('2032-03-01') where processor = 'F66 Card' and scope = 'month') and (select gross is null from public.processor_performance('2033-01-01') where processor = 'F66 Card' and scope = 'month'), 'Unknown stays unknown');
select tests.ok((select gross = 800 and partner_share = 160 and retained = 640 and contribution is null and unconfirmed_months = 1 from public.partner_performance('2032-01-01') where iso_partner_id = :'iso' and scope = 'month'), 'Without confirmed direct costs there is no definite profit');
insert into public.business_expenses (kind, incurred_on, amount, description, merchant_id) values ('service', '2032-01-20', 40, 'Freight', :'m1');
insert into public.direct_cost_confirmations (iso_partner_id, period, note) values (:'iso', '2032-01-01', 'Freight only');
select tests.ok((select direct_costs = 40 and contribution = 600 from public.partner_performance('2032-01-01') where iso_partner_id = :'iso' and scope = 'month'), 'With the $40 confirmed: $600');
set local request.jwt.claims = :'admin2';
select tests.ok((select count(*) from public.processor_performance('2032-03-01') where processor = 'F66 Dark') = 0, 'A second administrator does not learn of a private processor');
set local request.jwt.claims = :'isoa';
select tests.ok(tests.error_of('select * from public.partner_performance(''2032-01-01'')') like '%Only the owner%', 'A partner cannot open profitability');

\echo --- Portfolio value [U60-26] ---
select tests.ok(tests.error_of('select public.value_portfolio(''2032-03-31'', 3, 24, ''Broker range'')') like '%designated owner%', 'Nor the valuation');
set local request.jwt.claims = :'admin2';
select tests.ok(tests.error_of('select public.value_portfolio(''2032-03-31'', 3, 24, ''Broker range'')') like '%designated owner%', 'Nor can a second administrator');
set local request.jwt.claims = :'owner';
create temp table val on commit drop as select public.value_portfolio('2032-01-31', 1, 24, 'Broker range', true) j;
select tests.ok((select (j ->> 'monthly')::numeric = 640 and (j ->> 'value')::numeric = 15360 and jsonb_array_length(j -> 'missing') >= 1 and (j ->> 'coverage_pct')::numeric < 100 and j ->> 'note' like '%Not an offer%' from val), '$640 a month times 24, with missing statements and concentration stated');
select tests.ok((select count(*) from public.portfolio_valuations where basis_source = 'Broker range') = 1, 'The assumptions are kept with the result');
select tests.ok(public.value_portfolio('2040-01-31', 1, 24, 'Broker range') ->> 'value' is null, 'No income on record is not a value of zero');
rollback;
\echo Finance tests passed
