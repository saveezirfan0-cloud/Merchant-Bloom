-- V6.6.1 applications, eligibility, live status, lost revenue and the digest. Synthetic records only; everything is rolled back.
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
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
update public.ops_settings set case_owner = :'u_staff', backup_person = :'u_admin2';
insert into public.processors (name, visibility) values ('V66 Card Co', 'open'), ('V66 ACH Co', 'open'), ('V66 Dark Co', 'locked');
select g.id as g_card, g.processor_id as p_card from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'V66 Card Co' \gset
select g.id as g_ach from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'V66 ACH Co' \gset
select g.id as g_dark from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'V66 Dark Co' \gset
update public.connection_routes set live_status = 'pending' where program_id in (:'g_card', :'g_ach', :'g_dark');
create function pg_temp.app(p_ent uuid, p_site uuid, p_prog uuid, p_name text, p_extra jsonb default '{}') returns uuid language sql as $$ select (public.create_application(jsonb_build_object('legal_entity_id', p_ent, 'site_id', p_site, 'program_id', p_prog, 'dba_name', p_name) || p_extra) ->> 'id')::uuid $$;
create function pg_temp.fill(p jsonb) returns jsonb language sql as $$ select jsonb_object_agg(key, jsonb_build_object('v', value #>> '{}')) from jsonb_each(p) $$;
grant execute on all functions in schema pg_temp to public;

\echo --- Two applications for one location, an import sent twice [U58-05, U58-07] ---
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.legal_entities (legal_name, entity_type, street, city, state, postal_code) values ('V66 Bistro LLC', 'llc', '5 Legal Way', 'Albany', 'NY', '12207') returning id as ent \gset
select public.create_site(:'ent', '{"name":"Bistro","street":"7 Lark St","city":"Albany","state":"NY","postal_code":"12210"}') ->> 'id' as site \gset
select public.create_site(:'ent', '{"name":"Bistro mail","street":"PO Box 44","city":"Albany","postal_code":"12201"}') ->> 'id' as pobox \gset
set local request.jwt.claims = :'staff';
select pg_temp.app(:'ent', :'site', :'g_card', 'V66 Bistro', '{"source_key":"sheet:41"}') as a1 \gset
select tests.ok(pg_temp.app(:'ent', :'site', :'g_card', 'V66 Bistro', '{"source_key":"sheet:41"}') = :'a1', 'The same import row is the same application');
select pg_temp.app(:'ent', :'site', :'g_ach', 'V66 Bistro', '{"product":"ach"}') as a2 \gset
select tests.ok(:'a1' <> :'a2' and (select count(distinct legal_entity_id) from public.applications where id in (:'a1', :'a2')) = 1, 'Card and ACH are two applications of one legal entity');
select tests.ok(tests.error_of(format($q$select pg_temp.app(%L, %L, %L, 'V66 Bistro')$q$, :'ent', :'site', :'g_card')) like '%already covers this location%', 'A duplicate is refused');
select tests.ok(tests.error_of(format($q$select pg_temp.app(%L, %L, %L, 'V66 Bistro', '{"duplicate_reason":"Second counter"}')$q$, :'ent', :'site', :'g_card')) like '%Only the owner%', 'and staff cannot wave it through');
select tests.ok(tests.error_of(format($q$select pg_temp.app(%L, null, %L, 'Peek')$q$, :'ent', :'g_dark')) = 'Program not found.', 'A private program does not exist for staff');

\echo --- The form: provenance, mixes, blanks, raw numbers [U58-13, U60-10, U60-11, U62-11, U62-12, U63-08] ---
select tests.ok((select data -> 'legal_name' ->> 'src' = 'Legal entity' and data -> 'site_street' ->> 'v' = '7 Lark St' and data -> 'legal_street' ->> 'v' = '5 Legal Way' from public.applications where id = :'a1'), 'Known details are filled in with their source; legal and site addresses stay apart');
select tests.ok(tests.error_of(format($q$select public.save_application(%L, 1, '{"tax_ref":{"v":"12-3456789"}}')$q$, :'a1')) like '%looks like a tax%', 'A tax number is refused, a vault reference is expected');
select public.save_application(:'a1', 1, pg_temp.fill('{"tax_ref":"V-1001","industry":"Restaurant","mcc":"5812","monthly_volume":"125000000","monthly_count":"1200","average_ticket":"30","high_ticket":"400","entry_swiped":"70","entry_keyed":"20","entry_online":"10","channel_store":"70","channel_web":"20","channel_phone":"15","channel_other":"0","third_party":"yes"}') || '{"website":{"s":"not_applicable"},"chargeback_pct":{"s":"unknown"}}');
create temp table chk on commit drop as select * from public.check_application(:'a1');
select tests.ok((select problem from chk where field = 'mix:sales_channel') like '%105%' and not exists (select 1 from chk where field = 'mix:card_entry'), 'A 105% mix is refused while the other mix at 100% passes on its own');
select tests.ok(exists (select 1 from chk where field = 'third_party_details') and not exists (select 1 from chk where field = 'website') and exists (select 1 from chk where field = 'chargeback_pct' and not blocking), 'A yes needs details; not applicable, unknown and missing are different things');
select tests.ok(exists (select 1 from chk where field = 'signer') and exists (select 1 from chk where field = 'proof:bank_proof' and problem = 'Missing') and exists (select 1 from chk where field = 'eligibility'), 'Signer, proofs and the eligibility review are required');
select tests.ok(tests.error_of(format($q$select public.save_application(%L, 1, '{}')$q$, :'a1')) like '%newer version%', 'An old copy cannot overwrite a newer one');
select public.save_application(:'a1', 2, pg_temp.fill('{"channel_phone":"-5","third_party_details":"Online ordering company sees card numbers"}'));
select tests.ok(exists (select 1 from public.check_application(:'a1') where field = 'channel_phone' and problem = 'Cannot be negative'), 'A negative percentage is refused');
select public.save_application(:'a1', 3, pg_temp.fill('{"channel_phone":"10"}'));
select tests.ok(not exists (select 1 from public.check_application(:'a1') where field like 'mix:%'), 'Corrected to 100% it passes');
select tests.ok((select count(*) from public.application_versions where application_id = :'a1') = 4, 'Every version is kept');

\echo --- Proofs belong to the applicant and are current [U58-14] ---
reset role; set local request.jwt.claims = '';
insert into public.merchants (mid, dba_name, program_id, legal_entity_id) values ('V66-OLD', 'V66 Bistro old', :'g_card', :'ent') returning id as mold \gset
insert into public.merchants (mid, dba_name, program_id) values ('V66-ELSE', 'V66 Somebody else', :'g_card') returning id as melse \gset
create function pg_temp.doc(p_m uuid, p_exp date, p_status text) returns uuid language sql as $$ insert into public.vault_documents (ref, kind, merchant_id, file_name, mime, size_bytes, sha256, status, expires_on, private) values ('V-' || substr(md5(random()::text), 1, 8), (select substring(pg_get_constraintdef(oid) from '''([a-z_0-9]+)''') from pg_constraint where conrelid = 'public.vault_documents'::regclass and conname like '%kind%' limit 1), p_m, 'x.pdf', 'application/pdf', 10, md5(random()::text) || md5(random()::text), p_status, p_exp, false) returning id $$;
select pg_temp.doc(:'mold', '2020-01-01', 'verified') as d_old, pg_temp.doc(:'melse', null, 'verified') as d_else, pg_temp.doc(:'mold', null, 'verified') as d_ok, pg_temp.doc(:'mold', null, 'verified') as d_id \gset
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.attach_proof(%L, 'bank_proof', %L)$q$, :'a1', :'d_old')) like '%expired%', 'An expired bank proof is refused');
select tests.ok(tests.error_of(format($q$select public.attach_proof(%L, 'id', %L)$q$, :'a1', :'d_else')) like '%belongs to someone else%', 'So is another company''s document');
select public.attach_proof(:'a1', 'bank_proof', :'d_ok'); select public.attach_proof(:'a1', 'id', :'d_id');
insert into public.contacts (full_name, email) values ('Sam Signer', 'sam@example.com') returning id as signer \gset
insert into public.contact_links (contact_id, link_kind, link_id, role) values (:'signer', 'application', :'a1', 'signer');
set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.applications) + (select count(*) from public.application_proofs) + (select count(*) from public.application_list) = 0, 'An ISO sees no applications or proofs');

