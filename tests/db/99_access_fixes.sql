-- Concealed records stay concealed by every route, and approvals cannot be skipped. Rolled back.
\set ON_ERROR_STOP on
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_owner2 00000000-0000-4000-a000-0000000000c1
\set u_cpa 00000000-0000-4000-a000-0000000000c2
\set u_shop 00000000-0000-4000-a000-0000000000c3
\set u_hidden 00000000-0000-4000-a000-0000000000c4
\pset tuples_only on
begin;
select json_build_object('sub', :'u_owner', 'role', 'authenticated', 'aal', 'aal2') as owner, json_build_object('sub', :'u_owner', 'role', 'authenticated', 'aal', 'aal1') as owner1, json_build_object('sub', :'u_owner2', 'role', 'authenticated', 'aal', 'aal2') as owner2,
  json_build_object('sub', :'u_staff', 'role', 'authenticated', 'aal', 'aal2') as staff, json_build_object('sub', '00000000-0000-4000-a000-000000000003', 'role', 'authenticated', 'aal', 'aal2') as iso,
  json_build_object('sub', :'u_cpa', 'role', 'authenticated', 'aal', 'aal1') as cpa1, json_build_object('sub', :'u_cpa', 'role', 'authenticated', 'aal', 'aal2') as cpa2,
  json_build_object('sub', :'u_shop', 'role', 'authenticated', 'aal', 'aal1') as shop1, json_build_object('sub', :'u_shop', 'role', 'authenticated', 'aal', 'aal2') as shop2 \gset
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into auth.users (id, email, raw_app_meta_data) values (:'u_owner2', 'second.owner@example.com', '{"role":"owner"}'), (:'u_cpa', 'books@example.com', '{"role":"cpa"}');
select id as alpha from public.iso_partners where code = 'ALPHA' \gset
select id as river from public.referral_partners limit 1 \gset
select id as open_p from public.processors where name = 'Northline Processing' \gset
select id as open_g from public.programs where processor_id = :'open_p' limit 1 \gset

