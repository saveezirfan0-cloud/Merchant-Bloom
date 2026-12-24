-- V6.6.1 service cases, bank register, payouts after termination, equipment, DocuSign and the workbook. Synthetic records only; everything is rolled back.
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
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('S66 Pay', 'open'), ('S66 Dark', 'locked');
select g.id as g1 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'S66 Pay' \gset
select g.id as g2 from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'S66 Dark' \gset
insert into public.merchants (mid, dba_name, program_id, status) values ('S1', 'S66 One', :'g1', 'active') returning id as m1 \gset
insert into public.merchants (mid, dba_name, program_id, status) values ('S2', 'S66 Two', :'g1', 'active') returning id as m2 \gset
insert into public.merchants (mid, dba_name, program_id, status) values ('S3', 'S66 Hidden', :'g2', 'active') returning id as m3 \gset
create function pg_temp.doc(p_m uuid) returns uuid language sql as $$ insert into public.vault_documents (ref, kind, merchant_id, file_name, mime, size_bytes, sha256, status, private) values ('V-' || substr(md5(random()::text), 1, 8), 'other', p_m, 'x.pdf', 'application/pdf', 10, md5(random()::text) || md5(random()::text), 'verified', false) returning id $$;
select pg_temp.doc(:'m1') as d1, pg_temp.doc(:'m2') as d2 \gset