\echo --- Manual eligibility [U60-13, U61-09] ---
set local request.jwt.claims = :'owner';
insert into public.program_rules (program_id, kind, mode, value, source_ref, evidence_on, expires_on) values
  (:'g_card', 'state', 'block', 'CA, WA', 'Schedule A p.2', '2026-10-01', null), (:'g_card', 'channel', 'block', 'channel_web', 'Schedule A p.3', '2026-10-01', null),
  (:'g_card', 'mcc', 'allow', '5812,5814', 'Schedule A p.4', '2026-10-01', '2026-11-01'), (:'g_card', 'max_chargeback_pct', 'limit', '1', 'Schedule A p.5', '2026-10-01', null), (:'g_card', 'license', 'require', 'Liquor license', 'Schedule A p.6', '2026-10-01', null);
set local request.jwt.claims = :'staff';
create temp table elig on commit drop as select * from public.check_eligibility(:'a1');
select tests.ok((select result from elig where kind = 'state') = 'ok' and (select result from elig where kind = 'channel') = 'restricted' and (select result from elig where kind = 'license') = 'restricted', 'Allowed state, blocked channel and missing license are told apart');
select tests.ok((select result from elig where kind = 'mcc') = 'unknown' and (select result from elig where kind = 'max_chargeback_pct') = 'unknown', 'Expired evidence and unknown chargebacks are unknown, not allowed');
select tests.ok(tests.error_of(format($q$select public.review_eligibility(%L, 4, 'suitable', 'Looks fine')$q$, :'a1')) like '%Only the owner can accept%', 'Staff cannot accept a restriction');
set local request.jwt.claims = :'owner';
select public.review_eligibility(:'a1', 4, 'suitable', 'Processor confirmed web orders in writing');

