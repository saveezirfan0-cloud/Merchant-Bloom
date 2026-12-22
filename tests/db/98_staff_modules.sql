-- Module permissions reach every table, every copy and every older function. Rolled back.
\set ON_ERROR_STOP on
\set u_staff 00000000-0000-4000-a000-000000000002
\pset tuples_only on
begin;
\echo --- Nothing is left without a decision ---
do $$
declare v text;
begin
  -- A table that staff can read either carries a module rule or is on this list on purpose.
  select string_agg(c.relname, ', ' order by c.relname) into v from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and has_table_privilege('authenticated', c.oid, 'select')
     and exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and p.permissive = 'PERMISSIVE' and p.cmd in ('SELECT', 'ALL')
                  and coalesce(p.qual, '') ~ 'is_staff|staff_can_see|_visible|migration_access|has_program_grant|EXISTS|^true$')
     and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and p.permissive = 'RESTRICTIVE' and coalesce(p.qual, '') ~ 'module_ok|module_any|audit_open_tables')
     and c.relname <> all (array[
       'app_settings', 'connection_routes', 'continuity_contacts', 'departments', 'follow_up_rules', 'job_heartbeats', 'ops_settings', 'period_locks', 'processors', 'profiles', 'programs', 'rehearsals', 'staff_absences', 'staff_records', -- shared directory and settings
       'calendar_links', 'reminder_prefs', 'voice_notes', 'export_requests', -- the person's own
       'task_events', 'task_requests', -- follow the task
       'audit_recoveries', 'bill_checks', 'portfolio_accounts']); -- follow an owner-only record
  if v is not null then raise exception 'FAIL: staff can read these without a module: %', v; end if;
  raise notice 'PASS: every table staff can read has a module rule or is shared on purpose';

  select string_agg(relname, ', ' order by relname) into v from (
    select distinct c.relname from pg_trigger t join pg_proc f on f.oid = t.tgfoid join pg_class c on c.oid = t.tgrelid
     where f.proname = 'write_audit' and public.audit_table_modules(c.relname::text) is null) x
   where relname <> all (array['audit_recoveries', 'business_expenses', 'comparisons', 'direct_cost_confirmations', 'ds_settings', 'export_requests', 'item_rates', 'module_grants', 'owner_comments',
     'pdf_extractions', 'portfolio_accounts', 'portfolio_valuations', 'portfolios', 'pricing_schedules', 'program_grants', 'rate_lines', 'rate_schedules', 'schedule_audits', 'termination_reviews', 'vault_reviewers']);
  if v is not null then raise exception 'FAIL: decide who may read the history of: %', v; end if;
  raise notice 'PASS: the history of every audited table has a decided audience';

  select string_agg(proname, ', ' order by proname) into v from pg_proc
   where pronamespace = 'public'::regnamespace and prosecdef and has_function_privilege('authenticated', oid, 'execute')
     and prosrc ~ 'is_staff\(\)|staff_can_see_|item_visible\(' and prosrc !~ 'module_ok|require_module|module_any' and prosrc !~ 'if not public\.(is_owner|is_private_owner)\(\)'
     and proname <> all (array['connection_health', 'has_program_grant', 'item_visible', 'link_visible', 'relationship_visible', 'staff_can_see_line', 'staff_can_see_merchant', 'my_commissions']); -- yes/no helpers, processor routes, own pay
  if v is not null then raise exception 'FAIL: these functions do not check a module: %', v; end if;
  raise notice 'PASS: every staff function checks a module or is shared on purpose';
end $$;

\echo --- One module at a time ---
-- Sample rows in the places that used to leak.
insert into public.contacts (full_name) values ('Module Test Contact');
insert into public.leads (dba_name, stage) select 'Module Test Lead', stage from public.leads limit 1;
insert into public.alerts (dedupe_key, kind, severity, audience, title) values ('mt1', 'lead_review', 'info', 'staff', 'Lead'), ('mt2', 'mailbox_down', 'info', 'staff', 'Mailbox'), ('mt3', 'merchant_inactive', 'info', 'staff', 'Account'), ('mt4', 'feed_stale', 'info', 'staff', 'Feed');
insert into public.audit_log (action, table_name, new_data) values ('insert', 'business_expenses', '{"amount": 10}'), ('insert', 'rate_lines', '{}'), ('insert', 'terminals', '{}'), ('insert', 'deposits', '{}'), ('insert', 'contacts', '{}'),
  ('insert', 'payee_periods', '{"payee_kind": "staff", "payee_id": "00000000-0000-4000-a000-000000000001"}'), ('insert', 'relationship_periods', '{"kind": "partner_parent"}');
