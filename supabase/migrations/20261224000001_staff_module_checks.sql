-- Module permissions reached the main tables in V6.6 but not every table, view and older function.
-- After this file, an employee without a module cannot read it, change it, or see copies of it in
-- the audit log, the alerts, the follow-ups or the morning digest. Nobody except staff is affected:
-- module_ok() is always true for the owner, partners, merchants, the accountant and background jobs.

create or replace function public.module_any(p_modules text[], p_action text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(bool_or(public.module_ok(m, p_action)), false) from unnest(p_modules) m
$$;

-- 1. Tables. Holding any one of the listed modules is enough.
do $$
declare r record; v_view text; v_edit text;
begin
  for r in select * from (values
    ('account_events', '{merchants}'), ('account_milestones', '{merchants}'), ('contacts', '{merchants}'), ('contact_links', '{merchants}'),
    ('communications', '{merchants}'), ('merchant_change_requests', '{merchants}'),
    ('referral_claims', '{applications}'), ('lead_stage_events', '{applications}'),
    ('ai_drafts', '{cases}'), ('processor_lookups', '{cases}'), ('case_types', '{cases}'), ('case_templates', '{cases}'), ('mailbox_accounts', '{cases}'), ('mailbox_messages', '{cases}'),
    ('iso_partners', '{partners,merchants,applications,residuals,money,documents}'), ('referral_partners', '{partners,merchants,applications,residuals,money,documents}'),
    ('payee_documents', '{partners,money}'), ('payout_transfers', '{money}'),
    ('correction_requests', '{residuals}'), ('residual_corrections', '{residuals}'), ('line_adjustments', '{residuals}'), ('line_allocations', '{residuals}'), ('line_questions', '{residuals}'),
    ('residual_imports', '{residuals,money}'), ('residual_import_files', '{residuals}'), ('import_layouts', '{residuals}'), ('statement_exceptions', '{residuals}'),
    ('split_rules', '{residuals}'), ('split_rule_steps', '{residuals}'), ('item_events', '{residuals}'),
    ('legacy_totals', '{residuals}'), ('migration_batches', '{residuals}'), ('migration_items', '{residuals}'), ('parallel_closes', '{residuals}'),
    ('sheet_sources', '{residuals}'), ('sheet_rows', '{residuals}'), ('sheet_row_versions', '{residuals}'),
    ('agreement_templates', '{documents}'), ('signing_events', '{documents}'),
    ('rate_schedules', '{pricing}'), ('rate_lines', '{pricing}')) t(tbl, modules) loop
    v_view := format('(select public.module_any(%L, ''view''))', r.modules); v_edit := format('(select public.module_any(%L, ''edit''))', r.modules);
    execute format('create policy %I on public.%I as restrictive for select to authenticated using (%s)', r.tbl || '_module_view', r.tbl, v_view);
    execute format('create policy %I on public.%I as restrictive for insert to authenticated with check (%s)', r.tbl || '_module_insert', r.tbl, v_edit);
    execute format('create policy %I on public.%I as restrictive for update to authenticated using (%s)', r.tbl || '_module_update', r.tbl, v_edit);
    execute format('create policy %I on public.%I as restrictive for delete to authenticated using (%s)', r.tbl || '_module_delete', r.tbl, v_edit);
  end loop;
end $$;

-- A partner's place in the agent tree belongs to Partners; every other relationship to Merchants.
create policy relationship_periods_module_view on public.relationship_periods as restrictive for select to authenticated
  using (case when kind = 'partner_parent' then (select public.module_ok('partners', 'view')) else (select public.module_ok('merchants', 'view')) end);

-- Tasks and meetings about an account or a lead follow that module, unless they are the person's own.
create policy tasks_module_view on public.tasks as restrictive for select to authenticated
  using (((lead_id is null or (select public.module_ok('applications', 'view'))) and (merchant_id is null or (select public.module_ok('merchants', 'view'))))
         or (select auth.uid()) in (assigned_to, backup_to, created_by, assigned_by));
create policy meetings_module_view on public.meetings as restrictive for select to authenticated
  using (((lead_id is null or (select public.module_ok('applications', 'view'))) and (merchant_id is null or (select public.module_ok('merchants', 'view'))))
         or (select auth.uid()) in (owner_id, created_by));

-- What an employee is paid is between them and the owner. Pay periods already followed this.
create policy payout_items_own_pay on public.payout_items as restrictive for select to authenticated
  using (payee_kind <> 'staff' or payee_id = (select auth.uid()) or (select public.my_role()) is distinct from 'staff');

-- 2. Lists that mix modules.
create or replace function public.issue_module(p_kind text) returns text language sql immutable set search_path = public as $$
  select case
    when p_kind in ('stalled_application', 'missing_documents', 'approved_not_live', 'lead_review') then 'applications'
    when p_kind in ('awaiting_settlement', 'awaiting_residual', 'inactive_merchant', 'merchant_inactive') then 'merchants'
    when p_kind in ('late_statement', 'feed_incident', 'feed_stale', 'residual_variance') then 'residuals'
    when p_kind in ('missing_deposit', 'deposit_gap') then 'money'
    when p_kind in ('dispute_deadline', 'unanswered_support', 'mailbox_down', 'case_overdue') then 'cases'
    when p_kind = 'unreturned_terminal' then 'equipment' end
$$;
create policy follow_ups_module_view on public.follow_ups as restrictive for select to authenticated
  using ((select public.my_role()) is distinct from 'staff' or coalesce(public.module_ok(public.issue_module(kind), 'view'), false));
create policy alerts_module_view on public.alerts as restrictive for select to authenticated
  using ((select public.my_role()) is distinct from 'staff' or audience = 'user' or public.issue_module(kind) is null or public.module_ok(public.issue_module(kind), 'view'));

create or replace function public.mark_alert_read(p_id bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  update public.alerts set read_by = auth.uid(), read_at = now()
   where id = p_id and read_at is null
     and ((audience = 'user' and profile_id = auth.uid())
          or (audience = 'staff' and public.is_staff() and (public.issue_module(kind) is null or public.module_ok(public.issue_module(kind), 'view')))
          or (audience = 'owner' and public.is_owner()) or (audience = 'private' and public.is_private_owner()));
end $$;

-- 3. The audit log holds copies of records from every module. Staff see an entry only when they could
--    see the record. A table that is not listed here is for the owner alone, and a test checks the list.
create or replace function public.audit_table_modules(p_table text) returns text[] language sql immutable set search_path = public as $$
  select case
    when p_table in ('app', 'profiles', 'processors', 'programs', 'departments', 'app_settings', 'ops_settings', 'follow_up_rules', 'connection_routes', 'continuity_contacts',
                     'rehearsals', 'staff_absences', 'staff_records', 'period_locks', 'tasks', 'task_requests', 'meetings', 'relationship_periods') then '{}'::text[]
    when p_table in ('merchants', 'merchant_notes', 'merchant_contacts', 'merchant_change_requests', 'legal_entities', 'business_owners', 'merchant_groups', 'sites', 'contacts', 'contact_links', 'account_milestones') then '{merchants}'
    when p_table in ('leads', 'lead_stage_events', 'referral_claims', 'applications', 'application_templates', 'application_proofs', 'program_rules', 'eligibility_reviews', 'revenue_estimates') then '{applications}'
    when p_table in ('cases', 'case_types', 'case_templates', 'case_tasks', 'case_task_files', 'ai_drafts', 'processor_lookups', 'mailbox_accounts') then '{cases}'
    when p_table in ('iso_partners', 'referral_partners', 'partner_details') then '{partners}'
    when p_table in ('residual_imports', 'residual_lines', 'residual_corrections', 'correction_requests', 'line_adjustments', 'line_allocations', 'line_questions', 'statement_exceptions', 'import_layouts',
                     'split_rules', 'split_rule_steps', 'migration_batches', 'migration_items', 'legacy_totals', 'parallel_closes', 'sheet_sources', 'sheet_rows') then '{residuals}'
    when p_table in ('deposits', 'payee_periods', 'payee_bank_accounts', 'payout_batches', 'payout_items', 'payout_transfers', 'bank_references', 'payee_requirements', 'payee_exceptions') then '{money}'
    when p_table = 'payee_documents' then '{partners,money}'
    when p_table in ('agreements', 'agreement_templates', 'vault_documents', 'ds_templates', 'ds_envelopes', 'ds_documents', 'ds_recipients') then '{documents}'
    when p_table in ('terminals', 'terminal_costs') then '{equipment}'
    -- Owner only: business costs, item rates, comparisons, portfolios, processor cost terms, access records and so on.
    end
$$;
create or replace function public.audit_open_tables() returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(t.name), '{}') from (select relname::text as name from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' union all select 'app') t
   where public.audit_table_modules(t.name) = '{}' or public.module_any(public.audit_table_modules(t.name), 'view')
$$;
drop policy audit_module_view on public.audit_log;
drop function public.hidden_audit_tables();
create policy audit_log_module_view on public.audit_log as restrictive for select to authenticated
  using ((select public.my_role()) is distinct from 'staff' or (
    table_name = any ((select public.audit_open_tables())::text[])
    and (coalesce(new_data, old_data) ->> 'payee_kind' is distinct from 'staff' or coalesce(new_data, old_data) ->> 'payee_id' = (select auth.uid())::text)
    and (table_name not in ('tasks', 'meetings')
         or ((coalesce(new_data, old_data) ->> 'lead_id' is null or (select public.module_ok('applications', 'view')))
             and (coalesce(new_data, old_data) ->> 'merchant_id' is null or (select public.module_ok('merchants', 'view')))))
    and (table_name <> 'relationship_periods'
         or case when coalesce(new_data, old_data) ->> 'kind' = 'partner_parent' then (select public.module_ok('partners', 'view')) else (select public.module_ok('merchants', 'view')) end)));

-- 4. This view reads with its owner's rights, so the table's module rule never reached it.
create or replace view public.pricing_schedules_view with (security_barrier = true) as
  select id, name, processor_id, program_id, mode, bands, flat_rate, pct, fixed_fee, min_fee,
         case when public.is_owner() then reference_rate end as reference_rate, effective_from, effective_to, created_at
    from public.pricing_schedules
   where public.is_private_owner()
      or (public.is_staff() and public.module_ok('pricing', 'view') and public.processor_is_open(processor_id) and public.program_is_public(program_id) and (reference_rate is null or public.is_owner()));

-- 5. Functions. The check is added as the first statement; the rest of each function stays as it was.
do $$
declare r record; v_def text; v_new text; v_oid oid; n int;
begin
  for r in select * from (values
    ('accept_partner_lead', 'applications', 'edit'), ('add_referral_claim', 'applications', 'edit'), ('move_lead_stage', 'applications', 'edit'), ('resubmit_application', 'applications', 'edit'),
    ('convert_lead', 'applications', 'edit'), ('convert_lead', 'merchants', 'edit'),
    ('request_merchant_change', 'merchants', 'edit'), ('cancel_merchant_change', 'merchants', 'edit'), ('create_site', 'merchants', 'edit'), ('set_relationship', 'merchants', 'edit'),
    ('request_correction', 'residuals', 'edit'), ('cancel_correction_request', 'residuals', 'edit'), ('answer_line_question', 'residuals', 'edit'),
    ('import_statement', 'residuals', 'edit'), ('import_items', 'residuals', 'edit'), ('decide_sheet_row', 'residuals', 'edit'),
    ('activity_review', 'residuals', 'view'), ('preview_split', 'residuals', 'view'),
    ('import_deposits', 'money', 'edit'), ('reconciliation', 'money', 'view'), ('money_summary', 'money', 'view'),
    ('add_case_note', 'cases', 'edit'), ('confirm_case_identity', 'cases', 'edit'), ('decide_draft', 'cases', 'edit'), ('case_template_choices', 'cases', 'view'),
    ('save_envelope', 'documents', 'edit'), ('submit_envelope', 'documents', 'edit'), ('void_envelope', 'documents', 'edit'), ('envelope_prefill', 'documents', 'view'),
    ('schedule_cost', 'pricing', 'view')) t(fn, module, action) loop
    select count(*), min(oid::bigint)::oid into n, v_oid from pg_proc where pronamespace = 'public'::regnamespace and proname = r.fn;
    if n <> 1 then raise exception 'Expected one function named %, found %', r.fn, n; end if;
    v_def := pg_get_functiondef(v_oid);
    v_new := regexp_replace(v_def, '\nbegin\s', format(E'\nbegin\n  perform public.require_module(%L, %L);\n  ', r.module, r.action));
    if v_new = v_def then raise exception 'Could not add the module check to %', r.fn; end if;
    execute v_new;
  end loop;

  -- One-query functions: the staff branch now also needs the module.
  for r in select * from (values
    ('application_visible', 'applications'), ('contact_visible', 'merchants'), ('ds_visible', 'documents'), ('can_open_vault', 'documents'),
    ('migration_access', 'residuals'), ('parallel_compare', 'residuals'), ('period_blockers', 'residuals'),
    ('switch_blockers', 'merchants'), ('partner_tree', 'partners'), ('payee_earnings', 'money')) t(fn, module) loop
    select count(*), min(oid::bigint)::oid into n, v_oid from pg_proc where pronamespace = 'public'::regnamespace and proname = r.fn;
    if n <> 1 then raise exception 'Expected one function named %, found %', r.fn, n; end if;
    v_def := pg_get_functiondef(v_oid);
    v_new := replace(v_def, 'public.is_staff()', format('(public.is_staff() and public.module_ok(%L, ''view''))', r.module));
    if v_new = v_def then raise exception 'Could not add the module check to %', r.fn; end if;
    execute v_new;
  end loop;
end $$;

do $$
declare v_def text := pg_get_functiondef('public.continuity_impact(uuid, uuid)'::regprocedure); v_new text;
begin
  v_new := replace(v_def, 'public.staff_can_see_merchant(m.id)', 'public.staff_can_see_merchant(m.id) and public.module_ok(''merchants'', ''view'')');
  if v_new = v_def then raise exception 'Could not add the module check to continuity_impact'; end if;
  execute v_new;
end $$;

create or replace function public.case_visible(p_case_id uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.module_ok('cases', 'view') and coalesce((select public.item_visible(c.private, c.merchant_id) from public.cases c where c.id = p_case_id), false)
$$;
create or replace function public.task_open_to_me(t public.tasks) returns boolean language sql stable security definer set search_path = public as $$
  select public.is_private_owner()
      or (public.is_staff() and not t.sanitized and public.merchant_is_public(t.merchant_id) and (t.lead_id is null or public.lead_is_public(t.lead_id))
          and (((t.lead_id is null or public.module_ok('applications', 'view')) and (t.merchant_id is null or public.module_ok('merchants', 'view')))
               or coalesce(auth.uid() in (t.assigned_to, t.backup_to, t.created_by, t.assigned_by), false)))
      or (t.sanitized and auth.uid() in (t.assigned_to, t.backup_to) and public.has_program_grant(t.program_id))
$$;

-- The digest lists applications, accounts and leads together, so each line is checked on its own.
create or replace function public.morning_digest() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare d jsonb;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  d := public.digest_for(auth.uid(), public.is_private_owner());
  if not public.module_ok('applications', 'view') then d := d || '{"unassigned": []}'; end if;
  return d || jsonb_build_object('changed', (select coalesce(jsonb_agg(x order by n), '[]') from jsonb_array_elements(d -> 'changed') with ordinality e(x, n)
    where public.module_ok(case when x ->> 'href' like '/merchants/%' then 'merchants' else 'applications' end, 'view')));
end $$;

-- Any login could ask why any payee was on hold. Now only the people who work on payouts can.
do $$
declare v_def text := pg_get_functiondef('public.payee_hold_reasons(text, uuid)'::regprocedure); v_new text;
begin
  v_new := replace(v_def, $q$select coalesce(array_agg(r order by r), '{}') from ($q$,
    $q$select case when public.is_backend() or public.is_owner() or (public.is_staff() and public.module_any('{money,partners}', 'view')) then coalesce(array_agg(r order by r), '{}') end from ($q$);
  if v_new = v_def then raise exception 'Could not add the check to payee_hold_reasons'; end if;
  execute v_new;
end $$;
revoke execute on function public.payee_requirement(text, uuid, text) from public, anon, authenticated;

revoke execute on function public.module_any(text[], text), public.issue_module(text), public.audit_table_modules(text), public.audit_open_tables() from public, anon;
grant execute on function public.module_any(text[], text), public.issue_module(text), public.audit_table_modules(text), public.audit_open_tables() to authenticated, service_role;