-- One locked processor, one account restricted from the start, one restricted later, one open.
insert into public.processors (name, visibility) values ('QQ Locked', 'locked') returning id as lock_p \gset
select id as lock_g from public.programs where processor_id = :'lock_p' \gset
insert into public.legal_entities (legal_name) values ('QQ Quiet LLC') returning id as ent \gset
insert into public.business_owners (legal_entity_id, full_name, email) values (:'ent', 'QQ Quiet Owner', 'qq@example.com');
insert into public.merchants (mid, dba_name, processor_id, iso_partner_id, legal_entity_id, status, restricted) values ('770001', 'QQ Quiet', :'open_p', :'alpha', :'ent', 'active', true) returning id as quiet \gset
insert into public.merchants (mid, dba_name, processor_id, iso_partner_id, status) values ('770002', 'QQ Later', :'open_p', :'alpha', 'active') returning id as later \gset
insert into public.merchants (mid, dba_name, processor_id, iso_partner_id, status, next_action) values ('770003', 'Plain Shop', :'open_p', :'alpha', 'active', 'Internal remark') returning id as plain \gset
insert into auth.users (id, email, raw_app_meta_data) values (:'u_shop', 'shop@example.com', jsonb_build_object('role', 'merchant', 'merchant_id', :'plain')), (:'u_hidden', 'qq.hidden@example.com', jsonb_build_object('role', 'merchant', 'merchant_id', :'quiet'));
insert into public.merchant_contacts (merchant_id, full_name, email, phone) values (:'quiet', 'QQ Person', 'qqp@example.com', '555-0101'), (:'later', 'QQ Other', 'qqo@example.com', '555-0102');
insert into public.merchant_notes (merchant_id, notes) values (:'later', 'QQ note');
insert into public.cases (kind, subject, merchant_id) values ('support', 'QQ case', :'later');
insert into public.terminals (serial, model, status, merchant_id) values ('QQ-1', 'T-One', 'installed', :'later') returning id as dev_hidden \gset
insert into public.terminals (serial, model, status, merchant_id) values ('PLAIN-1', 'T-One', 'installed', :'plain') returning id as dev \gset
insert into public.leads (dba_name, processor_id) values ('QQ Lead', :'lock_p') returning id as lead \gset
insert into public.contacts (full_name, email, phone) values ('Kept Apart', 'apart@example.com', 'QQ-phone') returning id as person \gset
insert into public.contact_links (contact_id, link_kind, link_id, role) values (:'person', 'lead', :'lead', 'other');
insert into public.referral_claims (lead_id, referral_partner_id, note) values (:'lead', :'river', 'QQ claim');
insert into public.deposits (processor_id, period, reference, amount, received_on) values (:'lock_p', '2026-11-01', 'QQ-DEP', 7171.71, '2026-11-20');
insert into public.split_rules (name, merchant_id, effective_from) values ('QQ rule', :'quiet', '2026-01-01') returning id as rule \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) values (:'rule', 1, 'iso', :'alpha', 33.33, 'remainder');
insert into public.residual_imports (file_name, file_sha256, processor, processor_id, period, issues) values ('mixed.csv', repeat('9', 64), 'Northline Processing', :'open_p', '2026-10-01', '[{"row":1,"mid":"770001","type":"held","message":"QQ"},{"row":2,"mid":"770003","type":"held","message":"fine"}]') returning id as imp \gset
insert into public.residual_import_files (import_id, content) values (:'imp', '770001,QQ Quiet,5151.51');
insert into public.residual_imports (file_name, file_sha256, processor, processor_id, period) values ('clean.csv', repeat('8', 64), 'Northline Processing', :'open_p', '2026-10-01') returning id as imp2 \gset
insert into public.residual_import_files (import_id, content) values (:'imp2', '770003,Plain Shop,10.00');
insert into public.residual_lines (import_id, merchant_id, mid, dba_name, processor, period, original_amount) values (:'imp', :'quiet', '770001', 'QQ Quiet', 'Northline Processing', '2026-10-01', 5151.51) returning id as line \gset
insert into public.residual_lines (import_id, merchant_id, mid, dba_name, processor, period, original_amount) values (:'imp2', :'plain', '770003', 'Plain Shop', 'Northline Processing', '2026-10-01', 10) returning id as line2 \gset
insert into public.line_adjustments (residual_line_id, from_period, to_period, previous_amount, revised_amount, amount_delta, reason) values (:'line', '2026-10-01', '2026-11-01', 1, 2, 1, 'QQ adjustment');
insert into public.legal_entities (legal_name) values ('Open Entity LLC') returning id as open_ent \gset
insert into public.applications (program_id, dba_name, source_key, legal_entity_id, merchant_id, template_id) values (:'open_g', 'QQ Application', 'qq-key', :'open_ent', :'quiet', (select id from public.application_templates where program_id is null limit 1)) returning id as app \gset
insert into public.application_events (application_id, to_status, happened_on, reason) values (:'app', 'draft', current_date, 'Started');
update public.merchants set restricted = true where id = :'later';

