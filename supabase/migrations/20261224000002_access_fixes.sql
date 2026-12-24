-- Closes the ways around the access rules that the database review found: concealed records in the
-- history, in import files and in lists; writes that skipped their approval; and helper functions
-- that answered anyone.

-- Small in-place changes to existing functions. Each piece of text must be there exactly once.
create or replace function pg_temp.patch(p_fn text, p_old text, p_new text) returns void language plpgsql as $$
declare v_def text; v_oid oid; n int;
begin
  select count(*), min(oid::bigint)::oid into n, v_oid from pg_proc where pronamespace = 'public'::regnamespace and proname = p_fn;
  if n <> 1 then raise exception 'Expected one function named %, found %', p_fn, n; end if;
  v_def := pg_get_functiondef(v_oid);
  if (length(v_def) - length(replace(v_def, p_old, ''))) / length(p_old) <> 1 then raise exception 'Could not change %', p_fn; end if;
  execute replace(v_def, p_old, p_new);
end $$;

-- 1. The audit log. An entry used to be marked private once, when it was written, so records that were
--    linked or restricted later stayed readable. Now the records decide each time the log is read.
--    This schema is not part of the API: the rules below can use the lists, a login cannot ask for them.
create schema if not exists internal;
revoke all on schema internal from public;
grant usage on schema internal to authenticated, service_role;

-- Every concealed record, worked out once per query. The rules are those of merchant_is_public(),
-- entity_is_public() and so on, written for whole tables; a test compares the two.
create function internal.hidden_records() returns jsonb language sql stable security definer set search_path = public as $$
  with processor as materialized (select id from processors where visibility <> 'open'),
  program as materialized (select id from programs where owner_only or processor_id in (select id from processor)),
  merchant as materialized (select id, processor_id, mid from merchants where restricted or program_id in (select id from program)),
  entity as materialized (
    select e.id from legal_entities e left join merchants m on m.legal_entity_id = e.id
     group by e.id having e.private or (count(m.id) > 0 and bool_and(m.id in (select id from merchant)))),
  site as materialized (
    select s.id from sites s left join merchants m on m.site_id = s.id
     group by s.id having s.private or (count(m.id) > 0 and bool_and(m.id in (select id from merchant)))
        or coalesce(related_parent('site_entity', s.id) in (select id from entity), true)),
  lead as materialized (select id from leads where processor_id in (select id from processor) or merchant_id in (select id from merchant)),
  linked as materialized (
    select id from merchant union all select id from entity union all select id from site union all select id from lead
    union all select id from merchant_groups where not group_is_public(id)
    union all select id from applications where program_id in (select id from program) or merchant_id in (select id from merchant) or legal_entity_id in (select id from entity)),
  "case" as materialized (select id from cases where private or merchant_id in (select id from merchant))
  select coalesce(jsonb_object_agg(k, 1), '{}') from (
    select id::text k from linked union all select id::text from processor union all select id::text from program union all select id::text from "case"
    union all select 'case_tasks:' || id from case_tasks where case_id in (select id from "case")
    union all select 'sheet_rows:' || id from sheet_rows where private
    union all select contact_id::text from contact_links where link_id in (select id from linked)
    union all select id::text from ds_envelopes where private or link_id in (select id from linked)
    union all select id::text from vault_documents where private or merchant_id in (select id from merchant) or lead_id in (select id from lead)
    union all select id::text from tasks where sanitized or merchant_id in (select id from merchant) or lead_id in (select id from lead)
    union all select id::text from terminals where merchant_id in (select id from merchant)
    union all select id::text from split_rules where merchant_id in (select id from merchant)
    union all select id::text from rate_schedules where program_id in (select id from program)
    -- A file is hidden when anything in it is.
    union all select id::text from residual_imports where processor_id in (select id from processor)
    union all select import_id::text from residual_lines where merchant_id in (select id from merchant) or program_id in (select id from program)
    union all select import_id::text from statement_exceptions where import_id is not null and merchant_id in (select id from merchant)
    union all select i.id::text from residual_imports i cross join lateral jsonb_array_elements(i.issues) x join merchant m on m.mid = x ->> 'mid' and m.processor_id = i.processor_id) h
