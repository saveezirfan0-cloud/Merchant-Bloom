-- =============================================================================
-- V5.3 options: fixed per-item payouts, comparisons, contract audit, portfolio,
-- portals, replay, location cost, daily figures, continuity, voice, PDF, admin.
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set iso_a '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set iso_b '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\set shop '{"sub":"00000000-0000-4000-a000-000000000008","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002

begin;
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('OptionPay', 'open'), ('Quiet Rail', 'locked');
select id as op from public.processors where name = 'OptionPay' \gset
select id as qr from public.processors where name = 'Quiet Rail' \gset
select id as alpha from public.iso_partners where code = 'ALPHA' \gset
insert into public.merchants (mid, dba_name, processor, iso_partner_id, split_pct_override, assigned_to) values
  ('770001', 'Item Shop', 'OptionPay', :'alpha', 40, :'u_staff');
insert into public.merchants (mid, dba_name, processor, house_approved) values ('770002', 'Loss Location', 'OptionPay', true), ('779999', 'Quiet Store', 'Quiet Rail', true);
select id as m1, program_id as prog from public.merchants where mid = '770001' \gset
select id as m2 from public.merchants where mid = '770002' \gset
select id as mq, program_id as progq from public.merchants where mid = '779999' \gset
insert into auth.users (id, email, raw_app_meta_data) values ('00000000-0000-4000-a000-000000000008', 'shop@example.com', format('{"role":"merchant","merchant_id":"%s","full_name":"Shop Login"}', :'m1')::jsonb);

\echo '--- Fixed amount per item: once per success, one linked negative [F14, F17, F26, F33, F34, N12] ---'
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from) values (:'prog', 'iso', :'alpha', 0.25, '2026-01-01'), (:'prog', 'staff', :'u_staff', 0.10, '2026-01-01');
\set items '[{"item":"T1","mid":"770001","status":"success","amount":50,"date":"2031-03-02"},{"item":"T2","mid":"770001","status":"success","amount":20,"date":"2031-03-03"},{"item":"T3","mid":"770001","status":"declined","amount":20,"date":"2031-03-03"},{"item":"T4","mid":"000000","status":"success","amount":20,"date":"2031-03-03"},{"item":"T5","mid":"770001","status":"what","date":"2031-03-03"}]'
create temp table it1 as select public.import_items(:'op', :'items') r;
select tests.ok((select (r->>'new')::int = 4 and (r->>'held')::int = 1 and (r->>'errors')::int = 1 and (r->>'net_payout')::numeric = 0.70 from it1), 'Two successes pay 2 x (0.25 + 0.10); declined pays nothing; unknown account is held; bad row reported');
create temp table it2 as select public.import_items(:'op', :'items') r;
select tests.ok((select (r->>'new')::int = 0 and (r->>'duplicates')::int = 4 and (r->>'net_payout')::numeric = 0 from it2), 'The same file again pays nothing');
create temp table it3 as select public.import_items(:'op', '[{"item":"T1","mid":"770001","status":"partial_refund","amount":5,"date":"2031-03-05"},{"item":"T9","mid":"770001","status":"reversed","date":"2031-03-05"},{"item":"T2","mid":"770001","status":"reversed","date":"2031-03-06"}]') r;
select tests.ok((select (r->>'held')::int = 2 and (r->>'net_payout')::numeric = -0.35 from it3), 'A partial refund and an unmatched reversal are held; the confirmed reversal takes back 0.35');
create temp table it4 as select public.import_items(:'op', '[{"item":"T2","mid":"770001","status":"reversed","date":"2031-03-07"}]') r;
select tests.ok((select (r->>'net_payout')::numeric from it4) = 0 and (select count(*) from public.item_payouts where reverses is not null) = 2, 'A repeated reversal changes nothing');
select tests.ok(public.payee_earnings('iso', :'alpha', '2031-03-01') = 0.25 and public.payee_earnings('staff', :'u_staff', '2031-03-01') = 0.10, 'One item each remains earned');
reset role;
select tests.ok(tests.error_of('update public.item_payouts set amount = 9') is not null, 'Item payouts cannot be edited, even by the backend');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.item_rates) = 0 and (select count(*) from public.item_payouts) = 0 and public.payee_earnings('staff', :'u_owner', '2031-03-01') is null, 'Staff do not see rates or other people''s commissions');
select tests.ok(tests.error_of(format($q$select public.import_items(%L, '[]')$q$, :'qr')) like 'Processor not found%', 'A private provider cannot be probed through item files');

