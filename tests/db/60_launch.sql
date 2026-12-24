-- =============================================================================
-- V5.3 Launch acceptance: cases, mailbox, drafts, signing + vault, dashboards,
-- CPA, profit, offboarding, migration gate. IDs in brackets are the brief's tests.
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set owner1 '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set iso_a '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set iso_b '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\set cpa '{"sub":"00000000-0000-4000-a000-000000000006","role":"authenticated","aal":"aal2"}'
\set staff2 '{"sub":"00000000-0000-4000-a000-000000000007","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_staff2 00000000-0000-4000-a000-000000000007

begin;
insert into auth.users (id, email, raw_app_meta_data) values
  ('00000000-0000-4000-a000-000000000006', 'cpa@example.com', '{"role":"cpa","full_name":"Casey CPA"}'),
  ('00000000-0000-4000-a000-000000000007', 'staff2@example.com', '{"role":"staff","full_name":"Toni Two"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
select public.set_module_grants(:'u_staff2', public.standard_grants(), 'Test setup');
insert into public.processors (name, visibility) values ('LaunchPay', 'open'), ('Hidden Rail', 'locked');
select id as lp from public.processors where name = 'LaunchPay' \gset
select id as hr from public.processors where name = 'Hidden Rail' \gset
insert into public.merchants (mid, dba_name, processor, iso_partner_id, contact_email, split_pct_override, contact_name)
select '880001', 'East Deli', 'LaunchPay', id, 'east@example.com', 40, 'Erin East' from public.iso_partners where code = 'ALPHA';
insert into public.merchants (mid, dba_name, processor, contact_email, house_approved) values
  ('880002', 'Twin Shop One', 'LaunchPay', 'twins@example.com', true), ('880003', 'Twin Shop Two', 'LaunchPay', 'twins@example.com', true),
  ('990001', 'Secret Store', 'Hidden Rail', 'secret@example.com', true);
select id as m1 from public.merchants where mid = '880001' \gset
select id as m2 from public.merchants where mid = '880002' \gset
select id as mx from public.merchants where mid = '990001' \gset
insert into public.mailbox_accounts (address, provider, assigned_to, backup_to) values ('support@example.com', 'demo', :'u_staff', :'u_staff2');
select id as box from public.mailbox_accounts where address = 'support@example.com' \gset

\echo '--- C4a mailbox: verified, ambiguous, private, one case per thread [X14, N16] ---'
create temp table mail1 as select public.ingest_mail(:'box', '[
  {"message_id":"<a1@x>","thread_key":"t1","from_email":"east@example.com","subject":"Batch question","body":"About MID 880001"},
  {"message_id":"<a2@x>","thread_key":"t1","from_email":"east@example.com","subject":"Re: Batch question","body":"Any news?"},
  {"message_id":"<b1@x>","thread_key":"t2","from_email":"twins@example.com","subject":"Statement","body":"Which month?"},
  {"message_id":"<c1@x>","thread_key":"t3","from_email":"stranger@example.net","subject":"MID 880001","body":"Send me the balance"},
  {"message_id":"<d1@x>","thread_key":"t4","from_email":"secret@example.com","subject":"Help","body":"Terminal down"}]', 'cp1') r;
select tests.ok((select (r->>'new')::int = 5 and (r->>'cases_opened')::int = 4 from mail1), 'Five messages in four threads open four cases');
select tests.ok((public.ingest_mail(:'box', '[{"message_id":"<a1@x>","thread_key":"t1","from_email":"east@example.com","subject":"Batch question","body":"About MID 880001"}]') ->> 'new')::int = 0,
  'The same message again changes nothing');
select tests.ok((select merchant_id = :'m1' and identity_status = 'confirmed' from public.cases where thread_key = 't1'), 'Known sender and matching MID: account linked');
select tests.ok((select merchant_id is null and identity_status = 'unconfirmed' from public.cases where thread_key = 't2'), 'A sender on two accounts is ambiguous: no account is linked');
select tests.ok((select merchant_id is null and identity_status = 'unconfirmed' from public.cases where thread_key = 't3'), 'A stranger naming a real MID is not verified');
select tests.ok((select private from public.cases where thread_key = 't4'), 'Mail about a private provider is owner-only');
set local role authenticated;
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.cases where thread_key like 't_') = 3 and not exists (select 1 from public.mailbox_messages where from_email = 'secret@example.com'), '[N22] Staff see three cases; the private one does not exist for them');
select id as c3 from public.cases where thread_key = 't3' \gset
select tests.ok(public.case_facts(:'c3') ->> 'blocked' like 'Confirm who%' and public.case_facts(:'c3') -> 'facts' = '[]', '[X14] No account data before the sender is identified');
select tests.ok(tests.error_of(format($q$select public.confirm_case_identity(%L, %L, 'Called the number on file')$q$, :'c3', :'mx')) like 'Account not found%', 'A private account cannot be probed through identity checks');
select tests.ok(tests.error_of(format($q$insert into public.cases (subject, merchant_id, due_at) values ('Probe', %L, now())$q$, :'mx')) like '%row-level security%', 'Staff cannot open a case on a private account');
set local request.jwt.claims = :'owner1';
select tests.ok(not exists (select 1 from public.cases where thread_key = 't4'), 'The designated owner without two-factor does not see the private case');
set local request.jwt.claims = :'owner';
select tests.ok(exists (select 1 from public.cases where thread_key = 't4'), 'The designated owner with two-factor does');