\echo --- Approval, submission, milestones [U58-06, U58-15, U60-08, U60-09, U62-07] ---
select public.move_application(:'a1', 'pre_submitted');
select tests.ok(tests.error_of(format($q$select public.move_application(%L, 'submitted', null, null, 'R-1')$q$, :'a1')) like '%owner has to approve%', 'Nothing is submitted without approval');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format('select public.approve_application(%L, 4)', :'a1')) like '%Only the owner%', 'Staff cannot approve');
set local request.jwt.claims = :'owner';
select public.approve_application(:'a1', 4);
update public.contact_links set effective_to = current_date where contact_id = :'signer' and link_id = :'a1';
select tests.ok((select approved_version is null from public.applications where id = :'a1'), 'Changing the signer cancels the approval');
insert into public.contact_links (contact_id, link_kind, link_id, role) values (:'signer', 'application', :'a1', 'signer');
select public.approve_application(:'a1', 4);
select public.save_application(:'a1', 4, pg_temp.fill('{"average_ticket":"31"}'), 'New ticket size');
select tests.ok((select approved_version is null and version = 5 from public.applications where id = :'a1'), 'Changing a figure cancels it too');
select public.review_eligibility(:'a1', 5, 'suitable', 'Unchanged conditions'); select public.approve_application(:'a1', 5);
select tests.ok(tests.error_of(format($q$select public.move_application(%L, 'submitted')$q$, :'a1')) like '%receipt%', 'A submission needs the processor''s receipt');
select tests.ok(public.move_application(:'a1', 'submitted', null, null, 'R-1') and not public.move_application(:'a1', 'submitted', null, null, 'R-1'), 'A repeated step does nothing');
select tests.ok((select count(*) from public.application_events where application_id = :'a1' and to_status = 'submitted') = 1, 'and is recorded once');
select tests.ok(tests.error_of(format($q$select public.move_application(%L, 'draft')$q$, :'a1')) like '%cannot go from%', 'It cannot go backwards');
select tests.ok(tests.error_of(format($q$select public.save_application(%L, 5, '{}')$q$, :'a1')) like '%cannot be edited%', 'What was submitted stays as it was');
select public.move_application(:'a1', 'approved');
select tests.ok((select account_state from public.application_list where id = :'a1') = 'pending_issuance', 'Approved without a MID is pending issuance');
select tests.ok(tests.error_of(format($q$select public.register_account('{"application_id":"%s","mid":"000777"}')$q$, :'a1')) like '%proof that this MID%', 'A MID needs proof of issuance');
select public.register_account(format('{"application_id":"%s","mid":"000777","issuance_ref":"Welcome letter 7"}', :'a1')::jsonb) as macc \gset
select tests.ok((select mid from public.merchants where id = :'macc') = '000777' and (select account_state from public.application_list where id = :'a1') = 'approved_not_live', 'Issued is still not live');
select tests.ok(tests.error_of(format($q$update public.merchants set live_since = current_date where id = %L$q$, :'macc')) like '%Record activity%', 'Nobody can just tick live');
select public.record_milestone(:'macc', 'first_transaction', current_date, 'Gateway receipt 55');
select tests.ok((select account_state from public.application_list where id = :'a1') = 'live' and (select count(*) from public.account_milestones where merchant_id = :'macc') = 1, 'A first sale makes it live; settlement and residual are still separate');
select tests.ok((select count(*) from public.contact_links where link_kind = 'merchant' and link_id = :'macc' and role = 'signer') = 1, 'The signer follows to the account');