\echo --- Case templates: copies, gates, exceptions, defaults [CWF-01 to CWF-06, U60-21] ---
select tests.ok((select count(*) from public.case_types) = 45, 'All 45 case types are there');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of($q$select public.save_case_template('{"type_code":"pci","name":"X","tasks":[{"title":"Do it","days":0}]}')$q$) like '%Only the owner%', 'Staff cannot change templates');
set local request.jwt.claims = :'owner';
select public.save_case_template('{"type_code":"pci","name":"PCI check","is_default":true,"tasks":[{"title":"Collect the form","days":0,"required":true,"attachment":true,"instructions":"Ask for the current form","checks":[{"label":"Form is current"},{"label":"Nice to have","required":false}]},{"title":"File it","days":2,"required":true}]}') as t1 \gset
set local request.jwt.claims = :'staff';
select public.open_case(jsonb_build_object('type_code', 'pci', 'subject', 'PCI for One', 'merchant_id', :'m1', 'open_key', 'k1')) as c1 \gset
select tests.ok(public.open_case(jsonb_build_object('type_code', 'pci', 'subject', 'PCI for One', 'merchant_id', :'m1', 'open_key', 'k1')) = :'c1', 'Opening twice gives one case');
select public.open_case(jsonb_build_object('type_code', 'pci', 'subject', 'PCI for Two', 'merchant_id', :'m2')) as c2 \gset
select id as s1 from public.case_tasks where case_id = :'c1' and seq = 1 \gset
select id as s2 from public.case_tasks where case_id = :'c1' and seq = 2 \gset
select id as k1 from public.case_checks where case_task_id = :s1 and seq = 1 \gset
select tests.ok((select due_on = public.eastern_today() from public.case_tasks where id = :s1) and (select due_on = public.eastern_today() + 2 from public.case_tasks where id = :s2), 'Deadlines count calendar days from opening');
select tests.ok(tests.error_of(format($q$select public.case_step(%s, 'done')$q$, :s1)) like '%Form is current%Attach%' and tests.error_of(format($q$select public.case_step(%s, 'done')$q$, :s2)) like '%Finish step 1 first%', 'The missing check, attachment and earlier step are named');
select tests.ok(tests.error_of(format($q$update public.cases set status = 'resolved', resolution = 'Done early' where id = %L$q$, :'c1')) like '%Required steps%', 'The case cannot be closed around them');
select tests.ok(tests.error_of(format($q$select public.case_step(%s, 'exception', 'Customer is in a hurry')$q$, :s1)) like '%Only the owner%', 'Staff cannot allow an exception');
select tests.ok(tests.error_of(format($q$select public.case_step(%s, 'attach', %L)$q$, :s1, :'d2')) like '%another account%', 'Another account''s document is refused');
select public.case_step(:s1, 'check', :'k1'); select public.case_step(:s1, 'attach', :'d1'); select public.case_step(:s1, 'done');
select tests.ok((select count(*) from public.case_tasks where case_id = :'c2' and status = 'open') = 2 and (select count(*) from public.case_checks k join public.case_tasks t on t.id = k.case_task_id where t.case_id = :'c2' and k.done) = 0, 'The other case is untouched');
set local request.jwt.claims = :'owner';
select public.save_case_template('{"type_code":"pci","name":"PCI check","is_default":true,"tasks":[{"title":"New first step","days":1}]}');
select tests.ok((select title from public.case_tasks where case_id = :'c2' and seq = 1) = 'Collect the form' and (select template_choice from public.cases where id = :'c2') like '%v1', 'An open case keeps its own version');
select public.case_step(:s2, 'exception', 'Filed by the processor, ticket 55');
select tests.ok((select status = 'exception' and note like '%ticket 55%' and done_by = :'u_owner' from public.case_tasks where id = :s2) and exists (select 1 from public.case_events where case_id = :'c1' and body like '%exception allowed%'), 'The owner''s exception is recorded with its reason');
set local request.jwt.claims = :'staff';
update public.cases set status = 'resolved', resolution = 'Form filed' where id = :'c1';
select tests.ok(tests.error_of(format($q$update public.cases set status = 'open' where id = %L$q$, :'c1')) like '%Only the owner%', 'Reopening needs the owner');
select tests.ok(tests.error_of(format($q$select public.open_case('{"type_code":"other","subject":"Hello","merchant_id":"%s"}')$q$, :'m1')) like '%no default steps%', 'No default is said plainly');
select public.open_case(jsonb_build_object('type_code', 'other', 'subject', 'Hello', 'merchant_id', :'m1', 'template_id', 'none', 'choice_reason', 'One phone call')) as c3 \gset
select tests.ok((select template_choice from public.cases where id = :'c3') = 'No template: One phone call' and not exists (select 1 from public.case_tasks where case_id = :'c3'), 'and can be opened without steps, with the reason');
set local request.jwt.claims = :'owner';
select public.save_case_template(jsonb_build_object('type_code', 'pci', 'name', 'Special', 'program_id', :'g1', 'is_default', true, 'tasks', '[{"title":"Program step","days":1}]'::jsonb));
select tests.ok((select name from public.case_template_choices('pci', :'m1') where preselected) = 'Special' and (select name from public.case_template_choices('pci', null) where preselected) = 'PCI check', 'The program''s own default wins, the general one covers the rest');
select tests.ok(tests.error_of($q$select public.save_case_template('{"type_code":"pci","name":"Second","is_default":true,"tasks":[{"title":"Do it","days":0}]}')$q$) like '%already has a default%', 'Two defaults are refused');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.open_case('{"type_code":"pci","subject":"Peek","merchant_id":"%s"}')$q$, :'m3')) = 'Merchant not found.', 'A private account does not exist for staff');

