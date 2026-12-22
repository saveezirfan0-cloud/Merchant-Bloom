-- V6.6.1, part 5: the audit log and the restore check cover every new table.

create or replace function public.link_is_public(p_kind text, p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(case p_kind
    when 'merchant' then p_id is not null and public.merchant_is_public(p_id) when 'lead' then public.lead_is_public(p_id) when 'site' then public.site_is_public(p_id)
    when 'legal_entity' then public.entity_is_public(p_id) when 'group' then public.group_is_public(p_id)
    when 'application' then (select public.program_is_public(a.program_id) and (a.legal_entity_id is null or public.entity_is_public(a.legal_entity_id)) and (a.merchant_id is null or public.merchant_is_public(a.merchant_id)) from public.applications a where a.id = p_id)
    when 'iso' then true when 'referral' then true end, false)
$$;

-- A row whose parent is private, or already gone, is private. Everything not named keeps its earlier rule.
alter function public.audit_row_is_private(text, jsonb) rename to core_row_is_private;
create or replace function public.audit_row_is_private(p_table text, p_row jsonb) returns boolean
language plpgsql stable security definer set search_path = public as $$
begin
  if p_row is null then return false; end if;
  case p_table
    when 'merchant_groups' then return coalesce((p_row ->> 'private')::boolean, true) or not public.group_is_public((p_row ->> 'id')::uuid);
    when 'sites' then return coalesce((p_row ->> 'private')::boolean, true) or not public.site_is_public((p_row ->> 'id')::uuid);
    when 'legal_entities' then return coalesce((p_row ->> 'private')::boolean, false) or not public.entity_is_public((p_row ->> 'id')::uuid);
    when 'relationship_periods' then
      return case when p_row ->> 'kind' like 'account_%' then not public.merchant_is_public((p_row ->> 'child_id')::uuid) when p_row ->> 'kind' = 'site_entity' then not public.site_is_public((p_row ->> 'child_id')::uuid)
        when p_row ->> 'kind' = 'entity_group' then not (public.entity_is_public((p_row ->> 'child_id')::uuid) and public.group_is_public((p_row ->> 'parent_id')::uuid)) else p_row ->> 'kind' <> 'partner_parent' end;
    when 'contacts' then return exists (select 1 from public.contact_links l where l.contact_id = (p_row ->> 'id')::uuid and not public.link_is_public(l.link_kind, l.link_id));
    when 'contact_links' then return not public.link_is_public(p_row ->> 'link_kind', (p_row ->> 'link_id')::uuid);
    when 'applications' then return not public.program_is_public((p_row ->> 'program_id')::uuid) or not public.link_is_public('application', (p_row ->> 'id')::uuid);
    when 'application_proofs', 'eligibility_reviews' then return not public.link_is_public('application', (p_row ->> 'application_id')::uuid);
    when 'revenue_estimates' then return (p_row ->> 'application_id' is not null and not public.link_is_public('application', (p_row ->> 'application_id')::uuid)) or (p_row ->> 'merchant_id' is not null and not public.merchant_is_public((p_row ->> 'merchant_id')::uuid));
    when 'application_templates', 'program_rules', 'rate_schedules', 'case_templates' then return p_row ->> 'program_id' is not null and not public.program_is_public((p_row ->> 'program_id')::uuid);
    when 'rate_lines' then return coalesce((select r.program_id is not null and not public.program_is_public(r.program_id) from public.rate_schedules r where r.id = (p_row ->> 'schedule_id')::uuid), true);
    when 'account_milestones', 'bank_references' then return not public.merchant_is_public((p_row ->> 'merchant_id')::uuid);
    when 'terminal_costs' then return coalesce((select not public.merchant_is_public(t.merchant_id) from public.terminals t where t.id = (p_row ->> 'terminal_id')::uuid), true) or not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid);
    when 'case_tasks' then return coalesce((select c.private or not public.merchant_is_public(c.merchant_id) from public.cases c where c.id = (p_row ->> 'case_id')::uuid), true);
    when 'case_task_files' then return coalesce((select c.private or not public.merchant_is_public(c.merchant_id) from public.case_tasks t join public.cases c on c.id = t.case_id where t.id = (p_row ->> 'case_task_id')::bigint), true);
    when 'ds_envelopes' then return coalesce((p_row ->> 'private')::boolean, true) or not public.link_is_public(p_row ->> 'link_kind', (p_row ->> 'link_id')::uuid);
    when 'ds_documents', 'ds_recipients' then return coalesce((select e.private or not public.link_is_public(e.link_kind, e.link_id) from public.ds_envelopes e where e.id = (p_row ->> 'envelope_id')::uuid), true);
    when 'sheet_rows' then return coalesce((p_row ->> 'private')::boolean, true);
    when 'portfolio_valuations', 'direct_cost_confirmations', 'termination_reviews', 'ds_settings', 'sheet_sources', 'module_grants' then return true;
    else return public.core_row_is_private(p_table, p_row);
  end case;
end $$;

-- Someone without a module does not read that module's history either.
create or replace function public.hidden_audit_tables() returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(t), '{}') from (values
    ('money', array['bank_references', 'payee_bank_accounts', 'payee_documents', 'payee_requirements', 'payee_exceptions', 'payout_batches', 'payout_items', 'payout_transfers', 'payee_periods', 'deposits']),
    ('residuals', array['residual_lines', 'residual_corrections', 'correction_requests', 'residual_imports', 'line_adjustments', 'line_allocations', 'revenue_estimates']),
    ('pricing', array['rate_schedules', 'rate_lines', 'pricing_schedules', 'item_rates', 'split_rules', 'split_rule_steps']),
    ('applications', array['applications', 'application_proofs', 'eligibility_reviews', 'application_templates', 'program_rules']),
    ('cases', array['cases', 'case_tasks', 'case_task_files', 'ai_drafts']),
    ('documents', array['vault_documents', 'ds_envelopes', 'ds_documents', 'ds_recipients', 'ds_templates', 'signing_envelopes', 'agreement_templates']),
    ('equipment', array['terminals', 'terminal_costs']),
    ('partners', array['iso_partners', 'referral_partners', 'partner_details'])) m(module, tables), unnest(m.tables) t
   where not public.module_ok(m.module, 'view')
$$;
create policy audit_module_view on public.audit_log as restrictive for select to authenticated using (table_name <> all ((select public.hidden_audit_tables())::text[]));

-- Every table is checked, so a table added later cannot be forgotten. Only running state is left out.
create or replace function public.data_manifest() returns table (table_name text, row_count bigint, content_hash text)
language plpgsql stable security definer set search_path = public as $$
declare t text;
begin
  if not (public.is_private_owner() or public.is_backend()) then raise exception 'Only the designated owner can run the restore check.' using errcode = '42501'; end if;
  for t in select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname <> all (array['job_heartbeats', 'rate_limit_hits', 'signing_secrets', 'profiles', 'invitations']) order by c.relname loop
    return query execute format('select %L::text, count(*), coalesce(md5(string_agg(md5(x::text), '''' order by md5(x::text))), md5('''')) from public.%I x', t, t);
  end loop;
end $$;

revoke execute on function public.link_is_public(text, uuid), public.core_row_is_private(text, jsonb), public.audit_row_is_private(text, jsonb), public.hidden_audit_tables() from public, anon, authenticated;
grant execute on function public.link_is_public(text, uuid), public.core_row_is_private(text, jsonb), public.audit_row_is_private(text, jsonb) to service_role;
grant execute on function public.hidden_audit_tables() to authenticated, service_role;