\echo --- The history follows the record as it is now [H1] ---
select tests.ok((select count(*) from public.audit_log where not private and concat(old_data, new_data) ~ 'QQ|7171\.71|: 33\.33') >= 12, 'The sample has many entries that were not marked private when they were written');
create function pg_temp.leaks() returns bigint language sql as $$ select count(*) from public.audit_log where concat(old_data, new_data) ~ 'QQ|7171\.71|: 33\.33' $$;
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(pg_temp.leaks() = 0, 'Staff: no entry about a concealed record, whenever it was concealed or linked');
select tests.ok(exists (select 1 from public.audit_log where table_name = 'merchants' and record_id = :'plain') and exists (select 1 from public.audit_log where table_name = 'terminals' and record_id = :'dev') and exists (select 1 from public.audit_log where table_name = 'residual_imports' and record_id = :'imp2'), 'Staff: the history of open records is still there');
set local request.jwt.claims = :'owner2';
select tests.ok(pg_temp.leaks() = 0 and exists (select 1 from public.audit_log where record_id = :'plain'), 'A second owner: the same');
set local request.jwt.claims = :'owner1';
select tests.ok(pg_temp.leaks() = 0, 'The designated owner without two steps: the same');
set local request.jwt.claims = :'owner';
select tests.ok(pg_temp.leaks() >= 12, 'The designated owner with two steps reads all of it');
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = false where id = :'later';
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(exists (select 1 from public.audit_log where record_id = :'later' and action = 'insert'), 'Opening the account again shows its history again');
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = true where id = :'later';
-- The list used by the log says the same as the functions used by the tables.
select tests.ok(not exists (
  select 1 from (select id, public.merchant_is_public(id) p from public.merchants union all select id, public.program_is_public(id) from public.programs union all select id, public.processor_is_open(id) from public.processors
    union all select id, public.entity_is_public(id) from public.legal_entities union all select id, public.site_is_public(id) from public.sites union all select id, public.group_is_public(id) from public.merchant_groups
    union all select id, public.lead_is_public(id) from public.leads union all select id, public.link_is_public('application', id) from public.applications) x where x.p = (internal.hidden_records() ? x.id::text)), 'The list of concealed records matches the rules on the tables');
select tests.ok(not exists (select 1 from public.residual_lines l where public.line_is_public(l.id) = (internal.hidden_lines() ? l.id::text)), 'The list of concealed lines matches too');
select tests.ok(not has_schema_privilege('anon', 'internal', 'usage'), 'Logged-out visitors cannot reach the lists');

\echo --- Import files [H2] ---
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.residual_import_files where import_id = :'imp') = 0 and (select count(*) from public.residual_import_files where import_id = :'imp2') = 1, 'Staff cannot read a file with a restricted account in it, and can read the others');
select tests.ok(tests.error_of('select issues from public.residual_imports') like '%permission denied%' and (select jsonb_agg(x -> 'mid') from jsonb_array_elements(public.import_issues(:'imp')) x) = '["770003"]', 'Row notes leave out the restricted account');
set local request.jwt.claims = :'iso';
select tests.ok(public.import_issues(:'imp') = '[]', 'A partner gets no row notes');
set local request.jwt.claims = :'owner';
select tests.ok((select count(*) from public.residual_import_files where import_id = :'imp') = 1 and jsonb_array_length(public.import_issues(:'imp')) = 2, 'The designated owner reads both');

\echo --- The designated owner cannot be locked out [H3] ---
set local request.jwt.claims = :'owner2';
select tests.ok(tests.error_of(format('update public.profiles set %s where id = %L', c, :'u_owner')) like '%Only the designated owner%', 'A second owner cannot change it: ' || c)
  from unnest(array['active = false', 'role = ''staff''', 'sessions_from = now() + interval ''1 year''', 'email = ''x@example.com''']) c;
select tests.ok(tests.rows_affected(format('update public.profiles set active = false where id = %L', :'u_cpa')) = 1 and tests.rows_affected(format('update public.profiles set full_name = ''Name'' where id = %L', :'u_owner')) = 1, 'and still manages the other logins');

\echo --- Counts and the digest [M1, M2] ---
reset role; set local request.jwt.claims = '';
select count(*) as open_n from public.merchants where program_id = :'open_g' and status = 'active' and merged_into is null and not restricted \gset
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select active_merchants from public.connection_health() where program_id = :'open_g') = :open_n, 'Staff: the account count leaves out restricted accounts');
select tests.ok(public.morning_digest()::text not like '%QQ%', 'Staff: the digest names no concealed application');
set local request.jwt.claims = :'owner';
select tests.ok((select active_merchants from public.connection_health() where program_id = :'open_g') = :open_n + 2 and public.morning_digest() ->> 'unassigned' like '%QQ Application%' and public.morning_digest() ->> 'changed' like '%QQ Application%', 'The designated owner sees both in full');