\echo --- Decline, resubmit, close one of two [U58-08, U60-09, U62-15] ---
select public.move_application(:'a2', 'withdrawn_before', null, 'Merchant changed their mind');
select (public.resubmit_application(:'a2') ->> 'id')::uuid as a3 \gset
select tests.ok((public.resubmit_application(:'a2') ->> 'id')::uuid = :'a3' and (select replaces_id from public.applications where id = :'a3') = :'a2', 'A replacement is one new application linked to the old');
insert into public.merchants (mid, dba_name, program_id, legal_entity_id, status) values ('V66-B', 'V66 Bistro B', :'g_ach', :'ent', 'pending') returning id as mb \gset
select public.record_milestone(:'mb', 'first_settlement', current_date, 'Deposit 12'); select public.set_account_state(:'mb', 'closed', current_date, 'Moved provider');
select tests.ok((select public.account_state(m) from public.merchants m where id = :'mb') = 'closed' and (select public.account_state(m) from public.merchants m where id = :'macc') = 'live', 'Closing one account leaves the other live');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.set_account_state(%L, 'reopened', current_date, 'Back again')$q$, :'mb')) like '%Only the owner%', 'Reopening needs the owner');
select tests.ok(tests.error_of(format($q$update public.merchants set status = 'active' where id = %L$q$, :'mb')) like '%closed%', 'also through the edit form');
set local request.jwt.claims = :'owner';
select public.set_account_state(:'mb', 'reopened', current_date, 'Contract renewed');
select tests.ok((select count(*) from public.account_events where merchant_id = :'mb' and event in ('live', 'closed', 'reopened')) = 3, 'The dates of closing and reopening are kept');

\echo --- Counts match their lists; private records leave no trace [U60-01, U62-08, U63-07, U58-12] ---
reset role; set local request.jwt.claims = '';
create function pg_temp.seed(p_ref text, p_prog uuid, p_status text, p_state text, p_sub date) returns void language plpgsql as $$
declare e uuid; m uuid; begin
  insert into public.legal_entities (legal_name) values ('V66 Co ' || p_ref) returning id into e;
  if p_state in ('live', 'approved_not_live') then insert into public.merchants (mid, dba_name, program_id, legal_entity_id, status, live_since) values ('C-' || p_ref, 'V66 Co ' || p_ref, p_prog, e, case p_state when 'live' then 'active' else 'pending' end, case p_state when 'live' then p_sub + 20 end) returning id into m; end if;
  insert into public.applications (source_key, legal_entity_id, program_id, dba_name, status, status_on, status_changed_at, submitted_on, decided_on, merchant_id, template_id) values (p_ref, e, p_prog, 'V66 Co ' || p_ref, p_status, p_sub + 10, p_sub + 10, p_sub, case when p_status in ('approved', 'declined') then p_sub + 10 end, m, (select id from public.application_templates where program_id is null and active));