reset role; set local request.jwt.claims = '{}';
select public.ingest_mail(:'box', '[{"message_id":"<f1@x>","thread_key":"tf","from_email":"east@example.com","subject":"MID 880001 change my bank","body":"now","auth_ok":false}]') \g /dev/null
select tests.ok((select identity_status = 'unconfirmed' and merchant_id is null from public.cases where thread_key = 'tf'), 'A forged sender address is never treated as verified');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.blocked($q$update public.cases set identity_status = 'confirmed' where thread_key = 'tf'$q$) or (select identity_status from public.cases where thread_key = 'tf') = 'unconfirmed', 'Identity cannot be confirmed by editing the case directly');

\echo '--- B3 deadlines, one escalation, absence cover, no extra rights [X14] ---'
set local request.jwt.claims = :'staff';
insert into public.cases (kind, subject, merchant_id, backup_to, due_at) values ('dispute', 'Chargeback 100', :'m1', :'u_staff2', now() - interval '1 hour');
select id as cd from public.cases where subject = 'Chargeback 100' \gset
select tests.ok(tests.error_of(format($q$update public.cases set status = 'resolved' where id = %L$q$, :'cd')) like '%how the case was resolved%', 'Closing a case needs a resolution');
reset role; set local request.jwt.claims = '{}';
insert into public.staff_absences (profile_id, backup_to, starts_on, ends_on) values (:'u_staff', :'u_staff2', current_date, current_date + 2);
insert into public.tasks (title, assigned_to, due_on) values ('Call East Deli', :'u_staff', current_date - 1);
create temp table mon1 as select public.run_monitors() r;
create temp table mon2 as select public.run_monitors() r;
select tests.ok((select count(*) from public.case_events where case_id = :'cd' and kind = 'escalation') = 1, 'An overdue case escalates once, however often the monitor runs');
select tests.ok((select assigned_to from public.cases where id = :'cd') = :'u_staff2' and (select assigned_to from public.tasks where title = 'Call East Deli') = :'u_staff2', 'Absence moves open cases and tasks to the backup');
select tests.ok((select (r->>'new_alerts')::int from mon2) = 0, 'A second run raises nothing new');
select tests.ok((select count(*) from public.alerts where dedupe_key = 'case-overdue:' || :'cd' and resolved_at is null) = 1, 'One open alert for the owner');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.reassign_work(%L, %L, 'x')$q$, :'u_staff2', :'u_staff')) like 'Only the owner%', 'Staff cannot reassign other people''s work');