\echo '--- Fixed amount bigger than the income is held with its gap [F16] ---'
set local request.jwt.claims = :'owner';
insert into public.split_rules (name, merchant_id, effective_from) values ('Per item', :'m1', '2026-01-01');
select id as rule from public.split_rules where name = 'Per item' \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, rate) values (:'rule', 1, 'iso', :'alpha', 0, 'per_item', 0.30);
select public.import_statement('o1.csv', repeat('b', 63) || '1', 'OptionPay', '2031-04-01', '[{"mid":"770001","source_line_id":"O1","amount":20,"transactions":100}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'op', '2031-04-01') \g /dev/null
select public.allocate_period(:'op', '2031-04-01') \g /dev/null
select tests.ok((select (details->>'gap')::numeric from public.statement_exceptions where kind = 'fixed_shortfall' and mid = '770001') = 10
            and not exists (select 1 from public.line_allocations a join public.residual_lines l on l.id = a.residual_line_id where l.source_line_id = 'O1'), '100 x 0.30 against $20: held, gap $10, nothing posted');
select tests.ok((select public.compute_split(100, '[{"seq":1,"payee_kind":"iso","payee_id":"x","pct":0,"basis":"per_item","rate":0.3},{"seq":2,"payee_kind":"referral","payee_id":"y","pct":50,"basis":"remainder"}]', 100) ->> 'retained')::numeric = 35, 'Per-item first, then half of the remainder: 100 - 30 - 35 = 35');

\echo '--- C1 comparisons belong to their author ---'
insert into public.comparisons (name, inputs, results, complete) values ('Two offers', '{}', '{}', true);
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.comparisons) = 0 and tests.blocked($q$insert into public.comparisons (name, inputs, results) values ('No', '{}', '{}')$q$), 'Staff neither see nor create comparisons');

\echo '--- C2 contract audit: 200 billed over, 160 exposure, 60 recovered [X18] ---'
set local request.jwt.claims = :'owner';
insert into public.schedule_audits (processor_id, item, period, units, billed_rate, contract_rate, share_pct, source_ref) values (:'op', 'Authorization fee', '2031-01-01', 10000, 0.05, 0.03, 80, 'Schedule A p.3');
select id as au from public.schedule_audits where item = 'Authorization fee' \gset
insert into public.audit_recoveries (audit_id, amount, received_on, reference) values (:'au', 60, '2031-02-15', 'CR-1');
select tests.ok((select difference = 200 and exposure = 160 and exposure - (select sum(amount) from public.audit_recoveries where audit_id = :'au') = 100 from public.schedule_audits where id = :'au'), '$200 difference, $160 exposure, $60 back, $100 open');
select tests.ok(tests.error_of(format($q$insert into public.audit_recoveries (audit_id, amount, received_on, reference) values (%L, 101, '2031-02-16', 'CR-2')$q$, :'au')) like 'Only 100.00%', 'Recovering more than the exposure is refused');

\echo '--- C5 portfolio workspace is separate from live accounts ---'
insert into public.portfolios (name, asking_price) values ('Target A', 30000);
insert into public.portfolio_accounts (portfolio_id, mid, dba_name, monthly_residual, verified) select id, '555', 'Target Shop', 100, true from public.portfolios where name = 'Target A';
select tests.ok(not exists (select 1 from public.merchants where mid = '555'), 'Portfolio accounts never enter the live list');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.portfolios) + (select count(*) from public.portfolio_accounts) + (select count(*) from public.schedule_audits) = 0, 'Staff see no acquisition or audit work');

\echo '--- C6 merchant and partner portals ---'
set local request.jwt.claims = :'shop';
select tests.ok(public.my_merchant_portal() ->> 'mid' = '770001' and not (public.my_merchant_portal()::text ~* 'residual|split|payout|partner'), 'A merchant sees its own account with no residual, split or partner');
select tests.ok((select count(*) from public.merchants) + (select count(*) from public.residual_lines) + (select count(*) from public.cases) + (select count(*) from public.iso_partners) + (select count(*) from public.processors)
              + (select count(*) from public.alerts) + (select count(*) from public.tasks) = 0, 'A merchant login reads no table directly');
select public.merchant_request('equipment', 'Terminal will not print', 'Since this morning') as req \gset
select tests.ok(public.my_merchant_portal() -> 'requests' -> 0 ->> 'ref' = :'req', 'Its request comes back with a reference');
set local request.jwt.claims = :'staff';
select tests.ok(exists (select 1 from public.cases where ref = :'req' and merchant_id = :'m1' and kind = 'equipment' and assigned_to is not null and due_at is not null), 'Staff get an owned case with a deadline');
set local request.jwt.claims = :'iso_a';
select public.submit_partner_lead('Corner Cafe', 'Pat', 'pat@example.com', '555-0100', 'Wants a quote') as lref \gset
select tests.ok((select ref = :'lref' and review_status = 'waiting' from public.my_submitted_leads()), 'A partner lead waits for review');
select tests.ok(tests.error_of($q$select public.accept_partner_lead((select id from public.leads limit 1))$q$) is not null, 'A partner cannot accept its own lead');
set local request.jwt.claims = :'iso_b';
select tests.ok((select count(*) from public.my_submitted_leads()) = 0, 'Another partner does not see it');
set local request.jwt.claims = :'staff';
select id as lid from public.leads where dba_name = 'Corner Cafe' \gset
select public.accept_partner_lead(:'lid') \g /dev/null
select tests.ok((select review_status = 'accepted' and assigned_to = :'u_staff' from public.leads where id = :'lid'), 'Staff accept it and own it');
set local request.jwt.claims = :'shop';
select tests.ok(tests.error_of($q$select public.submit_partner_lead('X shop', null, null, null, null)$q$) like 'Not allowed%', 'A merchant cannot use the partner form');

