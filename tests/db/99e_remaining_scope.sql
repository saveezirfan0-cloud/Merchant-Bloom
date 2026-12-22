-- The acceptance items that had no complete test yet. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set isoa '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set isob '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000031","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_admin2 00000000-0000-4000-a000-000000000031
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('R Card', 'open'), ('R Second', 'open'), ('R Dark', 'locked');
select g.id as g1, g.processor_id as p1 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'R Card' \gset
select g.id as g2, g.processor_id as p2 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'R Second' \gset
select g.id as gd, g.processor_id as pd from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'R Dark' \gset
insert into public.iso_partners (code, name, default_split_pct) values ('RA', 'R Alpha', 20) returning id as a \gset
insert into public.iso_partners (code, name, default_split_pct) values ('RB', 'R Beta', 50) returning id as b \gset
insert into public.iso_partners (code, name, default_split_pct) values ('RC', 'R Child', 10) returning id as c \gset
update public.profiles set iso_partner_id = :'a' where id = '00000000-0000-4000-a000-000000000003';
update public.profiles set iso_partner_id = :'b' where id = '00000000-0000-4000-a000-000000000004';
create function pg_temp.st(p_key text, p_proc text, p_period date, p_lines jsonb) returns void language sql as $$ select public.import_statement(p_key || '.csv', md5(p_key) || md5(p_key), p_proc, p_period, p_lines, '{"partial":true}') $$;

\echo --- Replacing a merchant number [U60-04] ---
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status, live_since, opened_on) values ('R-100', 'R Cafe', :'g1', :'a', 'active', '2024-01-10', '2024-01-05') returning id as m1 \gset
insert into public.merchants (mid, dba_name, program_id, status) values ('R-900', 'R Hidden Shop', :'gd', 'active');
insert into public.merchants (mid, dba_name, program_id, status, restricted) values ('R-901', 'R Hidden Cafe', :'g1', 'active', true);
insert into public.merchant_contacts (merchant_id, role, full_name, email) values (:'m1', 'owner', 'Rae Shared', 'rae@example.com');
select pg_temp.st('r1', 'R Card', '2025-05-01', '[{"mid":"R-100","source_line_id":"r1","amount":100,"volume":9000}]');
select public.payee_earnings('iso', :'a', '2025-05-01') as before \gset
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.replace_mid(%L, 'R-200', '2025-06-10', 'New number')$q$, :'m1')) like '%Only the owner%', 'Staff cannot replace a number');
select tests.ok(tests.error_of(format($q$update public.merchants set replaces_id = %L where id = %L$q$, :'m1', (select id from public.merchants where id <> :'m1' limit 1))) like '%Replace the number%', 'or set the link by hand');
set local request.jwt.claims = :'owner';
insert into public.split_rules (name, merchant_id, effective_from, active) values ('R terms', :'m1', '2025-01-01', true) returning id as rule \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct) values (:'rule', 1, 'iso', :'a', 30);
select tests.ok(tests.error_of(format($q$select public.replace_mid(%L, 'R-200', '2025-06-10', '')$q$, :'m1')) like '%reason%' and tests.error_of(format($q$select public.replace_mid(%L, 'R-100', '2025-06-10', 'Same one')$q$, :'m1')) like '%new number%'
             and tests.error_of(format($q$select public.replace_mid(%L, 'R-200', '2020-01-01', 'Too early')$q$, :'m1')) like '%date%', 'It needs a reason, a new number and a date after the opening');
set local request.jwt.claims = :'admin2';
select tests.ok(public.replace_mid(:'m1', 'R-901', '2025-06-10', 'Guess') is null and (select closed_on is null from public.merchants where id = :'m1'), 'A number that belongs to a private account saves nothing');
select tests.ok(tests.error_of(format($q$select public.replace_mid(%L, 'R-1', '2025-06-10', 'Guess')$q$, (select md5('x')::uuid))) = 'Merchant not found.', 'A guessed ID tells nothing');
set local request.jwt.claims = :'owner';
select public.replace_mid(:'m1', 'R-200', '2025-06-10', 'Processor moved platforms') as m2 \gset
select tests.ok((select mid = 'R-100' and status = 'closed' and closed_on = '2025-06-10' from public.merchants where id = :'m1') and (select mid = 'R-200' and status = 'active' and replaces_id = :'m1' and iso_partner_id = :'a' and live_since is null from public.merchants where id = :'m2'),
                'The old number stays, closed on the date; the new one points back to it and still needs proof of activity');