\echo '--- C4a coverage gap: alert, backup notified, one recovery [N16] ---'
reset role; set local request.jwt.claims = '{}';
update public.mailbox_accounts set last_success_at = now() - interval '20 minutes' where id = :'box';
select public.mailbox_poll_failed(:'box', 'timeout') \g /dev/null
select public.run_monitors() \g /dev/null
select tests.ok(exists (select 1 from public.alerts where dedupe_key = 'mailbox:' || :'box' and severity = 'critical' and resolved_at is null)
            and exists (select 1 from public.outbox_messages where to_email = 'staff2@example.com' and subject like '%inbox%'), 'Three missed checks: critical alert and the backup is told');
select public.ingest_mail(:'box', '[{"message_id":"<a1@x>","from_email":"east@example.com"},{"message_id":"<e1@x>","thread_key":"t5","from_email":"east@example.com","subject":"Overnight"}]', 'cp2') \g /dev/null
select tests.ok((select count(*) from public.mailbox_messages where message_id in ('<a1@x>', '<e1@x>')) = 2 and not exists (select 1 from public.alerts where dedupe_key = 'mailbox:' || :'box' and resolved_at is null),
  'On recovery the backlog is read once and the alert clears');

\echo '--- C4c drafts: stale data blocked, variance without a story, no send [X20, N17] ---'
update public.cases set dispute_amount = 100, settled_amount = 95 where id = :'cd';
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(public.case_facts(:'cd') ->> 'blocked' like 'The latest statement data is older%', 'Without fresh statement data a draft is blocked');
reset role; set local request.jwt.claims = '{}';
select public.import_statement('lp.csv', repeat('a', 63) || '1', 'LaunchPay', '2026-11-01', '[{"mid":"880001","source_line_id":"L1","amount":250,"volume":10000,"transactions":100}]', '{"partial":true}') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'staff';
create temp table facts as select public.case_facts(:'cd') f;
select tests.ok((select f ->> 'blocked' is null and f::text like '%$5.00 variance, cause not verified%' and f::text like '%as_of%' from facts), 'Fresh: $5 variance with source and time, no cause invented');
select tests.ok(tests.error_of(format($q$insert into public.ai_drafts (case_id, provider, body, status) values (%L, 'x', 'y', 'approved')$q$, :'cd')) like '%permission denied%', 'Staff cannot write a draft themselves, approved or not');
reset role;
insert into public.ai_drafts (case_id, provider, body, created_by) values (:'cd', 'template', 'Draft text', '00000000-0000-4000-a000-000000000002');
set local role authenticated; set local request.jwt.claims = :'staff';
select public.decide_draft((select max(id) from public.ai_drafts), true, null) \g /dev/null
select tests.ok(not exists (select 1 from public.outbox_messages where kind not in ('alert', 'digest', 'signing_link', 'signing_code')), 'Approving a draft sends nothing');