end $$;
select pg_temp.seed('c' || n, :'g_card', case when n <= 8 then 'approved' else 'declined' end, case when n <= 6 then 'live' when n = 7 then 'approved_not_live' else 'none' end, '2031-01-05') from generate_series(1, 10) n;
select pg_temp.seed('hid', :'g_dark', 'approved', 'live', '2031-01-06');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select submitted = 10 and approved = 8 and live = 6 and submitted_to_live = 60.0 and approved_to_live = 75.0 from public.conversion_cohort('2031-01-01', '2031-01-31')), '6 of 10 submitted and 6 of 8 approved are two labelled rates');
select tests.ok((select jsonb_object_agg(bucket, applications) from public.pipeline_counts('2031-01-01', '2031-01-31')) = '{"live":6,"approved_not_live":1,"pending_issuance":1,"declined":2}', 'Each card counts one state');
select tests.ok(not exists (select 1 from public.pipeline_counts() c where c.applications <> (select count(*) from public.application_list l where l.bucket = c.bucket)), 'Every count equals its drill-down');
set local request.jwt.claims = :'owner';
select tests.ok((select submitted from public.conversion_cohort('2031-01-01', '2031-01-31')) = 11, 'The designated owner also sees the private one');

\echo --- Lost revenue: projection, shortage, outage, one follow-up each [U58-09, U58-10, U58-11] ---
reset role; set local request.jwt.claims = '';
create temp table base on commit drop as select issue_key from public.current_issues();
select pg_temp.seed('r' || n, :'g_ach', 'approved', 'approved_not_live', (current_date - 40)) from generate_series(1, 3) n;
insert into public.revenue_estimates (application_id, monthly_amount, basis, rate_status, source_date) select id, case source_key when 'r1' then 300 else 200 end, 'Volume from statement at approved rates', 'approved', current_date from public.applications where source_key in ('r1', 'r2');
select pg_temp.seed('hid2', :'g_dark', 'approved', 'approved_not_live', (current_date - 40));
select public.run_work_monitors() as mon \gset
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select issues = 3 and projected = 500 and without_estimate = 1 and confirmed is null from public.opportunity_summary() where kind = 'approved_not_live' ) , 'Three waiting accounts: $500 projected for two, the third has no estimate and is not zero');
select tests.ok((select count(*) from public.follow_ups where title like '%hid2%') = 0, 'The private one is not counted or named');
select tests.ok((select count(*) from public.tasks t join public.follow_ups f on f.task_id = t.id where f.kind = 'approved_not_live' and t.protected and t.assigned_to = :'u_staff') = 3, 'Each issue is one protected task');
reset role; set local request.jwt.claims = '';
select public.run_work_monitors();
select tests.ok((select count(*) = count(distinct issue_key) from public.follow_ups where status = 'open') and (select count(*) from public.tasks where title like 'V66 Co r%') = 3, 'Running again adds nothing');
insert into public.statement_exceptions (processor_id, period, merchant_id, mid, kind, amount) select :'p_card', '2026-10-01', m.id, m.mid, 'fixed_shortfall', 40 from public.merchants m where m.mid = 'C-c1';
insert into public.processors (name, visibility) values ('V66 Quiet Co', 'open');
select g.id as g_q, g.processor_id as p_q from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'V66 Quiet Co' \gset
update public.connection_routes set live_status = 'pending' where program_id = :'g_q';
insert into public.merchants (mid, dba_name, program_id, status, live_since) values ('V66-NORES', 'V66 No residual', :'g_q', 'active', current_date - 60) returning id as mnr \gset
select public.run_work_monitors();
select tests.ok((select confirmed_gap from public.follow_ups where kind = 'residual_variance' and period = '2026-10-01' and title like 'V66 Co c1%') = 40 and (select confirmed_gap is null and detail like '%not a confirmed shortage%' from public.follow_ups where kind = 'awaiting_residual' and merchant_id = :'mnr'), 'A confirmed $40 gap and missing evidence are different things');
update public.connection_routes set live_status = 'live', expected_every_days = 5 where program_id = :'g_q';
select public.run_work_monitors();
select tests.ok((select count(*) from public.follow_ups where kind = 'late_statement' and processor_id = :'p_q' and status = 'open') = 1 and (select status from public.follow_ups where kind = 'awaiting_residual' and merchant_id = :'mnr') = 'cleared', 'While the feed is out there is one issue for the feed and none for its merchants');
update public.connection_routes set live_status = 'pending' where program_id = :'g_q';
select public.run_work_monitors();
select tests.ok((select count(*) from public.follow_ups where kind = 'awaiting_residual' and merchant_id = :'mnr' and status = 'open') = 1, 'After recovery the one real case comes back once');
select tests.ok((select count(*) from public.residual_lines l join public.merchants m on m.id = l.merchant_id where m.dba_name like 'V66 Co r%') = 0, 'A projection writes nothing to the ledger');