\echo --- Two steps for everyone [M3] ---
update public.app_settings set require_mfa_all = true;
set local request.jwt.claims = :'shop1';
select tests.ok(public.my_merchant_id() is null, 'A merchant without two steps gets nothing');
set local request.jwt.claims = :'shop2';
select tests.ok(public.my_merchant_id() = :'plain', 'and with two steps its own account');
set local request.jwt.claims = :'cpa1';
select tests.ok(tests.error_of($$select public.cpa_summary('2026-01-01', '2026-12-31')$$) like '%Not allowed%' and tests.error_of($$select count(*) from public.cpa_export('2026-01-01', '2026-12-31')$$) like '%Not allowed%', 'The accountant without two steps gets nothing');
set local request.jwt.claims = :'cpa2';
select tests.ok(public.cpa_summary('2026-01-01', '2026-12-31') is not null, 'and with two steps the totals');
set local request.jwt.claims = :'owner';
update public.app_settings set require_mfa_all = false;

\echo --- Partners do not read working notes [M4] ---
set local request.jwt.claims = :'iso';
select tests.ok((select count(*) from public.merchants) = 0, 'A partner cannot read the accounts table');
select tests.ok((select count(*) from public.partner_merchants where id = :'plain') = 1 and (select count(*) from public.partner_merchants where id in (:'quiet', :'later') or iso_partner_id <> :'alpha') = 0, 'but reads its own open accounts through the partner list');
select tests.ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'partner_merchants'
  and column_name in ('next_action', 'next_action_due', 'assigned_to', 'source', 'documents_due', 'last_contact_at', 'originated_by', 'house_approved', 'issuance_ref', 'referral_partner_id', 'restricted')), 'which has none of the internal fields');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.partner_merchants) = 0, 'The partner list is empty for everyone else');

\echo --- Writes that skipped a rule [M5-M8] ---
set local request.jwt.claims = :'owner2';
select tests.ok(tests.blocked(format('insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason) values (%L, 5151.51, 1, ''hidden line'')', :'line')), 'A second owner cannot correct a line it cannot see');
select tests.ok(tests.error_of(format('insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason) values (%L, 10, 11, ''open line'')', :'line2')) is null, 'and can correct one it can');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format('delete from public.terminals where id = %L', :'dev')) like '%permission denied%', 'Staff cannot delete a device');
select tests.ok(tests.error_of(format('update public.merchants set referral_partner_id = %L where id = %L', :'river', :'plain')) like '%accepted claim%', 'Staff cannot set referral credit on an account');
select tests.ok(tests.error_of(format('insert into public.merchants (mid, dba_name, processor_id, referral_partner_id) values (''770010'', ''New'', %L, %L)', :'open_p', :'river')) like '%accepted claim%', 'nor on a new one');
select tests.ok(tests.error_of(format('insert into public.merchants (mid, dba_name, processor_id, live_since) values (''770011'', ''New'', %L, current_date)', :'open_p')) like '%Register the account%' and tests.error_of(format('insert into public.merchants (mid, dba_name, processor_id, issuance_ref) values (''770012'', ''New'', %L, ''made up'')', :'open_p')) like '%Register the account%', 'A new account cannot arrive live or with a proof');
select tests.ok(tests.error_of(format('insert into public.merchants (mid, dba_name, processor_id) values (''770013'', ''New'', %L)', :'open_p')) is null, 'A plain new account still works');
reset role; set local request.jwt.claims = '';
select tests.ok(tests.error_of(format('delete from public.terminals where id = %L', :'dev')) like '%violates foreign key%', 'A device with a history cannot be erased by anyone');
insert into public.leads (dba_name, processor_id) values ('Referred Shop', :'open_p') returning id as lead2 \gset
select set_config('mb.lead_internal', 'on', true) \g /dev/null
update public.leads set referral_partner_id = :'river' where id = :'lead2';
select set_config('mb.lead_internal', '', true) \g /dev/null
set local role authenticated; set local request.jwt.claims = :'staff';
select public.convert_lead(:'lead2', 'Northline Processing', '770014') as converted \gset
select tests.ok((select referral_partner_id from public.merchants where id = :'converted') = :'river', 'Converting a referred lead keeps its credit');
reset role; set local request.jwt.claims = '';
insert into public.agreement_templates (name, version, body) values ('Test form', 1, 'A text that is long enough for the rule.') returning id as tpl \gset
insert into public.signing_envelopes (template_id, template_version, title, merchant_id, body, body_sha256, signer_name, signer_email, signer_legal_name, status) values (:'tpl', 1, 'Signed one', :'plain', 'text', repeat('a', 64), 'Sam', 'sam@example.com', 'Plain LLC', 'signed') returning id as env \gset
insert into public.signing_secrets (envelope_id, signature) values (:'env', 'ink');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select public.void_envelope(%L, ''changed my mind'')', :'env')) like '%already signed%', 'A signed agreement cannot be voided');
reset role; set local request.jwt.claims = '';
select tests.ok((select signature from public.signing_secrets where envelope_id = :'env') = 'ink', 'and its signature is kept');