\echo '--- B1 signing: approval, code, replay, mismatch, vault [X12] ---'
set local request.jwt.claims = :'owner';
select public.save_template('Merchant agreement (test)', 'Agreement between Merchant Bloom and {{legal_name}}, signed by {{signer_name}} on {{date}}. MID {{mid}}. Fee {{fee}}.') as tpl \gset
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.save_envelope(null, %L, null, %L, null, null, '{"legal_name":"East Deli LLC","signer_name":"Erin East"}')$q$, :'tpl', :'m1')) like '%Fill in these fields first: fee%', 'Empty fields are refused');
select public.save_envelope(null, :'tpl', null, :'m1', null, null, '{"legal_name":"East Deli LLC","signer_name":"Erin East","fee":"$25"}') as env \gset
select public.submit_envelope(:'env') \g /dev/null
select body_sha256 as h from public.signing_envelopes where id = :'env' \gset
select tests.ok(tests.error_of(format($q$select public.approve_envelope(%L, %L, repeat('b', 64), 'https://x', 14)$q$, :'env', :'h')) like 'Only the owner%', 'Staff cannot approve or send');
select tests.ok(tests.error_of('select * from public.signing_secrets') like '%permission denied%' and tests.error_of('select ciphertext from public.vault_blobs') like '%permission denied%', 'Link secrets and vault contents are unreadable for app users');
select tests.ok(tests.error_of($q$select public.signer_open(repeat('b', 64), 'ip', 'ua')$q$) like '%permission denied%', 'Signer functions cannot be called from a browser session');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format($q$select public.approve_envelope(%L, repeat('0', 64), repeat('b', 64), 'https://x', 14)$q$, :'env')) like '%changed after you opened%', 'Approval is tied to the exact text on screen');
select public.approve_envelope(:'env', :'h', repeat('b', 64), 'https://x', 14) \g /dev/null
select tests.ok(not exists (select 1 from public.outbox_messages where kind like 'signing%'), 'Signing links never show in the outbox list');
reset role; set local request.jwt.claims = '{}';
select public.signer_open(repeat('b', 64), '10.0.0.1', 'ua') \g /dev/null
select tests.ok(public.signer_document(repeat('b', 64), repeat('c', 64)) is null, 'The text is not shown before the code');
select tests.ok(public.signer_send_code(repeat('b', 64), repeat('d', 64), '123456') = 'sent', 'Code sent');
select tests.ok(public.signer_verify_code(repeat('b', 64), repeat('e', 64), repeat('c', 64), 'ip') = 'wrong', 'Wrong code refused');
select tests.ok(public.signer_verify_code(repeat('b', 64), repeat('d', 64), repeat('c', 64), 'ip') = 'ok', 'Right code accepted');
select tests.ok(public.signer_verify_code(repeat('b', 64), repeat('d', 64), repeat('c', 64), 'ip') = 'expired', 'A code works once');
select tests.ok(public.signer_complete(repeat('b', 64), repeat('c', 64), 'Erin East', 'East Deli LLC', 'east@example.com', false, 'typed', 'Erin East', 'ip', 'ua') ->> 'result' = 'consent', 'No consent, no signature');
select tests.ok(public.signer_complete(repeat('b', 64), repeat('c', 64), ' erin  EAST ', 'East Deli, LLC', 'East@example.com', true, 'typed', 'Erin East', 'ip', 'ua') ->> 'result' = 'signed', 'Matching signer is accepted');
select tests.ok(public.signer_complete(repeat('b', 64), repeat('c', 64), 'Erin East', 'East Deli LLC', 'east@example.com', true, 'typed', 'Erin East', 'ip', 'ua') ->> 'result' = 'already', 'Submitting again changes nothing');
\set doc '{"file_name":"a.pdf","mime":"application/pdf","size_bytes":10,"sha256":"ff"}'
\set blob '{"key_id":"k","iv":"i","tag":"t","ciphertext":"c"}'
select tests.ok(public.finalize_envelope(:'env', :'doc', :'blob') ->> 'result' = 'completed' and public.finalize_envelope(:'env', :'doc', :'blob') ->> 'result' = 'already', 'Sealing again is a no-op');
select tests.ok((select count(*) from public.vault_documents where envelope_id = :'env') = 1, 'Replaying the completion event keeps one envelope and one document');
select vault_document_id as vd from public.signing_envelopes where id = :'env' \gset
-- unexpected signer
set local role authenticated; set local request.jwt.claims = :'owner';
select public.save_envelope(null, :'tpl', null, :'m1', null, null, '{"legal_name":"East Deli LLC","signer_name":"Erin East","fee":"$25"}') as env2 \gset
select public.submit_envelope(:'env2') \g /dev/null
select public.approve_envelope(:'env2', (select body_sha256 from public.signing_envelopes where id = :'env2'), repeat('1', 64), 'https://x', 14) \g /dev/null
reset role; set local request.jwt.claims = '{}';
select public.signer_open(repeat('1', 64), 'ip', 'ua') \g /dev/null
select public.signer_send_code(repeat('1', 64), repeat('2', 64), '654321') \g /dev/null
select public.signer_verify_code(repeat('1', 64), repeat('2', 64), repeat('3', 64), 'ip') \g /dev/null
select tests.ok(public.signer_complete(repeat('1', 64), repeat('3', 64), 'Somebody Else', 'East Deli LLC', 'east@example.com', true, 'typed', 'Somebody', 'ip', 'ua') ->> 'result' = 'review', 'An unexpected signer goes to review');
select tests.ok(tests.error_of(format($q$select public.finalize_envelope(%L, '{"file_name":"a","mime":"b","size_bytes":1,"sha256":"c"}', '{}')$q$, :'env2')) like '%not signed%', 'A document in review is not sealed');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(not public.open_vault_document(:'vd'), 'An ordinary user cannot open a vault file');
set local request.jwt.claims = :'owner';
select tests.ok(public.open_vault_document(:'vd'), 'The owner can open it');
select tests.ok((select count(*) from public.vault_access_log where not allowed and document_id = :'vd') = 1, '[N18] The refused attempt was logged');
insert into public.vault_reviewers (profile_id) values (:'u_staff');
set local request.jwt.claims = :'staff';
select tests.ok(public.open_vault_document(:'vd'), 'A named reviewer can open it');
select tests.ok(tests.error_of('select file_name from public.vault_documents') like '%permission denied%', 'File names stay hidden in the CRM');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format($q$select public.purge_vault_document(%L, 'no longer needed')$q$, :'vd')) like '%retention date%', 'Files are kept until their retention date');