\echo --- Bank register [U60-14, U62-16] ---
insert into public.bank_references (merchant_id, purpose, holder, bank_name, last4, external_ref, source, effective_on) values (:'m1', 'settlement', 'S66 One LLC', 'First Test', '1111', 'VAULT-9', 'Bank letter', current_date) returning id as b1 \gset
select tests.ok(tests.error_of(format($q$insert into public.bank_references (merchant_id, purpose, holder, bank_name, last4, external_ref, source, effective_on) values (%L, 'settlement', 'S66 One LLC', 'First Test', '1111', '123456789', 'Letter', current_date)$q$, :'m1')) is not null, 'A full account number is refused');
select tests.ok(tests.error_of(format($q$select public.verify_bank_reference(%L, true, 'Called the bank')$q$, :'b1')) like '%Only the owner%', 'Staff cannot verify');
set local request.jwt.claims = :'owner';
select public.verify_bank_reference(:'b1', true, 'Called the number on file');
insert into public.bank_references (merchant_id, purpose, holder, bank_name, last4, external_ref, source, effective_on) values (:'m1', 'settlement', 'S66 One LLC', 'Second Test', '2222', 'VAULT-10', 'Bank letter', current_date) returning id as b2 \gset
select tests.ok(tests.error_of(format($q$select public.verify_bank_reference(%L, true, 'Called the number')$q$, :'b2')) like '%Someone other%', 'Nobody verifies their own entry');
set local request.jwt.claims = :'admin2';
select public.verify_bank_reference(:'b2', true, 'Called the number on file');
select tests.ok((select string_agg(last4 || status, ',' order by last4) from public.bank_register where party_id = :'m1') = '1111replaced,2222verified', 'The old destination stays in the history');

\echo --- Payout checklist and termination [U60-17, U60-18, U61-08] ---
reset role; set local request.jwt.claims = '';
insert into public.iso_partners (code, name, default_split_pct) values ('S66', 'S66 Partner', 50) returning id as iso \gset
update public.profiles set iso_partner_id = :'iso' where id = '00000000-0000-4000-a000-000000000003';
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status) values ('S9', 'S66 Partner account', :'g1', :'iso', 'active');
select public.import_statement('s66a.csv', md5('s66a') || md5('s66a'), 'S66 Pay', '2033-01-01', '[{"mid":"S9","source_line_id":"a","amount":100}]', '{"partial":true}');
set local role authenticated; set local request.jwt.claims = :'staff';
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name) select 'iso', :'iso', t, t from unnest(array['agreement', 'bank_proof']) t;
insert into public.payee_bank_accounts (payee_kind, payee_id, bank_name, account_last4) values ('iso', :'iso', 'Partner Bank', '3333');
set local request.jwt.claims = :'owner';
select public.verify_payee_document(id, true, null) from public.payee_documents where payee_id = :'iso';
select public.verify_bank_account((select id from public.payee_bank_accounts where payee_id = :'iso'), true, 'Called the partner');
insert into public.payee_requirements (payee_kind, payee_id, doc_type, setting, hidden, reason) values ('iso', :'iso', 'w9', 'required', true, 'Keep the list short');
select tests.ok(public.payee_hold_reasons('iso', :'iso') = '{"missing id","missing w9"}', 'A hidden required item still holds');
select tests.ok(tests.error_of(format($q$insert into public.payee_requirements (payee_kind, payee_id, doc_type, setting, reason) values ('iso', %L, 'agreement', 'optional', 'No need')$q$, :'iso')) is not null, 'The signed agreement cannot be waived');
insert into public.payee_requirements (payee_kind, payee_id, doc_type, setting, reason) values ('iso', :'iso', 'id', 'not_applicable', 'Corporate partner');
insert into public.payee_exceptions (payee_kind, payee_id, doc_type, reason, evidence, expires_on) values ('iso', :'iso', 'w9', 'New form on its way', 'E-mail of today', current_date + 14);
select tests.ok(public.payee_hold_reasons('iso', :'iso') = '{}', 'Not applicable and a dated exception do not hold');
select public.close_payee_period('iso', :'iso', '2033-01-01');
select (public.build_payout_batch('2033-01-01') ->> 'batch_id')::uuid as batch \gset
select public.approve_payout_batch(:'batch');
set local request.jwt.claims = :'staff';
insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name) values ('iso', :'iso', 'agreement', 'new terms');
set local request.jwt.claims = :'owner';
select tests.ok((select status from public.payout_batches where id = :'batch') = 'draft' and public.payee_hold_reasons('iso', :'iso') = '{"replacement agreement waiting for review"}', 'A replaced agreement cancels the approval and holds');
select public.verify_payee_document(id, true, null) from public.payee_documents where payee_id = :'iso' and status = 'pending';
select public.close_partner('iso', :'iso', current_date, 'Contract ended');
select id as tr from public.termination_reviews where payee_id = :'iso' \gset
select id as item from public.payout_items where batch_id = :'batch' \gset
select public.approve_payout_batch(:'batch');
select tests.ok((select not active from public.profiles where id = '00000000-0000-4000-a000-000000000003') and tests.error_of(format('select public.release_payout_item(%s)', :item)) like '%decision for this month is "pending"%', 'The login ends at once and the unpaid $50 waits for a decision');
select tests.ok(tests.error_of(format($q$select public.decide_termination(%s, 'do_not_pay', '', '', current_date)$q$, :tr)) like '%reason%', 'No decision without a reason');
select public.decide_termination(:tr, 'pay', 'Earned before the end date', 'Agreement section 9', current_date);
select tests.ok((select status from public.payout_batches where id = :'batch') = 'draft', 'The decision needs a fresh approval');
select public.approve_payout_batch(:'batch');
select tests.ok((public.release_payout_item(:item) ->> 'repeat')::boolean = false, 'Released once, simulated');
select tests.ok((public.release_payout_item(:item) ->> 'repeat')::boolean, 'and not twice');
reset role; set local request.jwt.claims = '';
select public.import_statement('s66b.csv', md5('s66b') || md5('s66b'), 'S66 Pay', '2033-02-01', '[{"mid":"S9","source_line_id":"b","amount":60}]', '{"partial":true}');
set local role authenticated; set local request.jwt.claims = :'owner';
select public.close_payee_period('iso', :'iso', '2033-02-01');
select tests.ok((select count(*) = 2 and count(*) filter (where decision = 'pending') = 1 from public.termination_reviews where payee_id = :'iso'), 'A later receipt opens its own review; nothing is forfeited by default');