select tests.ok((select count(*) from public.contact_links l join public.contacts c on c.id = l.contact_id where c.email = 'rae@example.com') = 2 and (select count(*) from public.contacts where email = 'rae@example.com') = 1, 'Both share one contact');
reset role; insert into public.merchant_contacts (merchant_id, role, full_name) values (:'m2', 'manager', 'Lee Without Mail');
select tests.ok((select count(*) from public.contacts where full_name = 'Lee Without Mail') = 1, 'A person without an e-mail is listed once');
set local role authenticated;
select tests.ok(public.payee_earnings('iso', :'a', '2025-05-01') = :before, 'Old earnings do not change');
select tests.ok(tests.error_of(format($q$select public.replace_mid(%L, 'R-300', '2025-07-01', 'Again')$q$, :'m1')) like '%already replaced%', 'A number is replaced once');
reset role; set local request.jwt.claims = '';
select pg_temp.st('r2', 'R Card', '2025-07-01', '[{"mid":"R-100","source_line_id":"r2","amount":10},{"mid":"R-200","source_line_id":"r3","amount":200}]');
select tests.ok((select merchant_id = :'m1' and not held from public.residual_lines where source_line_id = 'r2') and (select merchant_id = :'m2' and not held from public.residual_lines where source_line_id = 'r3'), 'A late line for the old number goes to the old account, a new one to the new');
select tests.ok((select r.merchant_id = :'m2' and s.pct = 30 from public.residual_lines l cross join lateral public.rule_for_line(l.id) x join public.split_rules r on r.id = x.rule_id join public.split_rule_steps s on s.rule_id = r.id where l.source_line_id = 'r3'), 'The new number has the same terms');
set local role authenticated; set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.partner_merchants where id in (:'m1', :'m2')) = 2, 'The partner keeps both');
set local request.jwt.claims = :'isob';
select tests.ok((select count(*) from public.partner_merchants where id in (:'m1', :'m2')) = 0, 'and nobody else gains either');

\echo --- Agent record: tax type, notes, a replaced document [U62-10] ---
set local request.jwt.claims = :'staff';
insert into public.partner_details (partner_id, partner_kind, tax_type, notes) values (:'c', 'iso', 'llc', 'Prefers e-mail');
select tests.ok(tests.error_of(format($q$update public.partner_details set notes = 'EIN 12-3456789' where partner_id = %L$q$, :'c')) like '%looks like a tax%' and (select tax_type from public.partner_details where partner_id = :'c') = 'llc', 'The tax type is kept, the tax number is refused');
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name) values ('iso', :'c', 'agreement', 'V-00001 agreement 2025');
set local request.jwt.claims = :'owner';
select public.verify_payee_document(id, true, null) from public.payee_documents where payee_id = :'c' \g /dev/null
set local request.jwt.claims = :'staff';
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name) values ('iso', :'c', 'agreement', 'V-00002 agreement 2026');
select tests.ok((select array_agg(file_name || ':' || status order by id) from public.payee_documents where payee_id = :'c') = array['V-00001 agreement 2025:verified', 'V-00002 agreement 2026:pending'], 'A new version sits next to the old one, which stays as it was');
select tests.ok(tests.blocked(format('delete from public.payee_documents where payee_id = %L', :'c')) and tests.blocked(format($q$update public.payee_documents set file_name = 'other' where payee_id = %L$q$, :'c')), 'Neither can be deleted or rewritten');
set local request.jwt.claims = :'owner';
select public.set_relationship('partner_parent', :'c', :'a', '2025-01-01', 'Recruited') \g /dev/null
select public.set_relationship('partner_parent', :'c', :'b', '2025-08-01', 'Moved') \g /dev/null
select tests.ok((select code from public.iso_partners where id = :'c') = 'RC' and (select count(*) from public.relationship_periods where kind = 'partner_parent' and child_id = :'c') = 2, 'ID and code survive a new parent and both periods are kept');
set local request.jwt.claims = :'isob';
select tests.ok((select count(*) from public.partner_details) + (select count(*) from public.payee_documents where payee_id = :'c') = 0, 'The new parent sees neither the details nor the documents');