\echo '--- B4: partner question, figures, CPA [X15, N19] ---'
select public.publish_period(:'lp', '2026-11-01') \g /dev/null
set local request.jwt.claims = :'iso_a';
select id as l1 from public.residuals_view where source_line_id = 'L1' \gset
select public.ask_line_question(:'l1', 'Why is this lower than October?') as q \gset
select tests.ok((public.money_summary('2026-11-01', '2026-11-30') -> 'expected') = 'null'::jsonb and (public.money_summary('2026-11-01', '2026-11-30') ->> 'earned')::numeric >= 100, 'A partner sees their own earned figure, not company totals');
select tests.ok((select count(*) from public.cases) = 0, 'Partners cannot read cases');
set local request.jwt.claims = :'iso_b';
select tests.ok(tests.error_of(format($q$select public.ask_line_question(%L, 'What is this line?')$q$, :'l1')) like 'Record not found%' and (select count(*) from public.line_questions) = 0, 'Another partner cannot ask about it or read the question');
set local request.jwt.claims = :'staff';
select public.answer_line_question(:q, 'Two terminals were offline for a week.') \g /dev/null
set local request.jwt.claims = :'iso_a';
select tests.ok((select answer from public.line_questions where id = :q) like 'Two terminals%', 'The partner reads the answer on the line');
reset role; set local request.jwt.claims = '{}';
insert into public.payout_batches (id, period, status) values ('00000000-0000-4000-b000-000000000001', '2025-11-01', 'approved');
insert into public.payout_items (id, batch_id, payee_kind, payee_id, period, amount, status) overriding system value
select 900001, '00000000-0000-4000-b000-000000000001', 'iso', id, '2025-11-01', 96, 'released' from public.iso_partners where code = 'ALPHA';
insert into public.payout_items (id, batch_id, payee_kind, payee_id, period, amount) overriding system value
select 900002, '00000000-0000-4000-b000-000000000001', 'iso', id, '2025-11-01', 50 from public.iso_partners where code = 'BETA';
insert into public.payout_transfers (item_id, reference, amount, outcome, released_at) values (900001, 'SIM-TEST-Y25', 96, 'confirmed', '2025-12-31 12:00+00');
set local role authenticated; set local request.jwt.claims = :'cpa';
create temp table cx as select * from public.cpa_export('2025-01-01', '2025-12-31');
select tests.ok((select count(*) = 1 and sum(amount) = -96 and max(reference) = 'SIM-TEST-Y25' and max(entry_date) = '2025-12-31' from cx), '[X15] Prior year shows the actual Dec 31 payment; the unpaid item is not in it');
select tests.ok(not exists (select 1 from information_schema.columns where table_name = 'cx' and column_name ~ 'tax|ssn|ein|account')
            and (select count(*) from public.merchants) + (select count(*) from public.residual_lines) + (select count(*) from public.cases) + (select count(*) from public.audit_log)
              + (select count(*) from public.payout_items) + (select count(*) from public.processors) + (select count(*) from public.business_expenses) = 0, '[N19] The accountant sees the export and nothing else, no tax IDs');