\echo --- Helpers answer only about what the caller sees [L1, L4-L8] ---
insert into public.ds_envelopes (environment, title, link_kind, link_id, expires_on) values ('demo', 'Hash test', 'merchant', :'plain', current_date + 30) returning id as ds \gset
insert into public.ds_envelopes (environment, title, link_kind, link_id, expires_on) values ('demo', 'QQ hash', 'merchant', :'quiet', current_date + 30) returning id as ds_hidden \gset
set local role authenticated; set local request.jwt.claims = :'iso';
select tests.ok(public.ds_hash(:'ds') is null, 'A partner gets no fingerprint of an agreement');
set local request.jwt.claims = :'staff';
select tests.ok(public.ds_hash(:'ds') is not null and public.ds_hash(:'ds_hidden') is null, 'Staff get it only for agreements they can see');
select tests.ok(tests.error_of(format('select public.preview_split(100, %L)', :'rule')) like '%Rule not found%', 'Staff cannot preview the split of a concealed account');
select tests.ok(tests.error_of(format('select public.create_application(jsonb_build_object(''source_key'', ''qq-key'', ''program_id'', %L))', :'open_g')) like '%not found%', 'A known key does not return a concealed application');
select tests.ok(tests.error_of(format('select public.open_case(jsonb_build_object(''type_code'', ''x'', ''subject'', ''x'', ''terminal_id'', %L))', :'dev_hidden')) like '%Device not found%', 'No case on a concealed account''s device');
insert into public.merchant_contacts (merchant_id, full_name, email) values (:'plain', 'Kept Apart', 'apart@example.com');
select tests.ok(not exists (select 1 from public.contacts where phone = 'QQ-phone') and exists (select 1 from public.contacts where full_name = 'Kept Apart'), 'Adding a contact with the same name and e-mail does not open a concealed one');
select tests.ok(not exists (select 1 from public.profiles where id = :'u_hidden') and exists (select 1 from public.profiles where id = :'u_shop'), 'Staff do not see the login of a concealed account');
select tests.ok(tests.error_of($$select public.log_event('export', '{}', auth.uid())$$) like '%permission denied%', 'No login writes its own audit entries');
set local role service_role;
select public.log_event('password_changed', '{}', :'u_staff');
reset role;
select tests.ok((select actor_id from public.audit_log where action = 'password_changed' order by id desc limit 1) = :'u_staff', 'A password change is still recorded');
select tests.ok(not exists (select 1 from pg_class c, unnest(array['anon', 'authenticated']) r where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and has_table_privilege(r, c.oid, 'truncate,references,trigger')), 'No login can empty a table');
rollback;