$$;
create function internal.hidden_lines() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(l.id, 1), '{}') from residual_lines l
   where l.processor_id in (select id from processors where visibility <> 'open')
      or l.program_id in (select g.id from programs g join processors p on p.id = g.processor_id where g.owner_only or p.visibility <> 'open')
      or l.merchant_id in (select m.id from merchants m left join programs g on g.id = m.program_id left join processors p on p.id = g.processor_id where m.restricted or g.owner_only or p.visibility <> 'open')
$$;
-- The records one side of an entry is about.
create function internal.audit_refs(p_table text, d jsonb) returns text[] language sql immutable as $$
  select array[d ->> 'id', p_table || ':' || (d ->> 'id'), d ->> 'merchant_id', d ->> 'program_id', d ->> 'processor_id', d ->> 'lead_id', d ->> 'case_id', 'case_tasks:' || (d ->> 'case_task_id'),
    d ->> 'application_id', d ->> 'link_id', d ->> 'child_id', d ->> 'parent_id', d ->> 'envelope_id', d ->> 'terminal_id', d ->> 'rule_id', d ->> 'schedule_id', d ->> 'task_id',
    case when p_table = 'business_owners' then d ->> 'legal_entity_id' end]
$$;
revoke execute on all functions in schema internal from public;
grant execute on all functions in schema internal to authenticated, service_role;

drop policy audit_select on public.audit_log;
create policy audit_select on public.audit_log for select to authenticated using (
  (select public.is_private_owner()) or ((select public.is_staff()) and not private
    and not coalesce((select internal.hidden_records()) ?| internal.audit_refs(table_name, new_data), false)
    and not coalesce((select internal.hidden_records()) ?| internal.audit_refs(table_name, old_data), false)
    and not coalesce(case when table_name in ('residual_corrections', 'correction_requests', 'line_adjustments', 'line_allocations', 'line_questions', 'statement_exceptions')
                          then (select internal.hidden_lines()) ? (coalesce(new_data, old_data) ->> 'residual_line_id') end, false)));

-- 2. Import files. The original file is shown only when every account in it may be seen, and the row
--    notes, which name MIDs, are read through a function that leaves the concealed ones out.
drop policy residual_import_files_select on public.residual_import_files;
create policy residual_import_files_select on public.residual_import_files for select to authenticated using (
  (select public.is_private_owner()) or ((select public.is_staff()) and not (select internal.hidden_records()) ? import_id::text));

revoke select on public.residual_imports from authenticated;
do $$
begin
  execute (select format('grant select (%s) on public.residual_imports to authenticated', string_agg(quote_ident(attname), ', ' order by attnum))
             from pg_attribute where attrelid = 'public.residual_imports'::regclass and attnum > 0 and not attisdropped and attname <> 'issues');
end $$;
create function public.import_issues(p_import_id uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by n), '[]') from public.residual_imports i cross join lateral jsonb_array_elements(i.issues) with ordinality e(x, n)
   where i.id = p_import_id
     and (public.is_private_owner() or (public.is_staff() and public.module_any('{residuals,money}', 'view') and public.processor_is_open(i.processor_id)
          and not exists (select 1 from public.merchants m where m.processor_id = i.processor_id and m.mid = x ->> 'mid' and not public.merchant_is_public(m.id))))
$$;
revoke execute on function public.import_issues(uuid) from public, anon;
grant execute on function public.import_issues(uuid) to authenticated, service_role;