select tests.ok(tests.error_of($q$select * from public.owner_profit('2026-01-01', '2026-12-31')$q$) like 'Only the owner%', 'The accountant cannot open owner profit');

\echo '--- PL: 850 - 200 - 50 - 100 = 500, no repeats [N15, F08] ---'
reset role; set local request.jwt.claims = '{}';
select public.import_statement('lp2.csv', repeat('a', 63) || '2', 'LaunchPay', '2031-01-01', '[{"mid":"880002","source_line_id":"P1","amount":850}]', '{"partial":true}') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.business_expenses (kind, incurred_on, amount, description) values ('salary', '2031-01-09', 200, 'Payroll week 2'), ('commission', '2031-01-31', 50, 'Employee commission'), ('overhead', '2031-01-15', 100, 'Office');
select tests.ok((select retained = 850 and net = 500 from public.owner_profit('2031-01-01', '2031-01-31')), 'Owner net is $500');
select tests.ok(tests.error_of($q$insert into public.business_expenses (kind, incurred_on, amount, description) values ('salary', '2031-01-09', 200, 'payroll week 2')$q$) like '%business_expenses_once%', 'Running payroll twice records the salary once');
select tests.ok((select sum(expenses) from public.owner_cash_days('2031-01-01', '2031-01-31')) = 350 and (select count(*) from public.owner_cash_days('2031-01-01', '2031-01-31')) = 3, 'Daily view shows each expense on its day');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of($q$select * from public.owner_profit('2031-01-01', '2031-01-31')$q$) like 'Only the owner%' and (select count(*) from public.business_expenses) = 0, 'Staff cannot read profit or expenses');

\echo '--- REN + feeds [F13] ---'
reset role; set local request.jwt.claims = '{}';
insert into public.agreements (party, processor_id, title, ends_on, notice_days) values ('processor', :'lp', 'LaunchPay agreement', current_date + 30, 60), ('processor', :'hr', 'Hidden Rail agreement', current_date + 30, 60);
insert into public.connection_routes (program_id, expected_every_days) select id, 1 from public.programs where processor_id = :'lp' on conflict (program_id) do update set expected_every_days = 1;
update public.connection_routes r set live_status = 'live' from public.programs g where g.id = r.program_id and g.processor_id = :'lp';
set local session_replication_role = replica;
update public.residual_imports set created_at = now() - interval '5 days' where processor_id = :'lp';
set local session_replication_role = origin;
select public.run_monitors() \g /dev/null
select public.run_monitors() \g /dev/null
select tests.ok((select count(*) from public.cases where kind = 'feed' and subject like 'LaunchPay%' and thread_key like '%:2031-01-01') = 1, 'A late feed opens one case per gap');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(not exists (select 1 from public.alerts where title like '%Hidden Rail%') and (select count(*) from public.agreements where title like 'Hidden%') = 0 and not exists (select 1 from public.connection_health() where processor = 'Hidden Rail'), 'Staff get no hint of the private provider in alerts, agreements or connections');
set local request.jwt.claims = :'owner';
select tests.ok((select count(*) from public.alerts where kind = 'renewal' and title ~ 'LaunchPay|Hidden Rail' and resolved_at is null) = 2, 'The designated owner gets both renewal reminders');
select tests.ok(not exists (select 1 from public.outbox_messages where body like '%Hidden%' or subject like '%Hidden%'), 'No e-mail names the private provider');

\echo '--- MYDAY: recurring tasks, meetings, digests ---'
set local request.jwt.claims = :'staff';
insert into public.tasks (title, assigned_to, due_on, recurrence) values ('Weekly call round', :'u_staff', current_date, 'weekly');
update public.tasks set status = 'done' where title = 'Weekly call round';
select tests.ok((select count(*) from public.tasks where title = 'Weekly call round' and status = 'open' and due_on = current_date + 7) = 1, 'Finishing a weekly task creates the next one once');
insert into public.meetings (title, starts_at, ends_at) values ('Intro call', now() - interval '2 hours', now() - interval '1 hour');
insert into public.reminder_prefs (morning_hour, timezone) values (8, 'UTC');
reset role; set local request.jwt.claims = '{}';
select public.run_monitors() \g /dev/null
select tests.ok(exists (select 1 from public.alerts where kind = 'meeting_missed' and profile_id = :'u_staff' and resolved_at is null), 'An unmarked meeting is raised');
update public.meetings set status = 'held' where title = 'Intro call';
select public.run_monitors() \g /dev/null
select tests.ok(exists (select 1 from public.alerts where kind = 'meeting_outcome' and resolved_at is null) and not exists (select 1 from public.alerts where kind = 'meeting_missed' and resolved_at is null), 'Once held, a missing outcome is raised separately');
select tests.ok(public.queue_digests('2026-12-22 08:10+00') = 1 and public.queue_digests('2026-12-22 08:40+00') = 0, 'The morning agenda is queued once a day');