\echo --- Equipment [U60-24] ---
set local request.jwt.claims = :'staff';
insert into public.terminals (serial, model, status, custody) values ('S66-A', 'T-One', 'stock', 'company') returning id as ta \gset
insert into public.terminals (serial, model, status, custody) values ('S66-B', 'T-One', 'stock', 'company') returning id as tb \gset
select public.move_terminal(:'ta', 'shipped', current_date, :'m1', 'UPS', '1Z-TEST'); select public.move_terminal(:'ta', 'installed', current_date);
select public.move_terminal(:'tb', 'shipped', current_date, :'m1'); select public.move_terminal(:'tb', 'installed', current_date);
select public.move_terminal(:'ta', 'replaced', current_date, null, null, null, 'Screen failed', :'tb');
select tests.ok((select installed = 1 and outstanding = 1 and stock = 0 from public.equipment_summary() where model = 'T-One'), 'One in use, one still to come back');
select tests.ok(tests.error_of(format($q$select public.move_terminal(%L, 'installed', current_date, %L)$q$, :'tb', :'m2')) is not null, 'A device in use cannot jump to another account');
insert into public.terminal_costs (terminal_id, merchant_id, kind, amount, incurred_on, source_ref) values (:'ta', :'m1', 'device', 300, current_date, 'INV-1'), (:'ta', :'m1', 'freight', 20, current_date, 'INV-1'), (:'ta', :'m1', 'equipment_clawback', 120, current_date, 'CB-1'), (:'ta', :'m1', 'merchant_payment', 50, current_date, 'PAY-1');
select tests.ok(tests.error_of(format($q$insert into public.terminal_costs (terminal_id, kind, amount, incurred_on, source_ref) values (%L, 'device', 300, current_date, 'INV-1')$q$, :'ta')) is not null, 'The same invoice cannot be charged twice');
set local request.jwt.claims = :'owner';
update public.terminal_costs set disputed = true, dispute_note = 'Merchant disputes it' where source_ref = 'PAY-1';
select tests.ok((select cost = 320 and recovered = 120 and unrecovered = 200 and disputed = 50 from public.equipment_summary() where model = 'T-One'), '$320 spent, $120 recovered, $50 disputed and not counted');
select public.move_terminal(:'ta', 'returned', current_date); select public.move_terminal(:'ta', 'stock', current_date);
select tests.ok((select count(*) from public.terminal_moves where terminal_id = :'ta') = 6 and (select merchant_id is null from public.terminals where id = :'ta'), 'Back in stock with its whole history');