\echo --- Morning digest [U61-03] ---
insert into public.tasks (title, assigned_to, due_on) values ('V66 Overdue step', :'u_staff', current_date - 5);
insert into public.tasks (title, assigned_to, due_on) values ('V66 Someone else late', :'u_admin2', current_date - 5);
update public.connection_routes set live_status = 'live', expected_every_days = 5 where program_id in (:'g_q', :'g_dark');
insert into public.job_heartbeats (job, last_error) values ('v66-job', 'boom');
set local role authenticated; set local request.jwt.claims = :'staff';
create temp table dg on commit drop as select public.morning_digest() j;
select tests.ok((select j -> 'unassigned' @> format('[{"href":"/applications/%s"}]', :'a3')::jsonb and j -> 'overdue' @> '[{"title":"V66 Overdue step"}]' and exists (select 1 from jsonb_array_elements(j -> 'stale') x where x ->> 'title' like 'V66 Quiet Co, %' and x ->> 'detail' = 'Last good file never') from dg), 'New work, overdue steps and late sources are there');
select tests.ok((select j::text not like '%V66 Dark%' and j::text not like '%Someone else late%' and j::text like '%v66-job%' and jsonb_array_length(j -> 'changed') > 0 from dg), 'No private provider, nobody else''s work, a failed job is a warning');
set local request.jwt.claims = :'owner';
select tests.ok((select public.morning_digest()::text) like '%Someone else late%', 'The owner sees the whole company');

\echo --- Forms are versioned [U58-16] ---
select tests.ok(tests.error_of(format($q$select public.save_application_template(%L, 'Bad', '[{"key":"X Y","label":"No","type":"text"}]', '{}', false, null)$q$, :'g_ach')) like '%not set up correctly%', 'A broken form is refused');
select public.save_application_template(:'g_ach', 'ACH form', '[{"key":"legal_name","label":"Legal name","type":"text","required":true},{"key":"ach_limit","label":"Daily ACH limit","type":"money","required":true}]', '{}', true, 'Paper form of Oct 2026');
select tests.ok((select t.program_id is null from public.applications a join public.application_templates t on t.id = a.template_id where a.id = :'a3'), 'An application in progress keeps its form until someone moves it');
select version as v3 from public.applications where id = :'a3' \gset
select public.use_current_form(:'a3');
update public.applications set site_id = :'pobox' where id = :'a3';
select tests.ok(exists (select 1 from public.check_application(:'a3') where problem like '%PO box%') and exists (select 1 from public.check_application(:'a3') where field = 'ach_limit') and (select data ? 'legal_name' from public.applications where id = :'a3'), 'On the new form: PO box refused for this program, the new field is missing, old answers kept');
select tests.ok((select count(*) from public.application_versions where application_id = :'a3' and version <= :v3) = :v3, 'The earlier versions are still there');
select tests.ok((select api_supported from public.application_templates where program_id = :'g_ach' and active) = false, 'No processor connection is claimed');
rollback;
\echo Application tests passed