\echo --- Year boundary, two ISOs, one payee across programs [U60-25, U62-20] ---
reset role; set local request.jwt.claims = '';
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status, live_since) values ('Y-1', 'Y One', :'g1', :'a', 'active', '2032-06-01') returning id as y1 \gset
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status, live_since) values ('Y-2', 'Y Two', :'g2', :'a', 'active', '2032-06-01'), ('Y-4', 'Y Dark', :'gd', :'a', 'active', '2032-06-01');
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status, live_since) values ('Y-3', 'Y Three', :'g1', :'b', 'active', '2032-06-01') returning id as y3 \gset
select pg_temp.st('y1', 'R Card', '2032-12-01', '[{"mid":"Y-1","source_line_id":"y1","amount":1000},{"mid":"Y-3","source_line_id":"y2","amount":200}]');
select pg_temp.st('y2', 'R Second', '2032-12-01', '[{"mid":"Y-2","source_line_id":"y3","amount":500}]');
select pg_temp.st('y3', 'R Card', '2033-01-01', '[{"mid":"Y-1","source_line_id":"y4","amount":300},{"mid":"Y-3","source_line_id":"y5","amount":-80}]');
select pg_temp.st('y4', 'R Second', '2033-02-01', '[{"mid":"Y-2","source_line_id":"y6","amount":100}]');
select pg_temp.st('y5', 'R Card', '2033-02-01', '[{"mid":"Y-3","source_line_id":"y7","amount":600}]');
select pg_temp.st('y6', 'R Dark', '2033-02-01', '[{"mid":"Y-4","source_line_id":"y8","amount":7000}]');
insert into public.business_expenses (kind, incurred_on, amount, description, merchant_id) values ('service', '2033-01-20', 25, 'Visit', :'y1');
insert into public.direct_cost_confirmations (iso_partner_id, period, note) select :'a', d, 'Checked' from unnest(array['2033-01-01', '2033-02-01']::date[]) d;
set local role authenticated; set local request.jwt.claims = :'admin2';
create temp table pf on commit drop as select * from public.partner_performance('2033-02-01') where iso_partner_id in (:'a', :'b');
select tests.ok((select gross = 100 and partner_share = 20 and retained = 80 from pf where iso_partner_id = :'a' and scope = 'month') and (select gross = 300 from pf where iso_partner_id = :'a' and scope = 'prior'), 'Alpha: this month and the month before');
select tests.ok((select gross = 400 and partner_share = 80 and direct_costs = 25 and unconfirmed_months = 0 and contribution = 295 from pf where iso_partner_id = :'a' and scope = 'year'), 'Year to date starts in January: $400, less $80 share and $25 cost, is $295');
select tests.ok((select gross = 520 and partner_share = 260 and retained = 260 and contribution is null and unconfirmed_months = 2 from pf where iso_partner_id = :'b' and scope = 'year'), 'Beta next to it: $520 with the January loss inside, and no definite profit while costs are not confirmed');
select tests.ok((select gross from pf where iso_partner_id = :'b' and scope = 'lifetime') = 720 and (select sum(gross) from public.partner_performance('2032-12-01') where iso_partner_id in (:'a', :'b') and scope = 'year') = 1700, 'December stays in its own year; lifetime has both');
select tests.ok((select sum(gross) from public.processor_performance('2033-02-01') where processor in ('R Card', 'R Second') and scope = 'year') = (select sum(gross) from pf where scope = 'year'), 'Processor and partner views add up to the same year');
set local request.jwt.claims = :'owner';
select tests.ok((select gross from public.partner_performance('2033-02-01') where iso_partner_id = :'a' and scope = 'month') = 7100, 'Only the designated owner''s figures include the private program');
set local request.jwt.claims = :'isoa';
select tests.ok(tests.error_of($q$select * from public.partner_performance('2033-02-01')$q$) like '%Only the owner%' and (select count(*) from public.residual_lines where mid in ('Y-3', 'Y-4')) = 0 and not exists (select 1 from public.residuals_view where mid in ('Y-3', 'Y-4')), 'An ISO reaches neither profitability nor the other''s lines nor the private one');
reset role; set local request.jwt.claims = '';
insert into public.payout_batches (period) values ('2032-12-01') returning id as batch \gset
insert into public.payout_items (batch_id, payee_kind, payee_id, period, amount, status) values (:'batch', 'iso', :'a', '2032-12-01', 300, 'released') returning id as i1 \gset
insert into public.payout_items (batch_id, payee_kind, payee_id, period, amount, status) values (:'batch', 'iso', :'a', '2033-01-01', 60, 'released') returning id as i2 \gset
insert into public.payout_items (batch_id, payee_kind, payee_id, period, amount, status) values (:'batch', 'iso', :'b', '2032-12-01', 100, 'released') returning id as i3 \gset
insert into public.payout_transfers (item_id, reference, amount, outcome, released_at, attempt) values (:i1, 'R-T1', 300, 'failed', '2032-12-30 15:00+00', 1), (:i1, 'R-T1-2', 300, 'confirmed', '2033-01-01 03:00+00', 2), (:i2, 'R-T2', 60, 'confirmed', '2033-02-10 15:00+00', 1), (:i3, 'R-T3', 100, 'pending', '2032-12-30 15:00+00', 1);
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select jsonb_object_agg(year, paid) from public.cpa_payees('2032-12-01', '2033-12-31') where payee_id = :'a') = '{"2032":300,"2033":60}', 'Paid at 10 in the evening on December 31 New York time belongs to 2032; both programs are one payee');
select tests.ok(not exists (select 1 from public.cpa_payees('2032-12-01', '2033-12-31') where payee_id = :'b') and (select sum(paid) from public.cpa_payees('2032-12-01', '2033-12-31')) = (public.cpa_summary('2032-12-01', '2033-12-31') ->> 'paid')::numeric, 'Unconfirmed money is not paid, and the list adds up to the total');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of($q$select * from public.cpa_payees('2032-12-01', '2033-12-31')$q$) like 'Not allowed%', 'Staff do not see it');