create function pg_temp.only(p text) returns void language sql as $$
  update public.module_grants set revoked_at = now() where profile_id = '00000000-0000-4000-a000-000000000002' and revoked_at is null;
  insert into public.module_grants (profile_id, module, action, reason) select '00000000-0000-4000-a000-000000000002', p, a, 'Test' from unnest(array['view', 'edit']) a
$$;
select json_build_object('sub', :'u_staff', 'role', 'authenticated', 'aal', 'aal2') as staff \gset

select pg_temp.only('equipment');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.contacts) + (select count(*) from public.iso_partners) + (select count(*) from public.residual_imports) + (select count(*) from public.split_rules)
  + (select count(*) from public.residuals_view) + (select count(*) from public.pricing_schedules_view) + (select count(*) from public.application_list) + (select count(*) from public.bank_register) + (select count(*) from public.payee_documents) = 0, 'Equipment only: no contacts, partners, imports, rules, prices, applications or bank details');
select tests.ok((select array_agg(distinct table_name) from public.audit_log where table_name in ('terminals', 'deposits', 'contacts', 'merchants', 'residual_lines', 'business_expenses', 'rate_lines', 'payee_periods', 'relationship_periods')) = '{terminals}', 'Equipment only: the audit log shows equipment and nothing else');
select tests.ok((select count(*) from public.alerts where audience = 'staff') = 0, 'Equipment only: no team alerts from other modules');
select tests.error_of($$select public.import_deposits('x', '[]', 'x')$$) as e1 \gset
select tests.error_of($$select public.request_correction(gen_random_uuid(), 1, 'reason')$$) as e2 \gset
select tests.error_of($$select public.create_site(gen_random_uuid(), '{}')$$) as e3 \gset
select tests.error_of($$select public.save_envelope(null, null, null, null, null, null, '{}')$$) as e4 \gset
select tests.error_of($$select public.move_lead_stage(gen_random_uuid(), 'new', 'reason')$$) as e5 \gset
select tests.error_of($$select public.money_summary('2026-01-01', '2026-12-31')$$) as e6 \gset
select tests.ok((select bool_and(e like '%do not have permission%') from unnest(array[:'e1', :'e2', :'e3', :'e4', :'e5', :'e6']) e), 'Equipment only: deposits, corrections, locations, agreements, leads and money totals are refused');
select tests.ok(public.payee_hold_reasons('iso', gen_random_uuid()) is null and (select count(*) from public.partner_tree()) = 0, 'Equipment only: no payout holds and no agent tree');
select tests.ok((select count(*) from public.processors) > 0 and (select count(*) from public.profiles) > 0, 'The shared directory still works');
reset role;

select pg_temp.only('money');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.iso_partners) > 0 and exists (select 1 from public.audit_log where table_name = 'deposits'), 'Money only: partner names and deposit history');
select tests.ok((select count(*) from public.audit_log where new_data ->> 'payee_kind' = 'staff' and new_data ->> 'payee_id' <> :'u_staff') = 0, 'Money only: a colleague''s pay stays hidden in the history');
select tests.ok(public.money_summary('2026-01-01', '2026-12-31') is not null and (select count(*) from public.contacts) + (select count(*) from public.correction_requests) = 0, 'Money only: totals work; contacts and corrections stay closed');
reset role;

select pg_temp.only('cases');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select array_agg(kind) from public.alerts where dedupe_key like 'mt%') = '{mailbox_down}', 'Cases only: the mailbox alert and no other team alert');
reset role;

\echo --- The usual staff set is unchanged, except owner-only history ---
update public.module_grants set revoked_at = now() where profile_id = :'u_staff' and revoked_at is null;
insert into public.module_grants (profile_id, module, action, reason) select :'u_staff', e.key, a, 'Test' from jsonb_each(public.standard_grants()) e, jsonb_array_elements_text(e.value) a;
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.contacts) > 0 and (select count(*) from public.iso_partners) > 0 and (select count(*) from public.alerts where dedupe_key like 'mt%') = 4, 'All modules: contacts, partners and team alerts');
select tests.ok((select count(*) from public.audit_log where table_name in ('business_expenses', 'rate_lines')) = 0, 'Staff never read business costs or processor cost terms in the history');
reset role;
rollback;