\echo --- DocuSign packages [DS01, DS02, DS04 to DS07, DS09 to DS12, U58-15, U60-16, U61-07] ---
select public.save_ds_template('{"name":"Processing agreement","kind":"processing_agreement","external_id":"tpl-1","sensitive":true,"needs_company_signer":true,"fields":[{"key":"legal_name","label":"Legal name","required":true},{"key":"tax_id","label":"Tax ID"}]}') as tp1 \gset
select public.save_ds_template('{"name":"W-9 request","kind":"w9_request","external_id":"tpl-2","sensitive":false,"fields":[]}') as tp2 \gset
create function pg_temp.pack(p_m uuid, p_t uuid, p_x jsonb default '{}') returns uuid language sql as $$ select public.ds_save(jsonb_build_object('title', 'S66 pack', 'link_kind', 'merchant', 'link_id', p_m, 'expires_on', current_date + 30, 'documents', jsonb_build_array(jsonb_build_object('template_id', p_t, 'prefill', '{"legal_name":"S66 One LLC"}'::jsonb)), 'recipients', '[{"name":"Olga Owner","email":"olga@example.com"},{"name":"Pat Partner","email":"pat@example.com"},{"name":"Vera Company","email":"vera@example.com","role":"company_signer","routing":"2"}]'::jsonb) || p_x) $$;
grant execute on all functions in schema pg_temp to public;
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.save_ds_template('{"name":"X","kind":"nda","external_id":"abc"}')$q$)) like '%designated owner%', 'Staff cannot change templates');
select tests.ok(tests.error_of(format('select pg_temp.pack(%L, %L)', :'m3', :'tp1')) = 'Record not found.', 'No package on a private account');
select pg_temp.pack(:'m1', :'tp1', '{"recipients":[{"name":"Olga Owner","email":"olga@example.com"}]}') as e0 \gset
select tests.ok(tests.error_of(format('select public.ds_submit(%L)', :'e0')) like '%company has to sign%', 'Both sides have to sign');
select tests.ok(tests.error_of(format($q$select pg_temp.pack(%L, %L, '{"recipients":[{"name":"No Mail"}]}')$q$, :'m1', :'tp1')) like '%valid email%', 'A missing e-mail is refused');
select pg_temp.pack(:'m1', :'tp1') as e1 \gset
select tests.ok(public.ds_submit(:'e1') = 'pending_approval', 'A financial agreement waits for approval');
select tests.ok(tests.error_of(format('select public.ds_begin_send(%L, public.ds_hash(%L))', :'e1', :'e1')) like '%do not have permission%', 'Staff without a named send right cannot send');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select public.ds_begin_send(%L, public.ds_hash(%L))', :'e1', :'e1')) like '%not ready%', 'and nobody can before approval');
set local request.jwt.claims = :'admin2';
select tests.ok(tests.error_of(format('select public.ds_approve(%L, public.ds_hash(%L))', :'e1', :'e1')) like '%designated owner%', 'An administrator cannot approve it either');
set local request.jwt.claims = :'owner';
select public.ds_hash(:'e1') as h1 \gset
select public.ds_approve(:'e1', :'h1');
select tests.ok(tests.error_of(format('select public.ds_begin_send(%L, %L)', :'e1', :'h1')) like '%not connected%', 'Without a connected account nothing goes out');
update public.ds_settings set enabled = true, account_ref = 'acct-test', allowance = 2, used = 0, warn_at = 0;
select pg_temp.pack(:'m1', :'tp1', jsonb_build_object('id', :'e1', 'message', 'Changed')); 
select tests.ok((select status = 'draft' and approved_hash is null from public.ds_envelopes where id = :'e1'), 'Any change cancels the approval');
select public.ds_submit(:'e1'); select public.ds_hash(:'e1') as h1 \gset
select public.ds_approve(:'e1', :'h1');
reset role;
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(public.ds_begin_send(:'e1', :'h1') = '{"go": true}' and public.ds_begin_send(:'e1', :'h1') ->> 'go' = 'false', 'A double click sends once');
reset role; set local request.jwt.claims = '';
select public.ds_sent(:'e1', null, 'timeout', false);
select tests.ok((select status from public.ds_envelopes where id = :'e1') = 'sending', 'An unclear answer does not allow a second send');
select public.ds_sent(:'e1', 'env-1');
select tests.ok(public.ds_event('env-1', 'someone-else', 'sandbox', 'x1', 'completed', now()) = 'wrong_account' and public.ds_event('env-404', 'acct-test', 'sandbox', 'x1', 'completed', now()) = 'unknown_envelope', 'Events from another account or for an unknown envelope change nothing');
select public.ds_event('env-1', 'acct-test', 'sandbox', 'k1', 'signed', now(), 'olga@example.com');
select tests.ok(public.ds_event('env-1', 'acct-test', 'sandbox', 'k1', 'signed', now(), 'olga@example.com') = 'duplicate' and (select status from public.ds_envelopes where id = :'e1') = 'partly_signed', 'One of three signed is not signed; a repeat is ignored');
select tests.ok(public.ds_event('env-1', 'acct-test', 'sandbox', 'k2', 'delivered', now(), 'olga@example.com') = 'recorded' and (select status from public.ds_recipients where envelope_id = :'e1' and position = 1) = 'signed', 'A late "viewed" does not move it back');
select tests.ok(public.ds_event('env-1', 'acct-test', 'sandbox', 'k3', 'completed', now()) = 'recorded' and (select status from public.ds_envelopes where id = :'e1') = 'partly_signed', '"Completed" is not believed while signers are missing');
select public.ds_event('env-1', 'acct-test', 'sandbox', 'k4', 'signed', now(), 'pat@example.com'); select public.ds_event('env-1', 'acct-test', 'sandbox', 'k5', 'signed', now(), 'vera@example.com'); select public.ds_event('env-1', 'acct-test', 'sandbox', 'k6', 'completed', now());
select tests.ok((select status = 'completed' and filing = 'waiting' from public.ds_envelopes where id = :'e1'), 'Signed by everyone, filing still open');
select public.ds_filed(:'e1', null, 'Vault unavailable'); select public.run_work_monitors(); select public.run_work_monitors();
select tests.ok((select filing from public.ds_envelopes where id = :'e1') = 'failed' and (select count(*) from public.follow_ups where kind = 'signing' and issue_key = 'sign:' || :'e1' || ':filing') = 1, 'A vault failure is one follow-up');
select tests.ok(tests.error_of(format($q$select public.ds_filed(%L, '[{"part":"document","position":1,"vault_document_id":"%s","sha256":"x"}]')$q$, :'e1', :'d1')) like '%certificate%', 'Without the certificate it is not filed');
insert into public.vault_blobs (document_id, key_id, iv, tag, ciphertext) values (:'d1', 'k', 'i', 't', 'c'), (:'d2', 'k', 'i', 't', 'c');
select public.ds_filed(:'e1', jsonb_build_array(jsonb_build_object('part', 'document', 'position', 1, 'vault_document_id', :'d1', 'sha256', (select sha256 from public.vault_documents where id = :'d1')), jsonb_build_object('part', 'certificate', 'vault_document_id', :'d2', 'sha256', (select sha256 from public.vault_documents where id = :'d2'))));
select public.run_work_monitors();
select tests.ok((select filing from public.ds_envelopes where id = :'e1') = 'filed' and (select status from public.follow_ups where issue_key = 'sign:' || :'e1' || ':filing') = 'cleared', 'Filed after recovery, and the follow-up clears');
select tests.ok((select count(*) from public.alerts where dedupe_key = 'ds-done:' || :'e1') = 1, 'and one alert says it is signed and filed [DS11]');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format($q$select public.ds_authorize(%L, 'void', 'Wrong terms')$q$, :'e1')) like '%completed agreement stays%', 'A completed agreement cannot be voided');
set local request.jwt.claims = :'staff';
select pg_temp.pack(:'m2', :'tp2') as e2 \gset
select tests.ok(public.ds_submit(:'e2') = 'ready', 'A standard request needs no approval');
set local request.jwt.claims = :'owner';
select public.ds_begin_send(:'e2', public.ds_hash(:'e2'));
reset role; set local request.jwt.claims = '';
select public.ds_sent(:'e2', 'env-2'); select public.ds_event('env-2', 'acct-test', 'sandbox', 'q1', 'declined', now(), 'olga@example.com', 'Wrong name'); select public.run_work_monitors(); select public.run_work_monitors();
select tests.ok((select count(*) from public.tasks t join public.follow_ups f on f.task_id = t.id where f.issue_key = 'sign:' || :'e2' || ':declined' and t.protected) = 1, 'A decline is one protected task');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.ds_authorize(%L, 'void', 'Wrong terms')$q$, :'e2')) is not null, 'Staff cannot void');
select pg_temp.pack(:'m2', :'tp2') as e3 \gset
select public.ds_submit(:'e3');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select public.ds_begin_send(%L, public.ds_hash(%L))', :'e3', :'e3')) like '%allowance is used up%', 'An exhausted allowance stops the next send');
update public.ds_settings set allowance = null;
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format('select public.ds_begin_send(%L, public.ds_hash(%L), true)', :'e3', :'e3')) is not null, 'An unknown allowance needs the owner');
select tests.ok(tests.error_of(format($q$select public.ds_payload(%L)$q$, :'e3')) is not null, 'The server payload is not callable from a browser');
set local request.jwt.claims = :'isob';
select tests.ok((select count(*) from public.ds_envelopes) + (select count(*) from public.ds_recipients) + (select count(*) from public.bank_register) + (select count(*) from public.case_tasks) + (select count(*) from public.sheet_rows) = 0, 'A partner sees none of this');