\echo --- Processor figures: conversion, attrition, dates [U62-19] ---
reset role; set local request.jwt.claims = '';
insert into public.processors (name, visibility) values ('R Rates', 'open');
select g.id as g3, g.processor_id as p3 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'R Rates' \gset
insert into public.merchants (mid, dba_name, program_id, status, live_since, closed_on) select 'A-' || n, 'A ' || n, :'g3', case when n <= 2 then 'closed' else 'active' end, '2030-01-01', case when n <= 2 then '2032-10-01'::date end from generate_series(1, 10) n;
select id as gone from public.merchants where mid = 'A-2' \gset
insert into public.merchants (mid, dba_name, program_id, status, live_since, replaces_id) values ('A-2B', 'A 2', :'g3', 'active', '2032-10-02', :'gone');
insert into public.legal_entities (legal_name) values ('R Rates LLC') returning id as le \gset
insert into public.applications (source_key, legal_entity_id, program_id, dba_name, status, status_on, submitted_on, decided_on, merchant_id, template_id)
select 'ra' || n, :'le', :'g3', 'A ' || n, case when n <= 4 then 'approved' else 'declined' end, '2029-12-10', '2029-12-01', '2029-12-10', case when n = 3 or n = 4 then (select id from public.merchants where mid = 'A-' || n) end, (select id from public.application_templates where program_id is null and active) from generate_series(1, 5) n;
insert into public.deposits (processor_id, period, received_on, amount, reference) values (:'p3', '2033-02-01', '2033-02-25', 90, 'R-D1');
set local role authenticated; set local request.jwt.claims = :'admin2';
create temp table pp on commit drop as select * from public.processor_performance('2033-02-01') where processor = 'R Rates';
select tests.ok((select submitted = 5 and submitted_live_pct = 40.0 from pp where scope = 'month'), '2 of 5 submitted applications are live: 40%');
select tests.ok((select closed = 1 and live = 9 and attrition_pct = 10.0 from pp where scope = 'month'), 'One of ten was lost in a year: 10%. The replaced number is not a lost merchant');
select tests.ok((select deposited = 90 and deposit_on = '2033-02-25' and statement_on is null and gross is null from pp where scope = 'month') and (select deposited is null from pp where scope = 'prior'), 'A deposit without a statement shows its date, and the missing statement stays unknown');