-- 3. Another owner could deactivate, demote or sign out the designated owner by editing the login.
--    A change of e-mail in the sign-in service has no user, and still comes through.
select pg_temp.patch('guard_profile_changes', '  if new.id = auth.uid() and', $q$  if old.is_designated_owner and old.id <> auth.uid()
     and (new.role, new.active, new.sessions_from, new.email) is distinct from (old.role, old.active, old.sessions_from, old.email) then
    raise exception 'Only the designated owner can change this login.' using errcode = '42501';
  end if;
  if new.id = auth.uid() and$q$);

-- 4. Lists and counts that included concealed accounts.
select pg_temp.patch('connection_health', $q$m.status = 'active' and m.merged_into is null$q$, $q$m.status = 'active' and m.merged_into is null and (not m.restricted or public.is_private_owner() or public.is_backend())$q$);
select pg_temp.patch('digest_for', $q$'withdrawn_after') and (p_private or (public.program_is_public(a.program_id) and $q$, $q$'withdrawn_after') and (p_private or (public.program_is_public(a.program_id) and public.merchant_is_public(a.merchant_id) and $q$);
select pg_temp.patch('digest_for', $q$where e.created_at > since.t and (p_private or (public.program_is_public(a.program_id) and $q$, $q$where e.created_at > since.t and (p_private or (public.program_is_public(a.program_id) and public.merchant_is_public(a.merchant_id) and $q$);

-- 5. "Two-factor for everyone" now covers the accountant and merchant logins too.
select pg_temp.patch('my_merchant_id', $q$public.my_role()::text = 'merchant'$q$, $q$public.my_role()::text = 'merchant' and public.iso_mfa_satisfied()$q$);
select pg_temp.patch('cpa_export', $q$public.my_role()::text = 'cpa'$q$, $q$(public.my_role()::text = 'cpa' and public.iso_mfa_satisfied())$q$);
select pg_temp.patch('cpa_summary', $q$public.my_role()::text = 'cpa'$q$, $q$(public.my_role()::text = 'cpa' and public.iso_mfa_satisfied())$q$);

-- 6. Partners read their accounts through this list, which has no internal working fields. It reads
--    with its owner's rights, so its own condition is the whole rule.
create view public.partner_merchants with (security_barrier = true) as
  select id, mid, dba_name, legal_name, iso_partner_id, processor, status, split_pct_override, contact_name, contact_email, contact_phone,
         city, state, opened_on, processor_id, program_id, location_name, product, merged_into, closed_on, created_at
    from public.merchants
   where iso_partner_id = public.my_iso_partner_id() and not restricted and public.program_is_public(program_id);
revoke all on public.partner_merchants from public, anon, authenticated;
grant select on public.partner_merchants to authenticated, service_role;
drop policy merchants_select on public.merchants;
create policy merchants_select on public.merchants for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and not restricted and public.program_is_public(program_id)));

-- 7. An owner can correct only a line they can see.
drop policy corrections_owner_insert on public.residual_corrections;
create policy corrections_owner_insert on public.residual_corrections for insert to authenticated
  with check (public.is_owner() and public.staff_can_see_line(residual_line_id));

-- 8. A device is retired, never erased with its history.
revoke delete on public.terminals from authenticated;
alter table public.terminal_moves drop constraint terminal_moves_terminal_id_fkey, add constraint terminal_moves_terminal_id_fkey foreign key (terminal_id) references public.terminals (id) on delete restrict;
alter table public.terminal_costs drop constraint terminal_costs_terminal_id_fkey, add constraint terminal_costs_terminal_id_fkey foreign key (terminal_id) references public.terminals (id) on delete restrict;

-- 9. Referral credit follows an accepted claim on accounts as it does on leads, and a new account
--    cannot arrive with activity or a proof that nobody recorded.
select pg_temp.patch('guard_merchant_assignment', E'  if tg_op = ''INSERT'' then\n', $q$  if new.referral_partner_id is distinct from (case when tg_op = 'UPDATE' then old.referral_partner_id end) and coalesce(current_setting('mb.lead_internal', true), '') <> 'on' then
    raise exception 'Referral credit follows an accepted claim.' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' then
$q$);
select pg_temp.patch('convert_lead', '  insert into public.merchants (', E'  perform set_config(''mb.lead_internal'', ''on'', true);\n  insert into public.merchants (');
select pg_temp.patch('guard_account_state', '  if (new.live_since,', $q$  if tg_op = 'INSERT' then
    if num_nonnulls(new.live_since, new.closed_on, new.suspended_on, new.issuance_ref) > 0 then raise exception 'Register the account with its proof, then record its activity.' using errcode = 'P0001'; end if;
    return new;
  end if;
  if (new.live_since,$q$);
create or replace trigger guard_account_state before insert or update on public.merchants for each row execute function public.guard_account_state();

-- 10. A signature is evidence: once signed, an agreement is sealed, not voided.
select pg_temp.patch('void_envelope', $q$  if e.status = 'completed' then$q$, $q$  if e.status = 'signed' then raise exception 'This agreement is already signed. Seal it instead.' using errcode = 'P0001'; end if;
  if e.status = 'completed' then$q$);

-- 11. Helpers that answered about records the caller cannot see.
select pg_temp.patch('ds_hash', E'where envelope_id = p_id))::text)', E'where envelope_id = p_id))::text)\n   where public.is_backend() or public.ds_visible(p_id)');
select pg_temp.patch('preview_split', 'from public.split_rules where id = p_rule_id', 'from public.split_rules where id = p_rule_id and (merchant_id is null or public.staff_can_see_merchant(merchant_id))');
select pg_temp.patch('create_application', $q$    if found then return jsonb_build_object('id', v.id$q$, $q$    if found and not (public.is_backend() or public.application_visible(v.id)) then raise exception 'Application not found.'; end if;
    if found then return jsonb_build_object('id', v.id$q$);
select pg_temp.patch('create_application', 'select a.ref into v_dup', $q$select case when public.is_backend() or public.application_visible(a.id) then a.ref else 'on file' end into v_dup$q$);
select pg_temp.patch('open_case', $q$  if nullif(p ->> 'open_key', '') is not null then$q$, $q$  if nullif(p ->> 'terminal_id', '') is not null and not exists (select 1 from public.terminals d where d.id = (p ->> 'terminal_id')::uuid and public.staff_can_see_merchant(d.merchant_id)) then raise exception 'Device not found.'; end if;
  if nullif(p ->> 'open_key', '') is not null then$q$);
select pg_temp.patch('share_merchant_contact', $q$l.link_kind = 'merchant' and public.merchant_is_public(l.link_id) <> $q$, $q$public.link_is_public(l.link_kind, l.link_id) <> $q$);
-- A merchant's login names the merchant.
drop policy profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (public.is_staff() and (merchant_id is null or public.staff_can_see_merchant(merchant_id))));

-- 12. Sign-ins and downloads are recorded by the app itself, so nobody can write their own entries.
drop function public.log_event(text, jsonb);
create function public.log_event(p_action text, p_details jsonb, p_actor uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if p_action not in ('sign_in', 'sign_out', 'export', 'password_changed', 'mfa_enrolled', 'mfa_removed', 'access_denied') then
    raise exception 'Unknown audit event %', p_action;
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (p_actor, (select email from public.profiles where id = p_actor), p_action, 'app', p_actor::text, coalesce(p_details, '{}'));
end $$;
revoke execute on function public.log_event(text, jsonb, uuid) from public, anon, authenticated;
grant execute on function public.log_event(text, jsonb, uuid) to service_role;
select pg_temp.patch('password_changed', $q$log_event('password_changed', '{}'::jsonb)$q$, $q$log_event('password_changed', '{}', auth.uid())$q$);

-- 13. Emptying a table is not covered by the append-only rules, and no login needs it.
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
alter default privileges in schema public revoke truncate, references, trigger on tables from anon, authenticated;