\echo --- Company workbook [U60-23] ---
reset role; set local request.jwt.claims = '';
insert into public.sheet_sources (name, file_ref, tab, key_column, columns, enabled) values ('S66 Book', 'file-ref', 'Accounts', 'MID', array['Name', 'Status', 'Note'], true) returning id as src \gset
select public.stage_sheet(:'src', '[{"MID":"S1","Name":"One","Status":"Open","Note":"SSN 123-45-6789","Secret":"x"},{"MID":"S2","Name":"Two","Status":"Open"},{"MID":"S3","Name":"Hidden","Status":"Open"}]');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.sheet_rows where source_id = :'src') = 2 and (select incoming ->> 'Note' like '%withheld%' and not incoming ? 'Secret' from public.sheet_rows where source_id = :'src' and row_key = 'S1'), 'Only approved columns arrive, protected numbers are withheld, private rows stay hidden');
select id as r1 from public.sheet_rows where source_id = :'src' and row_key = 'S1' \gset
select public.decide_sheet_row(:r1, 'comment', '{"comment":"Call on Monday"}');
select tests.ok(tests.error_of(format($q$select public.decide_sheet_row(%s, 'accept')$q$, :r1)) like '%Only the owner%', 'Staff comment, the owner accepts');
set local request.jwt.claims = :'owner';
select public.decide_sheet_row(id, 'accept') from public.sheet_rows where source_id = :'src'; select public.decide_sheet_row(:r1, 'edit', '{"Status":"On hold"}');
reset role; set local request.jwt.claims = '';
select public.stage_sheet(:'src', '[{"MID":"S1","Name":"One","Status":"Open","Note":"SSN 123-45-6789"},{"MID":"S2","Name":"Two","Status":"Open"}]');
select tests.ok((select state = 'accepted' and current ->> 'Status' = 'On hold' and comment = 'Call on Monday' from public.sheet_rows where id = :r1) and (select state from public.sheet_rows where source_id = :'src' and row_key = 'S3') = 'missing', 'A refresh keeps the correction and comment; a vanished row is flagged, not deleted');
select public.stage_sheet(:'src', '[{"MID":"S1","Name":"One","Status":"Closed"},{"MID":"S2","Name":"Two B","Status":"Open"}]');
select tests.ok((select state from public.sheet_rows where id = :r1) = 'conflict' and (select state from public.sheet_rows where source_id = :'src' and row_key = 'S2') = 'changed', 'A sheet change to a corrected cell is a conflict');
select public.stage_sheet(:'src', '[{"MID":"S1","Name":"One"},{"MID":"S1","Name":"Again"}]');
select tests.ok((select last_error like '%share the same%' from public.sheet_sources where id = :'src') and (select count(*) from public.sheet_rows where source_id = :'src') = 3, 'Duplicate keys stage nothing and raise a warning');
set local role authenticated; set local request.jwt.claims = :'owner';
select public.decide_sheet_row(:r1, 'accept'); select public.decide_sheet_row(:r1, 'rollback', '{"version":2}');
select tests.ok((select current ->> 'Status' = 'On hold' and version = 4 from public.sheet_rows where id = :r1), 'An earlier version can be restored, as a new version');
\echo --- The log and the restore check cover all of it [U58-02, X11] ---
reset role; set local request.jwt.claims = '';
insert into public.legal_entities (legal_name) values ('S66 Shell LLC') returning id as le \gset
insert into public.applications (program_id, dba_name, source_key, legal_entity_id, template_id) values (:'g2', 'S66 Secret application', 's66-secret', :'le', (select id from public.application_templates where program_id is null limit 1)) returning id as ap \gset
insert into public.bank_references (merchant_id, purpose, holder, bank_name, last4, external_ref, source, effective_on) values (:'m3', 'settlement', 'S66 Hidden LLC', 'Third Test', '9876', 'VAULT-11', 'Bank letter', current_date);
insert into public.terminals (serial, model, status, merchant_id, custody) values ('S66-HID', 'T-One', 'installed', :'m3', 'merchant') returning id as th \gset
insert into public.terminal_costs (terminal_id, kind, amount, incurred_on, source_ref) values (:'th', 'device', 1, current_date, 'S66-HIDDEN-INV');
delete from public.terminal_costs where terminal_id = :'th'; delete from public.terminal_moves where terminal_id = :'th'; delete from public.terminals where id = :'th';
select tests.ok((select count(*) from public.audit_log where concat(old_data, new_data) ~ 'S66 Secret|S66 Hidden|S66-HID' and not private) = 0 and (select count(*) from public.audit_log where concat(old_data, new_data) ~ 'S66 Secret|S66 Hidden|S66-HID') >= 5, 'Every change to a private record is private in the log too');
select tests.ok(not exists (select 1 from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname not in (select table_name from public.data_manifest()) and c.relname not in ('job_heartbeats', 'rate_limit_hits', 'signing_secrets', 'profiles', 'invitations')), 'The restore check counts every table');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(exists (select 1 from public.audit_log where table_name = 'bank_references'), 'Staff with the money module see its history');
set local request.jwt.claims = :'owner';
select public.set_module_grants(:'u_staff', '{"merchants":["view"]}', 'Merchants only', null);
set local request.jwt.claims = :'staff';
select tests.ok(not exists (select 1 from public.audit_log where table_name in ('bank_references', 'rate_schedules', 'payout_batches')) and (select count(*) from public.bank_register) + (select count(*) from public.ds_envelopes) + (select count(*) from public.case_tasks) = 0, 'and without it neither the records nor the history');
rollback;
\echo Service tests passed