\echo --- One task for each kind of issue [V36] ---
reset role; set local request.jwt.claims = '';
update public.follow_up_rules set enabled = true, backup_id = :'u_admin2' where kind in ('dispute_deadline', 'unanswered_support', 'unreturned_terminal');
insert into public.merchants (mid, dba_name, program_id, status, assigned_to, iso_partner_id) values ('Q-1', 'Q Shop', :'g3', 'active', :'u_staff', :'b') returning id as q1 \gset
insert into public.cases (kind, subject, merchant_id, due_at, assigned_to, dispute_amount) values ('dispute', 'Q chargeback', :'q1', now() + interval '1 hour', :'u_staff', 75) returning id as cd \gset
set local session_replication_role = replica;
insert into public.cases (kind, subject, merchant_id, due_at, assigned_to, created_at, source) values ('support', 'Q mail', :'q1', now() + interval '9 days', :'u_staff', now() - interval '60 days', 'mailbox') returning id as cs \gset
set local session_replication_role = origin;
insert into public.case_events (case_id, kind, body, actor_id, created_at) values (:'cs', 'created', 'Opened', :'u_staff', now() - interval '60 days'), (:'cs', 'assignment', 'Handed over', :'u_staff', now() - interval '59 days');
insert into public.cases (kind, subject, due_at, private, dispute_amount) values ('dispute', 'Q secret chargeback', now() + interval '1 hour', true, 999) returning id as cp \gset
insert into public.terminals (serial, model, status, merchant_id, removed_on) values ('Q-SER-1', 'T1', 'replaced', :'q1', current_date - 200) returning id as tq \gset
select public.run_work_monitors() \g /dev/null
select public.run_work_monitors() \g /dev/null
create temp table q on commit drop as select f.kind, f.private, t.id, t.assigned_to, t.backup_to, t.due_on from public.follow_ups f left join public.tasks t on t.id = f.task_id where f.issue_key in ('dispute:' || :'cd', 'support:' || :'cs', 'terminal:' || :'tq', 'dispute:' || :'cp');
select tests.ok((select count(*) = 3 and bool_and(assigned_to = :'u_staff' and backup_to = :'u_admin2' and due_on is not null) from q where not private), 'A dispute, unanswered mail and an unreturned terminal are one task each, with owner, backup and deadline');
select tests.ok((select count(*) from public.tasks where title like '%terminal Q-SER-1%') = 1, 'Running twice adds no second task');
select tests.ok((select id is null from q where private) and exists (select 1 from public.alerts where dedupe_key = 'issue:dispute:' || :'cp' and audience = 'private'), 'The private dispute makes no task and reaches the designated owner only');
update public.terminals set status = 'returned' where id = :'tq'; update public.cases set status = 'resolved', resolution = 'Won' where id = :'cd';
select public.run_work_monitors() \g /dev/null
select tests.ok((select count(*) from public.follow_ups where issue_key in ('dispute:' || :'cd', 'terminal:' || :'tq') and status = 'cleared') = 2 and (select status from public.follow_ups where issue_key = 'support:' || :'cs') = 'open', 'What is settled clears itself; the unanswered mail stays');

insert into public.case_events (case_id, kind, body, actor_id, created_at) values (:'cs', 'note', 'Answered by phone', :'u_staff', now() - interval '40 days');
select tests.ok(not exists (select 1 from public.core_issues() where issue_key = 'support:' || :'cs'), 'An answer ends the wait');
insert into public.case_events (case_id, kind, body, created_at) values (:'cs', 'message', 'Message from q@example.com', now() - interval '30 days');
select tests.ok(exists (select 1 from public.core_issues() where issue_key = 'support:' || :'cs' and since = (now() - interval '30 days')::date), 'A new message starts it again from that day');

\echo --- Expected, accepted, received: the gap has an owner [X25] ---
select date_trunc('month', current_date - interval '2 months')::date as gm \gset
update public.follow_up_rules set enabled = true, owner_id = :'u_staff' where kind = 'deposit_gap';
select pg_temp.st('gap', 'R Rates', :'gm', '[{"mid":"Q-1","source_line_id":"g1","amount":240}]');
insert into public.deposits (processor_id, period, received_on, amount, reference) values (:'p3', :'gm', current_date, 235, 'R-D2');
set local role authenticated; set local request.jwt.claims = :'owner';
select public.publish_period(:'p3', :'gm') \g /dev/null
reset role; set local request.jwt.claims = '';
update public.residual_imports set control_total = 250 where processor_id = :'p3' and period = :'gm';
select public.run_work_monitors() \g /dev/null
select public.run_work_monitors() \g /dev/null
select tests.ok((select f.confirmed_gap = 5 and t.assigned_to = :'u_staff' and t.due_on is not null and f.detail like '%240%235%' from public.follow_ups f join public.tasks t on t.id = f.task_id where f.issue_key = 'gap:' || :'p3' || ':' || :'gm'), 'Accepted 240, received 235: a $5 gap with an owner and a date');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select expected = 250 and accepted = 240 and received = 235 and gap = 5 from public.daily_figures(:'gm') where processor = 'R Rates'), 'Expected 250, accepted 240 and received 235 stay apart');
select tests.ok((select task_open from public.daily_figures(:'gm') where processor = 'R Rates'), 'The daily page knows a task is open, so no second one is made');

\echo --- Two bills against one approved quote [V14] ---
insert into public.comparisons (name, inputs, results) values ('R quote', '{}', '{}') returning id as cmp \gset
insert into public.bill_checks (comparison_id, schedule_name, period, volumes, expected, billed, bill_ref) values (:'cmp', 'Quote v2', '2033-01-01', '{}', 300, 340, 'January bill, page 2'), (:'cmp', 'Quote v2', '2033-02-01', '{}', 310, 305.50, 'February bill, page 1');
select tests.ok((select array_agg(difference order by period) from public.bill_checks where comparison_id = :'cmp') = array[40, -4.5] and (select sum(difference) filter (where difference > 0) from public.bill_checks where comparison_id = :'cmp') = 40, 'Each bill has its own difference; only the overcharge can be claimed back');
rollback;
\echo Remaining scope tests passed