\echo '--- C7 replay reads closed months only ---'
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of($q$select * from public.replay_terms(array['2031-04-01']::date[], '[]')$q$) like '%not closed%', 'An open month cannot be replayed');
select public.resolve_exception((select id from public.statement_exceptions where kind = 'fixed_shortfall' and mid = '770001'), 'recheck', 'Fixed amount waived for this line') \g /dev/null
select count(*) as n_audit, (select md5(string_agg(l::text, '|' order by id)) from public.residual_lines l) as h_lines from public.audit_log \gset
reset role; set local request.jwt.claims = '{}';
insert into public.period_locks (period) values ('2031-04-01');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select actual_retained = 12 and replay_retained = 10 and difference = -2 from public.replay_terms(array['2031-04-01']::date[], format('[{"seq":1,"payee_kind":"iso","payee_id":"%s","pct":50,"basis":"remainder"}]', :'alpha')::jsonb)), 'Closed month at 50% instead of 40%: $12 becomes $10');
select tests.ok((select md5(string_agg(l::text, '|' order by id)) from public.residual_lines l) = :'h_lines', 'Nothing changed in the ledger');

\echo '--- C8 location after service cost [X24] ---'
select public.import_statement('o2.csv', repeat('b', 63) || '2', 'OptionPay', '2031-05-01', '[{"mid":"770002","source_line_id":"O2","amount":30}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'op', '2031-05-01') \g /dev/null
insert into public.business_expenses (kind, incurred_on, amount, description, merchant_id) values ('service', '2031-05-10', 50, 'Site visit', :'m2');
select tests.ok((select retained = 30 and service_cost = 50 and contribution = -20 from public.location_contribution('2031-05-01', '2031-05-31') where mid = '770002'), '30 retained - 50 service = -20');

\echo '--- C9 expected / accepted / received ---'
reset role;
insert into public.deposits (processor_id, period, received_on, amount, reference) values (:'op', '2031-05-01', '2031-05-20', 25, 'DEP-9');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select accepted = 30 and received = 25 and gap = 5 from public.daily_figures('2031-05-01') where processor = 'OptionPay'), 'Three separate figures and a $5 gap');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of($q$select * from public.daily_figures('2031-05-01')$q$) like 'Not allowed%' and tests.error_of($q$select * from public.location_contribution('2031-05-01', '2031-05-31')$q$) like 'Not allowed%', 'Owner views refuse staff');

\echo '--- C10 continuity ---'
select tests.ok((select alternate is not null from public.continuity_impact(null, :'u_staff') where mid = '770001'), 'If a person is away every account has a named alternate');
select tests.ok(not exists (select 1 from public.continuity_impact(:'qr', null)), 'Staff cannot list a private provider''s accounts through the impact view');
set local request.jwt.claims = :'owner';
select tests.ok(exists (select 1 from public.continuity_impact(:'qr', null)), 'The designated owner can');

\echo '--- PDF: every value checked, amendments never overwrite [N44] ---'
insert into public.pdf_extractions (file_name, file_sha256, pages, fields, missing) values ('schedule.pdf', repeat('c', 64), 3, '[{"key":"auth_fee","value":"0.05","page":2,"snippet":"Auth 0.05","verified":true},{"key":"bin_fee","value":"0.01","page":3,"snippet":"BIN .01","verified":false}]', '{pci_fee}');
select id as pdf from public.pdf_extractions where file_name = 'schedule.pdf' \gset
select tests.ok(tests.error_of(format($q$update public.pdf_extractions set status = 'verified' where id = %L$q$, :'pdf')) like 'Check every value%', 'Unchecked or missing values block approval');
update public.pdf_extractions set fields = jsonb_set(fields, '{1,verified}', 'true'), missing = '{}' where id = :'pdf';
update public.pdf_extractions set status = 'verified' where id = :'pdf';
select tests.ok(tests.error_of(format($q$update public.pdf_extractions set fields = '[]' where id = %L$q$, :'pdf')) like 'A verified schedule cannot change%', 'A verified schedule is fixed');

\echo '--- Admin view, audit privacy, manifest ---'
select tests.ok(exists (select 1 from public.access_overview() where role = 'merchant' and scope = 'Item Shop'), 'The owner sees every login and what it reaches');
insert into public.cases (subject, merchant_id, due_at) values ('Quiet case', :'mq', now() + interval '1 day');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of('select * from public.access_overview()') like 'Not allowed%', 'Staff cannot open it');
select tests.ok(not exists (select 1 from public.audit_log where new_data::text ilike '%Quiet%' or table_name in ('comparisons', 'portfolios', 'schedule_audits', 'pdf_extractions', 'business_expenses')), 'The shared audit log carries nothing private or owner-only');
reset role;
select tests.ok(not exists (select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and not c.relrowsecurity), 'Row-level security is on for every table');
select tests.ok(not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and has_function_privilege('anon', p.oid, 'execute')
  and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')), 'Signed-out visitors can call no function');
rollback;