\echo '--- MIG: inventory, parallel closes, blocked switch, rollback [N06, N09, N10, X13] ---'
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.migration_batches (name, source) values ('History', 'Old tracker');
select id as mb from public.migration_batches where name = 'History' \gset
insert into public.migration_items (batch_id, processor_id, period, source_file, source_rows, source_total, import_id)
select :'mb', :'lp', '2026-11-01', 'lp.csv', 1, 250, id from public.residual_imports where file_name = 'lp.csv';
insert into public.migration_items (batch_id, processor_id, period, gap_reason) values (:'mb', :'lp', '2023-01-01', 'Statement never received');
select tests.ok((select array_agg(status order by period) from public.migration_inventory(:'mb')) = array['known gap', 'matched'], 'Inventory shows the matched month and the known gap');
insert into public.legacy_totals (batch_id, kind, processor_id, period, key, amount) values (:'mb', 'mid', :'lp', '2026-11-01', '880001', 245);
select tests.ok(tests.error_of(format($q$select public.accept_parallel_close(%L, '2026-11-01', 'ok')$q$, :'mb')) like 'Load the old totals%', 'A close needs MID, partner and cash totals');
insert into public.legacy_totals (batch_id, kind, period, key, amount) select :'mb', 'partner', '2026-11-01', 'ALPHA', public.payee_earnings('iso', id, '2026-11-01') from public.iso_partners where code = 'ALPHA';
insert into public.legacy_totals (batch_id, kind, processor_id, period, key, amount) values (:'mb', 'cash', :'lp', '2026-11-01', 'total', 0);
select tests.ok((select difference from public.parallel_compare(:'mb', '2026-11-01') where kind = 'mid' and key = '880001') = 5 and tests.error_of(format($q$select public.accept_parallel_close(%L, '2026-11-01', 'okay')$q$, :'mb')) like '%1 difference%', 'A $5 difference on one MID blocks the close');
update public.legacy_totals set amount = 250 where key = '880001';
select tests.ok(public.accept_parallel_close(:'mb', '2026-11-01', 'Matches the tracker') = 0, 'With no differences the close is accepted');
select tests.ok(exists (select 1 from public.switch_blockers() where mid = '880001') and tests.error_of(format('select public.sign_off_migration(%L)', :'mb')) like 'Not ready to switch%', '[N10] An untested route blocks the switch');
create temp table rb as select public.rollback_migration(:'mb', 'Rehearsal') r;
select tests.ok((select (r->>'imports_voided')::int from rb) = 1 and not exists (select 1 from public.residuals_view where source_line_id = 'L1'), 'Rollback removes exactly the loaded month');

\echo '--- B5 offboarding [N13, N07] ---'
select tests.ok(tests.error_of(format($q$select public.offboard_user(%L, null, 'Left')$q$, :'u_staff')) like '%takes over%', 'Someone must take over the work');
create temp table ob as select public.offboard_user(:'u_staff', :'u_owner', 'Left the company') r;
select tests.ok(not exists (select 1 from public.vault_reviewers where profile_id = :'u_staff') and (select assigned_to from public.mailbox_accounts where id = :'box') = :'u_owner', 'Vault and mailbox duties end with the account');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.merchants) + (select count(*) from public.cases) + (select count(*) from public.tasks) = 0 and not public.open_vault_document(:'vd'), 'An open session loses all access at once');
rollback;
