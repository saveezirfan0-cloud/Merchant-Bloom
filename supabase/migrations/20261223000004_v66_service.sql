-- V6.6.1, part 4: service case templates, bank register, payout checklist, termination review, equipment lifecycle,
-- DocuSign packages and the company workbook. No function here moves money or submits anything to a processor.

-- ================================================================ service cases
create table public.case_types (
  code text primary key check (code ~ '^[a-z][a-z0-9_]{2,60}$'), label text not null, category text not null, department text not null, description text,
  case_kind text not null default 'support' check (case_kind in ('support', 'dispute', 'equipment', 'feed', 'reconciliation', 'question')), active boolean not null default true, sort int not null default 0
);
create table public.case_templates (
  id uuid primary key default gen_random_uuid(), type_code text not null references public.case_types(code), program_id uuid references public.programs(id),  -- null: every program
  name text not null check (length(btrim(name)) >= 2), description text, version int not null default 1, is_default boolean not null default false, active boolean not null default true,
  tasks jsonb not null check (jsonb_typeof(tasks) = 'array' and jsonb_array_length(tasks) > 0), created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create unique index case_templates_default_idx on public.case_templates (type_code, coalesce(program_id, '00000000-0000-0000-0000-000000000000')) where is_default and active;
create unique index case_templates_version_idx on public.case_templates (type_code, coalesce(program_id, '00000000-0000-0000-0000-000000000000'), name, version);
alter table public.cases add column type_code text references public.case_types(code), add column template_id uuid references public.case_templates(id), add column template_choice text, add column open_key text unique, add column application_id uuid references public.applications(id);
create index cases_type_idx on public.cases (type_code);
create index cases_template_idx on public.cases (template_id);
create index cases_application_idx on public.cases (application_id);
create table public.case_tasks (
  id bigint generated always as identity primary key, case_id uuid not null references public.cases(id) on delete cascade, seq int not null, title text not null, department text, instructions text,
  day_offset int not null, due_on date not null, required boolean not null, needs_attachment boolean not null, status text not null default 'open' check (status in ('open', 'done', 'exception')),
  assigned_to uuid references public.profiles(id) on delete set null, done_by uuid references public.profiles(id) on delete set null, done_at timestamptz, note text, unique (case_id, seq)
);
create table public.case_checks (
  id bigint generated always as identity primary key, case_task_id bigint not null references public.case_tasks(id) on delete cascade, seq int not null, section text, label text not null, required boolean not null default true,
  done boolean not null default false, done_by uuid references public.profiles(id) on delete set null, done_at timestamptz, unique (case_task_id, seq)
);
create table public.case_task_files (
  id bigint generated always as identity primary key, case_task_id bigint not null references public.case_tasks(id) on delete cascade, vault_document_id uuid not null references public.vault_documents(id),
  added_by uuid default auth.uid() references public.profiles(id) on delete set null, added_at timestamptz not null default now(), unique (case_task_id, vault_document_id)
);

create or replace function public.save_case_template(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; t jsonb; n int; v_prog uuid := nullif(p ->> 'program_id', '')::uuid; v_def boolean := coalesce((p ->> 'is_default')::boolean, false);
begin
  if not public.is_owner() then raise exception 'Only the owner can change case templates.' using errcode = '42501'; end if;
  if v_prog is not null and not (public.is_private_owner() or public.program_is_public(v_prog)) then raise exception 'Program not found.'; end if;
  if jsonb_typeof(p -> 'tasks') is distinct from 'array' or jsonb_array_length(p -> 'tasks') = 0 then raise exception 'Add at least one task.' using errcode = 'P0001'; end if;
  for t in select * from jsonb_array_elements(p -> 'tasks') loop
    if length(btrim(coalesce(t ->> 'title', ''))) < 2 or coalesce(t ->> 'days', '') !~ '^[0-9]{1,3}$' then raise exception 'Every task needs a title and a number of days.' using errcode = 'P0001'; end if;
  end loop;
  select coalesce(max(version), 0) + 1 into n from public.case_templates where type_code = p ->> 'type_code' and program_id is not distinct from v_prog and name = btrim(p ->> 'name');
  update public.case_templates set active = false, is_default = false where type_code = p ->> 'type_code' and program_id is not distinct from v_prog and name = btrim(p ->> 'name') and active;
  if v_def and exists (select 1 from public.case_templates where type_code = p ->> 'type_code' and program_id is not distinct from v_prog and is_default and active) then raise exception 'This case type already has a default here. Turn that one off first.' using errcode = 'P0001'; end if;
  insert into public.case_templates (type_code, program_id, name, description, version, is_default, tasks) values (p ->> 'type_code', v_prog, btrim(p ->> 'name'), p ->> 'description', n, v_def, p -> 'tasks') returning id into v;
  return v;
end $$;
-- The default for the account's own program wins over the general default. No default is reported as such, never guessed.
create or replace function public.case_template_choices(p_type text, p_merchant uuid default null) returns table (template_id uuid, name text, version int, scope text, preselected boolean, steps int)
language plpgsql stable security definer set search_path = public as $$
declare v_prog uuid;
begin
  if not public.is_staff() or not public.merchant_is_public(p_merchant) and not public.is_private_owner() then raise exception 'Not found.'; end if;
  select program_id into v_prog from public.merchants where id = p_merchant;
  return query with c as (select t.*, case when t.program_id is null then 'every program' else 'this program' end sc from public.case_templates t where t.type_code = p_type and t.active and (t.program_id is null or t.program_id = v_prog)),
  d as (select id from c where is_default order by program_id nulls last limit 1)
  select c.id, c.name, c.version, c.sc, c.id = (select id from d), jsonb_array_length(c.tasks) from c order by (c.id = (select id from d)) desc nulls last, c.name;
end $$;

create or replace function public.open_case(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; ct public.case_types; t public.case_templates; v_m uuid := nullif(p ->> 'merchant_id', '')::uuid; v_def uuid; v_choice text; j jsonb; k jsonb; i int := 0; n int; v_task bigint; v_today date := public.eastern_today(); v_app uuid := nullif(p ->> 'application_id', '')::uuid;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('cases', 'edit');
  if v_m is not null and not public.link_visible('merchant', v_m) then raise exception 'Merchant not found.'; end if;
  if v_app is not null and not public.application_visible(v_app) then raise exception 'Application not found.'; end if;
  if nullif(p ->> 'open_key', '') is not null then
    select id into v from public.cases where open_key = p ->> 'open_key';
    if found then if public.case_visible(v) then return v; end if; raise exception 'Case not found.'; end if;
  end if;
  select * into ct from public.case_types where code = p ->> 'type_code' and active; if not found then raise exception 'Choose a case type.' using errcode = 'P0001'; end if;
  select template_id into v_def from public.case_template_choices(ct.code, v_m) where preselected;
  if p ->> 'template_id' = 'none' then
    if length(btrim(coalesce(p ->> 'choice_reason', ''))) < 3 then raise exception 'Say why this case needs no steps.' using errcode = 'P0001'; end if;
    v_choice := 'No template: ' || btrim(p ->> 'choice_reason');
  else
    select * into t from public.case_templates where id = coalesce(nullif(p ->> 'template_id', '')::uuid, v_def) and type_code = ct.code and active;
    if not found or not exists (select 1 from public.case_template_choices(ct.code, v_m) c where c.template_id = t.id) then raise exception 'This case type has no default steps. Choose a template, or open it without steps and say why.' using errcode = 'P0001'; end if;
    v_choice := case when t.id = v_def then 'Default' else 'Chosen' end || ': ' || t.name || ' v' || t.version;
  end if;
  insert into public.cases (kind, subject, description, merchant_id, terminal_id, assigned_to, backup_to, priority, due_at, type_code, template_id, template_choice, open_key, application_id)
  values (ct.case_kind, btrim(p ->> 'subject'), nullif(btrim(p ->> 'description'), ''), v_m, nullif(p ->> 'terminal_id', '')::uuid, nullif(p ->> 'assigned_to', '')::uuid, nullif(p ->> 'backup_to', '')::uuid, coalesce(nullif(p ->> 'priority', ''), 'normal'),
          nullif(p ->> 'due_at', '')::timestamptz, ct.code, t.id, v_choice, nullif(p ->> 'open_key', ''), v_app) returning id into v;
  if t.id is not null then
    for j in select * from jsonb_array_elements(t.tasks) loop
      i := i + 1; n := 0;
      insert into public.case_tasks (case_id, seq, title, department, instructions, day_offset, due_on, required, needs_attachment) values (v, i, j ->> 'title', j ->> 'department', j ->> 'instructions', (j ->> 'days')::int, v_today + (j ->> 'days')::int, coalesce((j ->> 'required')::boolean, true), coalesce((j ->> 'attachment')::boolean, false)) returning id into v_task;
      for k in select * from jsonb_array_elements(coalesce(j -> 'checks', '[]')) loop
        n := n + 1; insert into public.case_checks (case_task_id, seq, section, label, required) values (v_task, n, k ->> 'section', k ->> 'label', coalesce((k ->> 'required')::boolean, true));
      end loop;
    end loop;
  end if;
  return v;
end $$;
create or replace function public.case_blockers(p_task bigint) returns text[]
language sql stable security definer set search_path = public as $$
  with t as (select * from public.case_tasks where id = p_task)
  select coalesce(array_agg(b), '{}') from (
    select 'Finish step ' || x.seq || ' first: ' || x.title b from public.case_tasks x join t on t.case_id = x.case_id and x.seq < t.seq where x.required and x.status = 'open'
    union all select 'Check: ' || k.label from public.case_checks k where k.case_task_id = p_task and k.required and not k.done
    union all select 'Attach a document from the vault' from t where t.needs_attachment and not exists (select 1 from public.case_task_files f join public.vault_documents d on d.id = f.vault_document_id where f.case_task_id = p_task and d.purged_at is null and d.status <> 'rejected')) q
  where exists (select 1 from t where public.is_backend() or public.case_visible(t.case_id))
$$;
create or replace function public.case_step(p_task bigint, p_action text, p_value text default null) returns void
language plpgsql security definer set search_path = public as $$
declare t public.case_tasks; c public.cases; v_b text[]; d public.vault_documents;
begin
  perform public.require_module('cases', 'edit');
  select * into t from public.case_tasks where id = p_task for update;
  if not found or not public.case_visible(t.case_id) then raise exception 'Case not found.'; end if;
  select * into c from public.cases where id = t.case_id;
  if c.status in ('resolved', 'closed') then raise exception 'This case is closed.' using errcode = 'P0001'; end if;
  if t.status <> 'open' and p_action <> 'reopen' then raise exception 'This step is finished.' using errcode = 'P0001'; end if;
  case p_action
    when 'check', 'uncheck' then
      update public.case_checks set done = p_action = 'check', done_by = case when p_action = 'check' then auth.uid() end, done_at = case when p_action = 'check' then now() end where id = p_value::bigint and case_task_id = p_task;
      if not found then raise exception 'Case not found.'; end if; return;
    when 'attach' then
      select * into d from public.vault_documents where id = p_value::uuid;
      if not found or d.purged_at is not null or (d.private and not public.is_private_owner()) then raise exception 'Document not found.'; end if;
      if d.merchant_id is distinct from c.merchant_id or c.merchant_id is null then raise exception 'That document belongs to another account.' using errcode = 'P0001'; end if;
      insert into public.case_task_files (case_task_id, vault_document_id) values (p_task, d.id) on conflict do nothing;
    when 'assign' then
      if not exists (select 1 from public.profiles where id = p_value::uuid and active and role in ('owner', 'staff')) then raise exception 'Choose someone on the team.' using errcode = 'P0001'; end if;
      update public.case_tasks set assigned_to = p_value::uuid where id = p_task;
    when 'done' then
      v_b := public.case_blockers(p_task);
      if cardinality(v_b) > 0 then raise exception '%', array_to_string(v_b, '. ') using errcode = 'P0001'; end if;
      update public.case_tasks set status = 'done', done_by = auth.uid(), done_at = now(), note = nullif(btrim(p_value), '') where id = p_task;
    when 'exception' then
      if not public.is_owner() then raise exception 'Only the owner can allow an exception.' using errcode = '42501'; end if;
      if length(btrim(coalesce(p_value, ''))) < 5 then raise exception 'Give the reason and the evidence.' using errcode = 'P0001'; end if;
      update public.case_tasks set status = 'exception', done_by = auth.uid(), done_at = now(), note = btrim(p_value) where id = p_task;
    when 'reopen' then
      if not public.is_owner() then raise exception 'Only the owner can reopen a step.' using errcode = '42501'; end if;
      update public.case_tasks set status = 'open', done_by = null, done_at = null where id = p_task;
    else raise exception 'Unknown step.';
  end case;
  insert into public.case_events (case_id, kind, body, actor_id) values (t.case_id, 'note', 'Step ' || t.seq || ', ' || t.title || ': ' || case p_action when 'done' then 'done' when 'exception' then 'exception allowed. ' || btrim(p_value) when 'attach' then 'document ' || d.ref || ' attached' when 'assign' then 'assigned to ' || public.person_name(p_value::uuid) else 'reopened' end, auth.uid());
end $$;
create or replace function public.guard_case_close() returns trigger
language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if new.status in ('resolved', 'closed') and old.status not in ('resolved', 'closed') then
    select string_agg(seq || '. ' || title, ', ' order by seq) into v from public.case_tasks where case_id = new.id and required and status = 'open';
    if v is not null then raise exception 'Required steps are still open: %', v using errcode = 'P0001'; end if;
  end if;
  if (new.type_code, new.template_id, new.template_choice, new.open_key) is distinct from (old.type_code, old.template_id, old.template_choice, old.open_key) then raise exception 'The case type and its steps cannot change after opening.' using errcode = 'P0001'; end if;
  if not public.is_backend() and not public.is_owner() and new.type_code is not null and ((new.status = 'closed' and old.status <> 'closed') or (old.status in ('resolved', 'closed') and new.status in ('open', 'waiting'))) then raise exception 'Only the owner can close or reopen a service case. Mark it resolved.' using errcode = '42501'; end if;
  return new;
end $$;
create trigger guard_case_close before update on public.cases for each row execute function public.guard_case_close();

-- ================================================================ bank register, payout checklist, termination
create table public.bank_references (
  id uuid primary key default gen_random_uuid(), ref text not null unique default 'B-' || upper(substr(md5(gen_random_uuid()::text), 1, 8)),
  merchant_id uuid not null references public.merchants(id), purpose text not null check (purpose in ('settlement', 'fee_debit')), holder text not null check (length(btrim(holder)) >= 2), bank_name text not null check (length(btrim(bank_name)) >= 2),
  account_type text not null default 'checking' check (account_type in ('checking', 'savings', 'general_ledger')), last4 text not null check (last4 ~ '^[0-9]{4}$'), external_ref text not null check (length(btrim(external_ref)) >= 3), source text not null check (length(btrim(source)) >= 3), effective_on date not null,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected', 'replaced')), entered_by uuid default auth.uid() references public.profiles(id) on delete set null, entered_at timestamptz not null default now(),
  verified_by uuid references public.profiles(id) on delete set null, verified_at timestamptz, method text
);
create unique index bank_references_one_idx on public.bank_references (merchant_id, purpose) where status = 'verified';
create trigger bank_references_no_ids before insert or update on public.bank_references for each row execute function public.reject_raw_ids('holder', 'bank_name', 'external_ref', 'source');
alter table public.payee_bank_accounts add column holder text, add column account_type text check (account_type in ('checking', 'savings', 'general_ledger')), add column external_ref text, add column effective_on date;
create view public.bank_register with (security_invoker = true) as
  select b.id::text id, b.ref, b.purpose, 'merchant'::text party_kind, b.merchant_id party_id, m.dba_name party, b.holder, b.bank_name, b.account_type, b.last4, b.external_ref, b.effective_on, b.status, b.entered_at, b.verified_at, b.verified_by from public.bank_references b join public.merchants m on m.id = b.merchant_id
  union all
  select a.id::text, 'P-' || a.id, 'payout', a.payee_kind, a.payee_id, coalesce(i.name, r.name, 'Employee'), a.holder, a.bank_name, a.account_type, a.account_last4, a.external_ref, a.effective_on, case a.status when 'retired' then 'replaced' else a.status end, a.entered_at, a.verified_at, a.verified_by
    from public.payee_bank_accounts a left join public.iso_partners i on a.payee_kind = 'iso' and i.id = a.payee_id left join public.referral_partners r on a.payee_kind = 'referral' and r.id = a.payee_id;
create or replace function public.verify_bank_reference(p_id uuid, p_ok boolean, p_method text) returns void
language plpgsql security definer set search_path = public as $$
declare b public.bank_references;
begin
  if not public.is_owner() then raise exception 'Only the owner verifies bank details.' using errcode = '42501'; end if;
  select * into b from public.bank_references where id = p_id for update;
  if not found or not public.staff_can_see_merchant(b.merchant_id) then raise exception 'Bank reference not found.'; end if;
  if b.status <> 'pending' then raise exception 'This reference was already decided.' using errcode = 'P0001'; end if;
  if b.entered_by = auth.uid() then raise exception 'Someone other than the person who entered it must verify it.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_method, ''))) < 5 then raise exception 'Record how it was verified with a known contact.' using errcode = 'P0001'; end if;
  if p_ok then update public.bank_references set status = 'replaced' where merchant_id = b.merchant_id and purpose = b.purpose and status = 'verified'; end if;
  update public.bank_references set status = case when p_ok then 'verified' else 'rejected' end, verified_by = auth.uid(), verified_at = now(), method = btrim(p_method) where id = p_id;
end $$;
create or replace function public.stamp_bank_reference() returns trigger language plpgsql security definer set search_path = public as $$
begin new.entered_by := auth.uid(); new.entered_at := now(); new.status := 'pending'; new.verified_by := null; new.verified_at := null; new.method := null; return new; end $$;
create trigger stamp_bank_reference before insert on public.bank_references for each row execute function public.stamp_bank_reference();

alter table public.payee_documents add column expires_on date;
create table public.payee_requirements (
  id bigint generated always as identity primary key, payee_kind text not null check (payee_kind in ('iso', 'referral', 'staff')), payee_id uuid, doc_type text not null check (doc_type in ('id', 'agreement', 'w9', 'bank_proof')),
  setting text not null check (setting in ('required', 'optional', 'not_applicable')), hidden boolean not null default false, reason text not null check (length(btrim(reason)) >= 3),
  set_by uuid default auth.uid() references public.profiles(id) on delete set null, set_at timestamptz not null default now(),
  check (doc_type not in ('agreement', 'bank_proof') or setting = 'required')
);
create unique index payee_requirements_idx on public.payee_requirements (payee_kind, coalesce(payee_id, '00000000-0000-0000-0000-000000000000'), doc_type);
create table public.payee_exceptions (
  id bigint generated always as identity primary key, payee_kind text not null check (payee_kind in ('iso', 'referral', 'staff')), payee_id uuid not null, doc_type text not null check (doc_type in ('id', 'w9')), reason text not null check (length(btrim(reason)) >= 5), evidence text not null check (length(btrim(evidence)) >= 3),
  expires_on date not null, revoked_at timestamptz, granted_by uuid default auth.uid() references public.profiles(id) on delete set null, granted_at timestamptz not null default now(), check (expires_on <= (granted_at at time zone 'UTC')::date + 90)
);
create index payee_exceptions_payee_idx on public.payee_exceptions (payee_id);
create or replace function public.payee_requirement(p_kind text, p_id uuid, p_doc text) returns text language sql stable security definer set search_path = public as $$
  select coalesce((select setting from public.payee_requirements where payee_kind = p_kind and doc_type = p_doc and (payee_id = p_id or payee_id is null) order by payee_id nulls last limit 1), 'required')
$$;
-- Hidden is only how it looks. A required item still holds the payment, and the signed agreement and verified bank can never be waived.
create or replace function public.payee_hold_reasons(p_kind text, p_payee_id uuid) returns text[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(r order by r), '{}') from (
    select case when exists (select 1 from public.payee_documents d where d.payee_kind = p_kind and d.payee_id = p_payee_id and d.doc_type = t and d.status = 'verified') then 'expired ' else 'missing ' end || t as r
      from unnest(array['id', 'agreement', 'w9', 'bank_proof']) t
     where public.payee_requirement(p_kind, p_payee_id, t) = 'required'
       and not exists (select 1 from public.payee_documents d where d.payee_kind = p_kind and d.payee_id = p_payee_id and d.doc_type = t and d.status = 'verified' and coalesce(d.expires_on, 'infinity') >= public.eastern_today())
       and not exists (select 1 from public.payee_exceptions x where x.payee_kind = p_kind and x.payee_id = p_payee_id and x.doc_type = t and x.revoked_at is null and x.expires_on >= public.eastern_today())
    union all
    select 'replacement ' || t || ' waiting for review' from unnest(array['agreement', 'bank_proof']) t
     where exists (select 1 from public.payee_documents d where d.payee_kind = p_kind and d.payee_id = p_payee_id and d.doc_type = t and d.status = 'verified') and exists (select 1 from public.payee_documents d where d.payee_kind = p_kind and d.payee_id = p_payee_id and d.doc_type = t and d.status = 'pending')
    union all select 'bank details not verified' where not exists (select 1 from public.payee_bank_accounts b where b.payee_kind = p_kind and b.payee_id = p_payee_id and b.status = 'verified')
    union all select 'bank change waiting for verification' where exists (select 1 from public.payee_bank_accounts b where b.payee_kind = p_kind and b.payee_id = p_payee_id and b.status = 'pending')
  ) x
$$;
-- A changed document or destination cancels the approval of every run that still has something unpaid for that payee.
create or replace function public.reopen_payout_approval() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then return null; end if;
  update public.payout_batches b set status = 'draft', approved_by = null, approved_at = null, approval_hash = null
   where b.status = 'approved' and exists (select 1 from public.payout_items i where i.batch_id = b.id and i.status = 'pending' and i.payee_kind = new.payee_kind and i.payee_id = new.payee_id);
  return null;
end $$;
create trigger reopen_payout_approval after insert or update on public.payee_bank_accounts for each row execute function public.reopen_payout_approval();
create trigger reopen_payout_approval after insert or update on public.payee_documents for each row execute function public.reopen_payout_approval();

create table public.termination_reviews (
  id bigint generated always as identity primary key, payee_kind text not null check (payee_kind in ('iso', 'referral')), payee_id uuid not null, earned_period date not null, amount numeric(14,2) not null, received_on date,
  decision text not null default 'pending' check (decision in ('pending', 'pay', 'do_not_pay')), reason text, evidence text, effective_on date, decided_by uuid references public.profiles(id) on delete set null, decided_at timestamptz, created_at timestamptz not null default now(),
  unique (payee_kind, payee_id, earned_period)
);
create or replace function public.queue_termination_review() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'payee_periods' then
    if new.payable > 0 and exists (select 1 from public.partner_details d where d.partner_id = new.payee_id and d.closed_on is not null) then
      insert into public.termination_reviews (payee_kind, payee_id, earned_period, amount, received_on) values (new.payee_kind, new.payee_id, new.period, new.payable, public.eastern_today()) on conflict do nothing;
    end if;
  elsif new.closed_on is not null and (tg_op = 'INSERT' or old.closed_on is null) then
    insert into public.termination_reviews (payee_kind, payee_id, earned_period, amount)
    select p.payee_kind, p.payee_id, p.period, p.payable from public.payee_periods p where p.payee_id = new.partner_id and p.payee_kind = new.partner_kind and p.payable > 0
       and not exists (select 1 from public.payout_items i join public.payout_transfers t on t.item_id = i.id and t.outcome <> 'failed' where i.payee_id = p.payee_id and i.period = p.period) on conflict do nothing;
  end if;
  return null;
end $$;
create trigger queue_termination_review after insert on public.payee_periods for each row execute function public.queue_termination_review();
create trigger queue_termination_review after insert or update on public.partner_details for each row execute function public.queue_termination_review();
create or replace function public.decide_termination(p_id bigint, p_decision text, p_reason text, p_evidence text, p_effective date) returns void
language plpgsql security definer set search_path = public as $$
declare r public.termination_reviews;
begin
  if not public.is_owner() then raise exception 'Only the owner decides this.' using errcode = '42501'; end if;
  select * into r from public.termination_reviews where id = p_id for update; if not found then raise exception 'Review not found.'; end if;
  if p_decision not in ('pay', 'do_not_pay', 'pending') then raise exception 'Unknown decision.'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 5 or length(btrim(coalesce(p_evidence, ''))) < 3 then raise exception 'Record the reason and the agreement or evidence it rests on.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.payout_items i join public.payout_transfers t on t.item_id = i.id and t.outcome <> 'failed' where i.payee_kind = r.payee_kind and i.payee_id = r.payee_id and i.period = r.earned_period) then raise exception 'This was already released.' using errcode = 'P0001'; end if;
  update public.termination_reviews set decision = p_decision, reason = btrim(p_reason), evidence = btrim(p_evidence), effective_on = p_effective, decided_by = auth.uid(), decided_at = now() where id = p_id;
  update public.payout_batches b set status = 'draft', approved_by = null, approved_at = null, approval_hash = null where b.status = 'approved' and exists (select 1 from public.payout_items i where i.batch_id = b.id and i.status = 'pending' and i.payee_id = r.payee_id and i.period = r.earned_period);
end $$;
create or replace function public.release_payout_item(p_item_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_item public.payout_items; v_batch public.payout_batches; v_tr public.payout_transfers; v_holds text[]; v_dec text;
begin
  if not public.is_owner() then raise exception 'Only the owner releases payouts.' using errcode = '42501'; end if;
  select * into v_item from public.payout_items where id = p_item_id for update;
  if not found or v_item.status = 'removed' then raise exception 'Payout item not found.'; end if;
  select * into v_tr from public.payout_transfers where item_id = p_item_id;
  if found then return jsonb_build_object('reference', v_tr.reference, 'outcome', v_tr.outcome, 'repeat', true); end if;
  select * into v_batch from public.payout_batches where id = v_item.batch_id;
  v_holds := public.payee_hold_reasons(v_item.payee_kind, v_item.payee_id);
  if v_batch.status <> 'approved' or v_batch.approval_hash is distinct from public.batch_hash(v_batch.id) then
    raise exception 'The batch changed after approval (or was never approved). Approve it again.%', case when cardinality(v_holds) > 0 then ' Payee on document hold: ' || array_to_string(v_holds, ', ') || '.' else '' end using errcode = 'P0001';
  end if;
  if cardinality(v_holds) > 0 then raise exception 'Payee on document hold: %.', array_to_string(v_holds, ', ') using errcode = 'P0001'; end if;
  select decision into v_dec from public.termination_reviews where payee_kind = v_item.payee_kind and payee_id = v_item.payee_id and earned_period = v_item.period;
  if v_dec is not null and v_dec <> 'pay' then raise exception 'The partnership ended. The owner''s decision for this month is "%".', replace(v_dec, '_', ' ') using errcode = 'P0001'; end if;
  insert into public.payout_transfers (item_id, reference, amount, released_by) values (p_item_id, 'SIM-' || to_char(v_item.period, 'YYYYMM') || '-' || upper(substr(md5(v_item.payee_kind || v_item.payee_id::text), 1, 8)), v_item.amount, auth.uid()) returning * into v_tr;
  update public.payout_items set status = 'released' where id = p_item_id;
  return jsonb_build_object('reference', v_tr.reference, 'outcome', v_tr.outcome, 'repeat', false, 'simulated', true);
end $$;

-- ================================================================ equipment
alter table public.terminals alter column merchant_id drop not null, drop constraint terminals_status_check, add constraint terminals_status_check check (status in ('stock', 'ordered', 'shipped', 'installed', 'replaced', 'returned', 'damaged', 'lost', 'retired')),
  add column device_type text not null default 'terminal' check (device_type in ('terminal', 'pin_pad', 'gateway', 'printer', 'mobile_reader', 'other')), add column custody text check (custody in ('company', 'merchant', 'carrier', 'processor', 'unknown')), add column replaced_by uuid references public.terminals(id),
  add constraint terminals_holder_check check (merchant_id is not null or status in ('stock', 'ordered', 'returned', 'damaged', 'lost', 'retired'));
update public.terminals set custody = case status when 'installed' then 'merchant' when 'replaced' then 'merchant' when 'returned' then 'company' when 'lost' then 'unknown' else 'carrier' end;
create index terminals_replaced_by_idx on public.terminals (replaced_by);
create table public.terminal_moves (
  id bigint generated always as identity primary key, terminal_id uuid not null references public.terminals(id) on delete cascade, from_status text, to_status text not null, merchant_id uuid references public.merchants(id) on delete set null, custody text, happened_on date not null, carrier text, tracking text, note text,
  actor uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index terminal_moves_terminal_idx on public.terminal_moves (terminal_id);
create table public.terminal_costs (
  id bigint generated always as identity primary key, terminal_id uuid not null references public.terminals(id) on delete cascade, merchant_id uuid references public.merchants(id) on delete set null,
  kind text not null check (kind in ('device', 'freight', 'return_freight', 'repair', 'subsidy', 'merchant_payment', 'equipment_clawback', 'credit')), amount numeric(12,2) not null check (amount > 0), incurred_on date not null, source_ref text not null check (length(btrim(source_ref)) >= 2), disputed boolean not null default false, dispute_note text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(), unique (terminal_id, kind, source_ref)
);
create or replace function public.log_terminal_move() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('mb.terminal_move', true), '') <> 'on' and (tg_op = 'INSERT' or new.status is distinct from old.status or new.merchant_id is distinct from old.merchant_id) then
    insert into public.terminal_moves (terminal_id, from_status, to_status, merchant_id, custody, happened_on, note) values (new.id, case when tg_op = 'UPDATE' then old.status end, new.status, new.merchant_id, new.custody, coalesce(new.removed_on, new.installed_on, public.eastern_today()), 'Edited');
  end if;
  return null;
end $$;
create trigger log_terminal_move after insert or update on public.terminals for each row execute function public.log_terminal_move();
create or replace function public.move_terminal(p_id uuid, p_to text, p_on date, p_merchant uuid default null, p_carrier text default null, p_tracking text default null, p_note text default null, p_replacement uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare t public.terminals; v_m uuid; v_c text;
begin
  perform public.require_module('equipment', 'edit');
  select * into t from public.terminals where id = p_id for update;
  if not found or not public.is_staff() or (t.merchant_id is not null and not public.staff_can_see_merchant(t.merchant_id)) or (p_merchant is not null and not public.staff_can_see_merchant(p_merchant)) then raise exception 'Device not found.'; end if;
  if not (p_to = any (case t.status when 'stock' then array['shipped', 'installed', 'damaged', 'lost', 'retired'] when 'ordered' then array['stock', 'shipped', 'installed', 'lost'] when 'shipped' then array['installed', 'returned', 'damaged', 'lost'] when 'installed' then array['replaced', 'returned', 'damaged', 'lost']
        when 'replaced' then array['returned', 'damaged', 'lost'] when 'returned' then array['stock', 'damaged', 'retired'] when 'damaged' then array['returned', 'stock', 'retired'] when 'lost' then array['returned', 'retired'] else array[]::text[] end)) then
    raise exception 'A device cannot go from % to %.', t.status, p_to using errcode = 'P0001'; end if;
  if p_on is null or p_on > public.eastern_today() then raise exception 'Check the date.' using errcode = 'P0001'; end if;
  v_m := case when p_to in ('stock', 'retired') then null else coalesce(p_merchant, t.merchant_id) end;
  if p_to in ('shipped', 'installed') and v_m is null then raise exception 'Choose the account it goes to.' using errcode = 'P0001'; end if;
  if t.status in ('installed', 'replaced') and v_m is distinct from t.merchant_id then raise exception 'Return it to stock before giving it to another account.' using errcode = 'P0001'; end if;
  if p_replacement is not null and not exists (select 1 from public.terminals r where r.id = p_replacement and r.merchant_id = t.merchant_id and r.id <> p_id) then raise exception 'The replacement must be on the same account.' using errcode = 'P0001'; end if;
  v_c := case p_to when 'stock' then 'company' when 'returned' then 'company' when 'shipped' then 'carrier' when 'installed' then 'merchant' when 'replaced' then 'merchant' when 'lost' then 'unknown' when 'retired' then 'company' else t.custody end;
  perform set_config('mb.terminal_move', 'on', true);
  update public.terminals set status = p_to, merchant_id = v_m, custody = v_c, installed_on = case when p_to = 'installed' then p_on when p_to = 'stock' then null else installed_on end, removed_on = case when p_to in ('replaced', 'returned', 'lost') then coalesce(removed_on, p_on) when p_to in ('stock', 'installed', 'shipped') then null else removed_on end,
         replaced_by = case when p_to = 'replaced' then p_replacement else replaced_by end where id = p_id;
  perform set_config('mb.terminal_move', '', true);
  insert into public.terminal_moves (terminal_id, from_status, to_status, merchant_id, custody, happened_on, carrier, tracking, note) values (p_id, t.status, p_to, coalesce(v_m, t.merchant_id), v_c, p_on, nullif(btrim(p_carrier), ''), nullif(btrim(p_tracking), ''), nullif(btrim(p_note), ''));
end $$;
create or replace function public.equipment_summary() returns table (device_type text, model text, stock bigint, in_transit bigint, installed bigint, outstanding bigint, returned bigint, lost_or_damaged bigint, cost numeric, recovered numeric, unrecovered numeric, disputed numeric)
language sql stable set search_path = public as $$
  select t.device_type, coalesce(t.model, 'Not stated'), count(*) filter (where t.status = 'stock'), count(*) filter (where t.status in ('ordered', 'shipped')), count(*) filter (where t.status = 'installed'), count(*) filter (where t.status = 'replaced'), count(*) filter (where t.status = 'returned'), count(*) filter (where t.status in ('lost', 'damaged')),
         sum(c.spent), sum(c.back), sum(c.spent) - sum(coalesce(c.back, 0)), sum(c.disp)
    from public.terminals t left join lateral (select sum(amount) filter (where kind in ('device', 'freight', 'return_freight', 'repair', 'subsidy')) spent, sum(amount) filter (where kind in ('merchant_payment', 'equipment_clawback', 'credit') and not disputed) back, sum(amount) filter (where disputed) disp from public.terminal_costs x where x.terminal_id = t.id) c on true group by 1, 2 order by 1, 2
$$;

-- ================================================================ DocuSign packages
create table public.ds_settings (
  id boolean primary key default true check (id), environment text not null default 'sandbox' check (environment in ('sandbox', 'production')), account_ref text, enabled boolean not null default false,
  allowance int check (allowance >= 0), used int not null default 0 check (used >= 0), period_start date, warn_at int not null default 20, overage_approved_until date, updated_at timestamptz not null default now()
);
insert into public.ds_settings (id) values (true);
create table public.ds_templates (
  id uuid primary key default gen_random_uuid(), name text not null, kind text not null check (kind in ('merchant_application', 'processing_agreement', 'ach_authorization', 'equipment', 'pricing', 'guarantee', 'iso_agreement', 'referral_agreement', 'residual_agreement', 'schedule_a', 'nda', 'amendment', 'w9_request', 'custom')),
  external_id text not null check (length(btrim(external_id)) >= 3), version int not null default 1, sensitive boolean not null default true, needs_company_signer boolean not null default false,
  fields jsonb not null default '[]' check (jsonb_typeof(fields) = 'array'), active boolean not null default true, created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create unique index ds_templates_name_idx on public.ds_templates (name, version);
create sequence public.ds_ref_seq;
create table public.ds_envelopes (
  id uuid primary key default gen_random_uuid(), ref text not null unique default 'DS-' || lpad(nextval('public.ds_ref_seq')::text, 5, '0'), environment text not null, title text not null check (length(btrim(title)) >= 2),
  link_kind text not null check (link_kind in ('merchant', 'lead', 'iso', 'referral', 'application')), link_id uuid not null, private boolean not null default false, message text, expires_on date not null, remind_days int not null default 3 check (remind_days between 1 and 30),
  status text not null default 'draft' check (status in ('draft', 'pending_approval', 'ready', 'sending', 'sent', 'viewed', 'partly_signed', 'completed', 'declined', 'expired', 'voided', 'undelivered')),
  filing text not null default 'none' check (filing in ('none', 'waiting', 'failed', 'filed')), filing_tries int not null default 0, sensitive boolean not null default true, content_hash text, approved_hash text, approved_by uuid references public.profiles(id) on delete set null, approved_at timestamptz,
  external_id text unique, send_started_at timestamptz, sent_by uuid references public.profiles(id) on delete set null, sent_at timestamptz, completed_at timestamptz, last_event_at timestamptz, status_note text, renews_on date, replaces_id uuid references public.ds_envelopes(id),
  assigned_to uuid references public.profiles(id) on delete set null, created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index ds_envelopes_link_idx on public.ds_envelopes (link_kind, link_id);
create index ds_envelopes_replaces_idx on public.ds_envelopes (replaces_id);
create table public.ds_documents (
  id bigint generated always as identity primary key, envelope_id uuid not null references public.ds_envelopes(id) on delete cascade, position int not null, template_id uuid not null references public.ds_templates(id), title text not null, prefill jsonb not null default '{}',
  vault_document_id uuid references public.vault_documents(id), unique (envelope_id, position)
);
create index ds_documents_template_idx on public.ds_documents (template_id);
create table public.ds_recipients (
  id bigint generated always as identity primary key, envelope_id uuid not null references public.ds_envelopes(id) on delete cascade, position int not null, name text not null, email text not null check (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'), role text not null default 'signer' check (role in ('signer', 'company_signer', 'guarantor', 'copy')),
  routing int not null default 1 check (routing between 1 and 20), documents int[], status text not null default 'waiting' check (status in ('waiting', 'sent', 'viewed', 'signed', 'declined', 'undelivered')), status_at timestamptz, unique (envelope_id, position)
);
create table public.ds_events (
  id bigint generated always as identity primary key, envelope_id uuid not null references public.ds_envelopes(id), event_key text not null, event text not null, recipient text, happened_at timestamptz not null, detail text, applied boolean not null default true, actor uuid references public.profiles(id) on delete set null, created_at timestamptz not null default now(), unique (envelope_id, event_key)
);
create trigger ds_events_append_only before update or delete on public.ds_events for each row execute function public.append_only();

create or replace function public.ds_visible(p_id uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.ds_envelopes e where e.id = p_id and (public.is_private_owner() or (public.is_staff() and not e.private and public.link_visible(e.link_kind, e.link_id))))
$$;
create or replace function public.ds_hash(p_id uuid) returns text language sql stable security definer set search_path = public as $$
  select md5(jsonb_build_object('e', (select jsonb_build_array(environment, title, link_kind, link_id, message, expires_on, remind_days) from public.ds_envelopes where id = p_id),
    'd', (select jsonb_agg(jsonb_build_array(d.position, d.template_id, t.version, t.external_id, d.title, d.prefill) order by d.position) from public.ds_documents d join public.ds_templates t on t.id = d.template_id where d.envelope_id = p_id),
    'r', (select jsonb_agg(jsonb_build_array(position, name, email, role, routing, documents) order by position) from public.ds_recipients where envelope_id = p_id))::text)
$$;
create or replace function public.ds_problems(p_id uuid) returns text[] language plpgsql stable security definer set search_path = public as $$
declare e public.ds_envelopes; v text[] := '{}'; r record; f jsonb;
begin
  select * into e from public.ds_envelopes where id = p_id;
  if not (public.is_backend() or public.ds_visible(p_id)) then raise exception 'Envelope not found.'; end if;
  if not exists (select 1 from public.ds_documents where envelope_id = p_id) then v := v || 'Add a document'::text; end if;
  if not exists (select 1 from public.ds_recipients where envelope_id = p_id and role in ('signer', 'guarantor')) then v := v || 'Add a signer'::text; end if;
  if e.expires_on <= public.eastern_today() then v := v || 'The expiry date has passed'::text; end if;
  if exists (select 1 from public.ds_recipients where envelope_id = p_id and documents is not null) then v := v || 'Someone may see only some of the documents. Send those in a separate envelope'::text; end if;
  if exists (select 1 from public.ds_recipients where envelope_id = p_id group by lower(email) having count(distinct lower(name)) > 1) then v := v || 'Two people share one email address'::text; end if;
  for r in select d.*, t.fields, t.needs_company_signer, t.active from public.ds_documents d join public.ds_templates t on t.id = d.template_id where d.envelope_id = p_id order by d.position loop
    if not r.active then v := v || (r.title || ': the template was replaced'); end if;
    if r.needs_company_signer and not exists (select 1 from public.ds_recipients where envelope_id = p_id and role = 'company_signer') then v := v || (r.title || ': the company has to sign too'); end if;
    for f in select * from jsonb_array_elements(r.fields) loop
      if coalesce((f ->> 'required')::boolean, false) and nullif(btrim(r.prefill ->> (f ->> 'key')), '') is null then v := v || (r.title || ': ' || (f ->> 'label') || ' is missing'); end if;
      if public.has_raw_id(r.prefill ->> (f ->> 'key')) then v := v || (r.title || ': ' || (f ->> 'label') || ' looks like a tax, bank or card number. The signer enters it in DocuSign'); end if;
    end loop;
  end loop;
  return v;
end $$;
-- p: {id?, title, link_kind, link_id, message, expires_on, remind_days, assigned_to, renews_on, documents:[{template_id,title,prefill}], recipients:[{name,email,role,routing,documents}]}
create or replace function public.ds_save(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; j jsonb; i int := 0; v_id uuid := nullif(p ->> 'id', '')::uuid; v_link uuid := (p ->> 'link_id')::uuid; v_priv boolean;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'edit');
  if not public.link_visible(p ->> 'link_kind', v_link) then raise exception 'Record not found.'; end if;
  if p ->> 'link_kind' = 'application' and exists (select 1 from public.applications where id = v_link and merchant_id is null and lead_id is null) then
    raise exception 'Connect the application to a lead or an account first, so the signed copy has a place in the vault.' using errcode = 'P0001'; end if;
  v_priv := case p ->> 'link_kind' when 'merchant' then not public.merchant_is_public(v_link) when 'lead' then not public.lead_is_public(v_link) when 'application' then not (select public.program_is_public(a.program_id) and public.entity_is_public(a.legal_entity_id) from public.applications a where a.id = v_link) else false end;
  if v_id is null then
    insert into public.ds_envelopes (environment, title, link_kind, link_id, private, message, expires_on, remind_days, assigned_to, renews_on, replaces_id) values ((select environment from public.ds_settings), btrim(p ->> 'title'), p ->> 'link_kind', v_link, v_priv, nullif(btrim(p ->> 'message'), ''), (p ->> 'expires_on')::date, coalesce(nullif(p ->> 'remind_days', '')::int, 3),
      coalesce(nullif(p ->> 'assigned_to', '')::uuid, auth.uid()), nullif(p ->> 'renews_on', '')::date, nullif(p ->> 'replaces_id', '')::uuid) returning * into e;
  else
    select * into e from public.ds_envelopes where id = v_id for update;
    if not found or not public.ds_visible(v_id) then raise exception 'Envelope not found.'; end if;
    if e.status not in ('draft', 'pending_approval', 'ready') then raise exception 'This was already sent. Void it and send a corrected one.' using errcode = 'P0001'; end if;
    if (e.link_kind, e.link_id) is distinct from (p ->> 'link_kind', v_link) then raise exception 'An envelope stays with its record.' using errcode = 'P0001'; end if;
    update public.ds_envelopes set title = btrim(p ->> 'title'), message = nullif(btrim(p ->> 'message'), ''), expires_on = (p ->> 'expires_on')::date, remind_days = coalesce(nullif(p ->> 'remind_days', '')::int, 3), renews_on = nullif(p ->> 'renews_on', '')::date, status = 'draft', approved_hash = null, approved_by = null, approved_at = null where id = v_id;
    delete from public.ds_documents where envelope_id = v_id; delete from public.ds_recipients where envelope_id = v_id;
  end if;
  for j in select * from jsonb_array_elements(coalesce(p -> 'documents', '[]')) loop i := i + 1;
    insert into public.ds_documents (envelope_id, position, template_id, title, prefill) select e.id, i, t.id, coalesce(nullif(btrim(j ->> 'title'), ''), t.name), coalesce(j -> 'prefill', '{}') from public.ds_templates t where t.id = (j ->> 'template_id')::uuid and t.active;
    if not found then raise exception 'Choose a current template.' using errcode = 'P0001'; end if;
  end loop; i := 0;
  for j in select * from jsonb_array_elements(coalesce(p -> 'recipients', '[]')) loop i := i + 1;
    if coalesce(j ->> 'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception '% needs a valid email address.', coalesce(nullif(j ->> 'name', ''), 'A recipient') using errcode = 'P0001'; end if;
    insert into public.ds_recipients (envelope_id, position, name, email, role, routing, documents) values (e.id, i, btrim(j ->> 'name'), lower(btrim(j ->> 'email')), coalesce(nullif(j ->> 'role', ''), 'signer'), coalesce(nullif(j ->> 'routing', '')::int, 1), case when jsonb_typeof(j -> 'documents') = 'array' then (select array_agg(x::int) from jsonb_array_elements_text(j -> 'documents') x) end);
  end loop;
  update public.ds_envelopes set content_hash = public.ds_hash(e.id), sensitive = coalesce((select bool_or(t.sensitive) from public.ds_documents d join public.ds_templates t on t.id = d.template_id where d.envelope_id = e.id), true) where id = e.id;
  return e.id;
end $$;
create or replace function public.ds_submit(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; v text[];
begin
  perform public.require_module('documents', 'edit');
  select * into e from public.ds_envelopes where id = p_id for update;
  if not found or not public.ds_visible(p_id) then raise exception 'Envelope not found.'; end if;
  if e.status <> 'draft' then raise exception 'Only a draft can be submitted.' using errcode = 'P0001'; end if;
  v := public.ds_problems(p_id); if cardinality(v) > 0 then raise exception '%', array_to_string(v, '. ') using errcode = 'P0001'; end if;
  if not e.sensitive then update public.ds_envelopes set status = 'ready' where id = p_id; return 'ready'; end if;
  update public.ds_envelopes set status = 'pending_approval' where id = p_id;
  perform public.raise_alert('ds-approve:' || p_id, 'signing', 'info', 'private', null, 'An agreement is waiting for your approval', e.ref, '/signing/docusign/' || p_id);
  return 'pending_approval';
end $$;
create or replace function public.ds_approve(p_id uuid, p_hash text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes;
begin
  if not public.is_private_owner() then raise exception 'Only the designated owner approves this agreement.' using errcode = '42501'; end if;
  select * into e from public.ds_envelopes where id = p_id for update; if not found then raise exception 'Envelope not found.'; end if;
  if e.status <> 'pending_approval' then raise exception 'This is not waiting for approval.' using errcode = 'P0001'; end if;
  if p_hash is distinct from public.ds_hash(p_id) then raise exception 'The package changed after you opened it. Read it again.' using errcode = 'P0001'; end if;
  update public.ds_envelopes set status = 'ready', approved_hash = p_hash, approved_by = auth.uid(), approved_at = now() where id = p_id;
  insert into public.ds_events (envelope_id, event_key, event, happened_at, actor) values (p_id, 'approved:' || p_hash || ':' || now(), 'approved', now(), auth.uid());
  update public.alerts set resolved_at = now() where dedupe_key = 'ds-approve:' || p_id and resolved_at is null;
end $$;
-- Reserves the one send. A second click gets "already sending" and nothing goes out twice.
create or replace function public.ds_begin_send(p_id uuid, p_hash text, p_accept_unknown boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; s public.ds_settings; v text[];
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'send');
  select * into e from public.ds_envelopes where id = p_id for update;
  if not found or not public.ds_visible(p_id) then raise exception 'Envelope not found.'; end if;
  if e.status in ('sending', 'sent', 'viewed', 'partly_signed', 'completed') then return jsonb_build_object('go', false, 'status', e.status); end if;
  if e.status <> 'ready' then raise exception 'This package is not ready to send.' using errcode = 'P0001'; end if;
  if p_hash is distinct from public.ds_hash(p_id) or (e.sensitive and e.approved_hash is distinct from p_hash) then raise exception 'The package changed. It needs a fresh approval.' using errcode = 'P0001'; end if;
  v := public.ds_problems(p_id); if cardinality(v) > 0 then raise exception '%', array_to_string(v, '. ') using errcode = 'P0001'; end if;
  select * into s from public.ds_settings for update;
  if not s.enabled or s.account_ref is null then raise exception 'DocuSign is not connected. The owner connects the company account in Settings.' using errcode = 'P0001'; end if;
  if s.environment <> e.environment then raise exception 'This package was prepared for the % account.', e.environment using errcode = 'P0001'; end if;
  if s.allowance is null and not (p_accept_unknown and public.is_owner()) then raise exception 'The remaining allowance is unknown. The owner has to confirm the possible charge.' using errcode = 'P0001'; end if;
  if s.allowance is not null and s.used >= s.allowance and coalesce(s.overage_approved_until, '-infinity') < public.eastern_today() then raise exception 'The allowance is used up. The owner has to approve extra envelopes first.' using errcode = 'P0001'; end if;
  update public.ds_settings set used = used + 1 where id;
  if s.allowance is not null and s.allowance - s.used - 1 <= s.warn_at then perform public.raise_alert('ds-allowance:' || coalesce(s.period_start::text, ''), 'signing', 'warning', 'owner', null, 'DocuSign allowance is running low', greatest(s.allowance - s.used - 1, 0) || ' envelopes left', '/settings'); end if;
  update public.ds_envelopes set status = 'sending', send_started_at = now(), sent_by = auth.uid() where id = p_id;
  return jsonb_build_object('go', true);
end $$;
create or replace function public.ds_sent(p_id uuid, p_external text, p_error text default null, p_certain boolean default true) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_external is not null then
    update public.ds_envelopes set status = 'sent', external_id = p_external, sent_at = coalesce(sent_at, now()), status_note = null where id = p_id and status = 'sending';
    if found then insert into public.ds_events (envelope_id, event_key, event, happened_at) values (p_id, 'sent', 'sent', now()) on conflict do nothing; update public.ds_recipients set status = 'sent', status_at = now() where envelope_id = p_id and status = 'waiting' and routing = (select min(routing) from public.ds_recipients where envelope_id = p_id); end if;
  elsif p_certain then
    -- DocuSign refused it, so nothing went out and the envelope is not used.
    update public.ds_envelopes set status = 'ready', send_started_at = null, status_note = left(p_error, 300) where id = p_id and status = 'sending';
    if found then update public.ds_settings set used = greatest(used - 1, 0) where id; end if;
  else update public.ds_envelopes set status_note = 'No clear answer from DocuSign. Checking before anything is sent again.' where id = p_id and status = 'sending'; end if;
end $$;
create or replace function public.ds_event(p_external text, p_account text, p_environment text, p_key text, p_event text, p_at timestamptz, p_recipient text default null, p_detail text default null) returns text
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; v_rank int; v_new int; v_applied boolean; v_status text;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if not exists (select 1 from public.ds_settings where account_ref = p_account and environment = p_environment) then return 'wrong_account'; end if;
  select * into e from public.ds_envelopes where external_id = p_external for update; if not found then return 'unknown_envelope'; end if;
  if exists (select 1 from public.ds_events where envelope_id = e.id and event_key = p_key) then return 'duplicate'; end if;
  v_status := case p_event when 'delivered' then 'viewed' when 'signed' then 'partly_signed' when 'completed' then 'completed' when 'declined' then 'declined' when 'expired' then 'expired' when 'voided' then 'voided' when 'undelivered' then 'undelivered' when 'sent' then 'sent' end;
  v_rank := case e.status when 'sent' then 1 when 'undelivered' then 0 when 'viewed' then 2 when 'partly_signed' then 3 else 9 end; v_new := case v_status when 'sent' then 1 when 'undelivered' then 2 when 'viewed' then 2 when 'partly_signed' then 3 when 'declined' then 8 when 'expired' then 8 when 'voided' then 8 when 'completed' then 8 else 0 end;
  if p_event = 'completed' and exists (select 1 from public.ds_recipients where envelope_id = e.id and role <> 'copy' and status <> 'signed' and lower(email) <> coalesce(lower(p_recipient), '')) then v_status := null; v_new := 0; end if;
  v_applied := v_new > v_rank;
  insert into public.ds_events (envelope_id, event_key, event, recipient, happened_at, detail, applied) values (e.id, p_key, p_event, p_recipient, p_at, left(p_detail, 300), v_applied or p_recipient is not null);
  if p_recipient is not null then
    update public.ds_recipients set status = case p_event when 'delivered' then 'viewed' when 'signed' then 'signed' when 'completed' then 'signed' when 'declined' then 'declined' when 'undelivered' then 'undelivered' when 'sent' then 'sent' else status end, status_at = p_at
     where envelope_id = e.id and lower(email) = lower(p_recipient) and status not in ('signed', 'declined') and not (status = 'viewed' and p_event in ('sent'));
  end if;
  if v_applied then
    update public.ds_envelopes set status = v_status, last_event_at = p_at, completed_at = case when v_status = 'completed' then p_at else completed_at end, filing = case when v_status = 'completed' then 'waiting' else filing end, status_note = left(p_detail, 300) where id = e.id;
  end if;
  return case when v_applied then 'applied' else 'recorded' end;
end $$;
create or replace function public.ds_filed(p_id uuid, p_documents jsonb, p_error text default null) returns void
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; j jsonb;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into e from public.ds_envelopes where id = p_id for update;
  if not found or e.status <> 'completed' or e.filing = 'filed' then return; end if;
  if p_error is not null then update public.ds_envelopes set filing = 'failed', filing_tries = filing_tries + 1, status_note = left(p_error, 300) where id = p_id; return; end if;
  if not exists (select 1 from jsonb_array_elements(p_documents) x where x ->> 'part' = 'certificate') or (select count(*) from jsonb_array_elements(p_documents) x where x ->> 'part' = 'document') <> (select count(*) from public.ds_documents where envelope_id = p_id) then raise exception 'The certificate or a document is missing.' using errcode = 'P0001'; end if;
  for j in select * from jsonb_array_elements(p_documents) loop
    if not exists (select 1 from public.vault_documents d join public.vault_blobs b on b.document_id = d.id where d.id = (j ->> 'vault_document_id')::uuid and d.sha256 = j ->> 'sha256') then raise exception 'A document was not stored correctly.' using errcode = 'P0001'; end if;
    if j ->> 'part' = 'document' then update public.ds_documents set vault_document_id = (j ->> 'vault_document_id')::uuid where envelope_id = p_id and position = (j ->> 'position')::int; end if;
    insert into public.ds_events (envelope_id, event_key, event, happened_at, detail) values (p_id, 'filed:' || (j ->> 'part') || ':' || coalesce(j ->> 'position', ''), 'filed', now(), (j ->> 'part') || ' ' || (select ref from public.vault_documents where id = (j ->> 'vault_document_id')::uuid)) on conflict do nothing;
  end loop;
  update public.ds_envelopes set filing = 'filed', status_note = null where id = p_id;
  if e.assigned_to is not null then perform public.raise_alert('ds-done:' || p_id, 'signing', 'info', case when e.private then 'private' else 'user' end, case when e.private then null else e.assigned_to end, 'An agreement is signed and filed', e.ref, '/signing/docusign/' || p_id); end if;
end $$;
-- Remind and resend are routine. Voiding ends a request, so it belongs to the designated owner.
create or replace function public.ds_authorize(p_id uuid, p_action text, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'send');
  select * into e from public.ds_envelopes where id = p_id for update; if not found or not public.ds_visible(p_id) then raise exception 'Envelope not found.'; end if;
  if p_action not in ('resend', 'void') then raise exception 'Unknown action.'; end if;
  if e.status not in ('sent', 'viewed', 'partly_signed', 'undelivered') then raise exception 'Only a pending request can be changed. A completed agreement stays as it is.' using errcode = 'P0001'; end if;
  if p_action = 'void' and not public.is_private_owner() then raise exception 'Only the designated owner can void a request.' using errcode = '42501'; end if;
  if p_action = 'void' and length(btrim(coalesce(p_reason, ''))) < 5 then raise exception 'Give the reason. The signers will see it.' using errcode = 'P0001'; end if;
  insert into public.ds_events (envelope_id, event_key, event, happened_at, detail, actor) values (p_id, p_action || ':' || to_char(now(), 'YYYYMMDDHH24MI'), p_action || '_requested', now(), nullif(btrim(p_reason), ''), auth.uid()) on conflict do nothing;
  if not found then raise exception 'That was just done.' using errcode = 'P0001'; end if;
  return jsonb_build_object('external_id', e.external_id, 'environment', e.environment);
end $$;
create or replace function public.save_ds_template(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; n int;
begin
  if not public.is_private_owner() then raise exception 'Only the designated owner can change agreement templates.' using errcode = '42501'; end if;
  select coalesce(max(version), 0) + 1 into n from public.ds_templates where name = btrim(p ->> 'name');
  update public.ds_templates set active = false where name = btrim(p ->> 'name') and active;
  insert into public.ds_templates (name, kind, external_id, version, sensitive, needs_company_signer, fields) values (btrim(p ->> 'name'), p ->> 'kind', btrim(p ->> 'external_id'), n, coalesce((p ->> 'sensitive')::boolean, true), coalesce((p ->> 'needs_company_signer')::boolean, false), coalesce(p -> 'fields', '[]')) returning id into v;
  return v;
end $$;
-- What the vault stage needs, for the server only.
create or replace function public.ds_payload(p_id uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select case when public.is_backend() then to_jsonb(e) || jsonb_build_object('documents', (select jsonb_agg(to_jsonb(d) || jsonb_build_object('external_id', t.external_id, 'fields', t.fields, 'kind', t.kind) order by d.position) from public.ds_documents d join public.ds_templates t on t.id = d.template_id where d.envelope_id = e.id),
    'recipients', (select jsonb_agg(to_jsonb(r) order by r.routing, r.position) from public.ds_recipients r where r.envelope_id = e.id), 'account_ref', (select account_ref from public.ds_settings)) end from public.ds_envelopes e where e.id = p_id
$$;

-- ================================================================ the company workbook
create table public.sheet_sources (
  id uuid primary key default gen_random_uuid(), name text not null unique, file_ref text not null, tab text not null, key_column text not null, columns text[] not null check (cardinality(columns) > 0), every_hours int not null default 24 check (every_hours between 1 and 168), enabled boolean not null default false,
  last_try_at timestamptz, last_ok_at timestamptz, last_error text, created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create table public.sheet_rows (
  id bigint generated always as identity primary key, source_id uuid not null references public.sheet_sources(id) on delete cascade, row_key text not null, current jsonb, incoming jsonb, state text not null default 'new' check (state in ('new', 'accepted', 'changed', 'missing', 'conflict')), private boolean not null default false,
  comment text, comment_by uuid references public.profiles(id) on delete set null, edited jsonb not null default '{}', version int not null default 0, seen_at timestamptz not null default now(), decided_by uuid references public.profiles(id) on delete set null, decided_at timestamptz, unique (source_id, row_key)
);
create table public.sheet_row_versions (row_id bigint not null references public.sheet_rows(id) on delete cascade, version int not null, data jsonb, actor uuid default auth.uid() references public.profiles(id) on delete set null, at timestamptz not null default now(), primary key (row_id, version));
create or replace function public.stage_sheet(p_source uuid, p_rows jsonb, p_error text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s public.sheet_sources; j jsonb; k text; v_in jsonb; v_seen text[] := '{}'; v_new int := 0; v_chg int := 0; r public.sheet_rows; v_priv boolean;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into s from public.sheet_sources where id = p_source for update; if not found then raise exception 'Source not found.'; end if;
  if p_error is not null then
    update public.sheet_sources set last_try_at = now(), last_error = left(p_error, 300) where id = p_source;
    perform public.raise_alert('sheet:' || p_source, 'sheet', 'warning', 'owner', null, s.name || ' could not be refreshed', 'Last good refresh ' || coalesce(to_char(s.last_ok_at at time zone 'America/New_York', 'Mon DD HH24:MI'), 'never'), '/workbook'); return jsonb_build_object('error', true);
  end if;
  if (select count(*) <> count(distinct btrim(x ->> s.key_column)) from jsonb_array_elements(p_rows) x where nullif(btrim(x ->> s.key_column), '') is not null) then
    return public.stage_sheet(p_source, null, 'Two rows share the same ' || s.key_column || '. Nothing was staged.');
  end if;
  for j in select * from jsonb_array_elements(p_rows) loop
    k := nullif(btrim(j ->> s.key_column), ''); continue when k is null; v_seen := v_seen || k;
    -- Only the approved columns come in, and never anything that looks like an identity, bank or card number.
    select coalesce(jsonb_object_agg(c, case when public.has_raw_id(j ->> c) then '[withheld: looks like a protected number]' else j ->> c end), '{}') into v_in from unnest(s.columns) c where j ? c;
    v_priv := exists (select 1 from public.merchants m where m.mid = k and not public.merchant_is_public(m.id));
    select * into r from public.sheet_rows where source_id = p_source and row_key = k for update;
    if not found then insert into public.sheet_rows (source_id, row_key, incoming, private) values (p_source, k, v_in, v_priv); v_new := v_new + 1;
    elsif r.current is null then update public.sheet_rows set incoming = v_in, seen_at = now(), private = v_priv, state = 'new' where id = r.id;
    elsif v_in = r.current - array(select jsonb_object_keys(r.edited)) || (select coalesce(jsonb_object_agg(key, v_in -> key), '{}') from jsonb_each(r.edited)) then update public.sheet_rows set seen_at = now(), incoming = null, state = 'accepted' where id = r.id;
    else
      -- A column someone corrected here that now differs in the sheet is a conflict, not an overwrite.
      update public.sheet_rows set incoming = v_in, seen_at = now(), private = v_priv, state = case when exists (select 1 from jsonb_each_text(r.edited) x where v_in ->> x.key is distinct from x.value and v_in ->> x.key is distinct from r.current ->> x.key) then 'conflict' else 'changed' end where id = r.id; v_chg := v_chg + 1;
    end if;
  end loop;
  update public.sheet_rows set state = 'missing' where source_id = p_source and current is not null and row_key <> all (v_seen);
  update public.sheet_sources set last_try_at = now(), last_ok_at = now(), last_error = null where id = p_source;
  update public.alerts set resolved_at = now() where dedupe_key = 'sheet:' || p_source and resolved_at is null;
  return jsonb_build_object('new', v_new, 'changed', v_chg, 'missing', (select count(*) from public.sheet_rows where source_id = p_source and state = 'missing'));
end $$;
create or replace function public.decide_sheet_row(p_id bigint, p_action text, p_value jsonb default null) returns void
language plpgsql security definer set search_path = public as $$
declare r public.sheet_rows; v jsonb; k text;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into r from public.sheet_rows where id = p_id for update;
  if not found or (r.private and not public.is_private_owner()) then raise exception 'Row not found.'; end if;
  if p_action = 'comment' then update public.sheet_rows set comment = nullif(btrim(p_value ->> 'comment'), ''), comment_by = auth.uid() where id = p_id; return; end if;
  if not public.is_owner() then raise exception 'Only the owner decides workbook changes.' using errcode = '42501'; end if;
  if p_action = 'accept' then
    if r.incoming is null then raise exception 'There is nothing to accept.' using errcode = 'P0001'; end if;
    v := r.incoming || case when r.state = 'conflict' then '{}'::jsonb else (select coalesce(jsonb_object_agg(key, value), '{}') from jsonb_each(r.edited)) end;
    update public.sheet_rows set current = v, incoming = null, state = 'accepted', version = r.version + 1, edited = case when r.state = 'conflict' then '{}' else r.edited end, decided_by = auth.uid(), decided_at = now() where id = p_id;
  elsif p_action = 'keep' then update public.sheet_rows set incoming = null, state = 'accepted', decided_by = auth.uid(), decided_at = now() where id = p_id and current is not null; return;
  elsif p_action = 'edit' then
    if r.current is null then raise exception 'Accept the row first.' using errcode = 'P0001'; end if;
    for k in select jsonb_object_keys(p_value) loop if not r.current ? k then raise exception 'Unknown column.'; end if; if public.has_raw_id(p_value ->> k) then raise exception 'That looks like a protected number. Keep it in the vault.' using errcode = 'P0001'; end if; end loop;
    v := r.current || p_value; update public.sheet_rows set current = v, edited = r.edited || p_value, version = r.version + 1, decided_by = auth.uid(), decided_at = now() where id = p_id;
  elsif p_action = 'rollback' then
    select data into v from public.sheet_row_versions where row_id = p_id and version = (p_value ->> 'version')::int; if not found then raise exception 'That version does not exist.' using errcode = 'P0001'; end if;
    update public.sheet_rows set current = v, state = 'accepted', incoming = null, version = r.version + 1, decided_by = auth.uid(), decided_at = now() where id = p_id;
  else raise exception 'Unknown action.'; end if;
  insert into public.sheet_row_versions (row_id, version, data) values (p_id, r.version + 1, v);
end $$;

-- ================================================================ follow-ups for signing, steps and devices
insert into public.follow_up_rules (kind, label, after_days, due_days) values ('signing', 'Agreement needs attention', 4, 1), ('renewal', 'Agreement renewal', 60, 14), ('case_step', 'Service step overdue', 0, 1), ('termination', 'Payment after termination', 0, 3);
alter function public.current_issues() rename to core_issues;
create or replace function public.current_issues() returns table (issue_key text, kind text, title text, detail text, since date, merchant_id uuid, application_id uuid, processor_id uuid, period date, projected numeric, confirmed numeric, private boolean, assignee uuid, href text)
language sql stable security definer set search_path = public as $$
  with ru as (select r.kind k, r.after_days n from public.follow_up_rules r where r.enabled), t as (select public.eastern_today() d)
  select * from public.core_issues()
  union all
  select 'sign:' || e.id || ':' || case when e.filing = 'failed' then 'filing' when e.status in ('declined', 'expired', 'undelivered') then e.status when e.status = 'sending' then 'unclear' else 'stalled' end, 'signing',
         e.ref || ': ' || case when e.filing = 'failed' then 'signed, but not filed in the vault' when e.status = 'undelivered' then 'the email was not delivered' when e.status in ('declined', 'expired') then e.status when e.status = 'sending' then 'no clear answer from DocuSign' else 'still waiting for a signature' end, null, e.sent_at::date,
         case when e.link_kind = 'merchant' then e.link_id end, case when e.link_kind = 'application' then e.link_id end, null, null, null, null, e.private, e.assigned_to, '/signing/docusign/' || e.id
    from public.ds_envelopes e cross join t join ru on ru.k = 'signing'
   where e.filing = 'failed' or (e.status in ('declined', 'expired', 'undelivered') and not exists (select 1 from public.ds_envelopes x where x.replaces_id = e.id and x.status not in ('draft', 'pending_approval', 'ready'))) or (e.status in ('sent', 'viewed', 'partly_signed') and coalesce(e.last_event_at, e.sent_at)::date <= t.d - ru.n) or (e.status = 'sending' and e.send_started_at < now() - interval '30 minutes')
  union all
  select 'renew:' || e.id, 'renewal', e.ref || ': agreement renews soon', 'Renews on ' || e.renews_on, e.completed_at::date, case when e.link_kind = 'merchant' then e.link_id end, case when e.link_kind = 'application' then e.link_id end, null, null, null, null, e.private, e.assigned_to, '/signing/docusign/' || e.id
    from public.ds_envelopes e cross join t join ru on ru.k = 'renewal' where e.status = 'completed' and e.renews_on <= t.d + ru.n and not exists (select 1 from public.ds_envelopes x where x.replaces_id = e.id and x.status = 'completed')
  union all
  select 'step:' || s.id, 'case_step', c.ref || ': step overdue', s.seq || '. ' || s.title || ', due ' || s.due_on, s.due_on, c.merchant_id, null, null, null, null, null, c.private or not public.merchant_is_public(c.merchant_id), coalesce(s.assigned_to, c.assigned_to), '/cases/' || c.id
    from public.case_tasks s join public.cases c on c.id = s.case_id cross join t join ru on ru.k = 'case_step' where s.status = 'open' and s.due_on < t.d - ru.n and c.status in ('open', 'waiting') and not exists (select 1 from public.case_tasks p where p.case_id = s.case_id and p.seq < s.seq and p.required and p.status = 'open')
  union all
  select 'ended:' || r.id, 'termination', 'Unpaid amount after a partnership ended', to_char(r.earned_period, 'Mon YYYY'), r.created_at::date, null, null, null, r.earned_period, null, null, false, (select id from public.profiles where is_designated_owner and active limit 1), '/payouts' from public.termination_reviews r join ru on ru.k = 'termination' where r.decision = 'pending'
$$;

-- ================================================================ security
do $$
declare t text; f text;
begin
  foreach t in array array['case_types', 'case_templates', 'case_tasks', 'case_checks', 'case_task_files', 'bank_references', 'payee_requirements', 'payee_exceptions', 'termination_reviews', 'terminal_moves', 'terminal_costs', 'ds_settings', 'ds_templates', 'ds_envelopes', 'ds_documents', 'ds_recipients', 'ds_events', 'sheet_sources', 'sheet_rows', 'sheet_row_versions'] loop
    execute format('alter table public.%I enable row level security', t); execute format('revoke all on public.%I from anon, authenticated', t); execute format('grant all on public.%I to service_role', t); execute format('grant select on public.%I to authenticated', t);
    if t not in ('ds_events', 'terminal_moves', 'sheet_row_versions', 'case_checks') then execute format('create trigger audit_%s after insert or update or delete on public.%I for each row execute function public.write_audit()', t, t); end if;
  end loop;
  for t, f in select * from (values ('case_tasks', 'cases'), ('case_checks', 'cases'), ('case_task_files', 'cases'), ('bank_references', 'money'), ('payee_requirements', 'money'), ('payee_exceptions', 'money'), ('termination_reviews', 'money'), ('terminal_moves', 'equipment'), ('terminal_costs', 'equipment'), ('ds_envelopes', 'documents'), ('ds_documents', 'documents'), ('ds_recipients', 'documents'), ('ds_events', 'documents'), ('ds_templates', 'documents')) x loop
    execute format('create policy %I on public.%I as restrictive for select to authenticated using ((select public.module_ok(%L, ''view'')))', t || '_module_view', t, f);
  end loop;
  foreach f in array array['guard_case_close()', 'stamp_bank_reference()', 'reopen_payout_approval()', 'queue_termination_review()', 'log_terminal_move()', 'ds_sent(uuid, text, text, boolean)', 'ds_event(text, text, text, text, text, timestamptz, text, text)', 'ds_filed(uuid, jsonb, text)', 'ds_payload(uuid)', 'stage_sheet(uuid, jsonb, text)', 'core_issues()', 'current_issues()'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f); execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['save_case_template(jsonb)', 'case_template_choices(text, uuid)', 'open_case(jsonb)', 'case_blockers(bigint)', 'case_step(bigint, text, text)', 'verify_bank_reference(uuid, boolean, text)', 'payee_requirement(text, uuid, text)', 'decide_termination(bigint, text, text, text, date)', 'move_terminal(uuid, text, date, uuid, text, text, text, uuid)', 'equipment_summary()',
    'ds_visible(uuid)', 'ds_hash(uuid)', 'ds_problems(uuid)', 'ds_save(jsonb)', 'ds_submit(uuid)', 'ds_approve(uuid, text)', 'ds_begin_send(uuid, text, boolean)', 'ds_authorize(uuid, text, text)', 'save_ds_template(jsonb)', 'decide_sheet_row(bigint, text, jsonb)'] loop
    execute format('revoke execute on function public.%s from public, anon', f); execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
revoke all on public.bank_register from anon, authenticated; grant select on public.bank_register to authenticated, service_role;
grant insert, update on public.case_types to authenticated;
create policy case_types_select on public.case_types for select to authenticated using ((select public.is_staff()));
create policy case_types_insert on public.case_types for insert to authenticated with check ((select public.is_owner()));
create policy case_types_update on public.case_types for update to authenticated using ((select public.is_owner()));
create policy case_templates_select on public.case_templates for select to authenticated using ((select public.is_private_owner()) or ((select public.is_staff()) and (program_id is null or public.program_is_public(program_id))));
grant update (active, is_default) on public.case_templates to authenticated;
create policy case_templates_update on public.case_templates for update to authenticated using ((select public.is_owner()) and ((select public.is_private_owner()) or program_id is null or public.program_is_public(program_id)));
create policy case_tasks_select on public.case_tasks for select to authenticated using (public.case_visible(case_id));
create policy case_checks_select on public.case_checks for select to authenticated using (exists (select 1 from public.case_tasks t where t.id = case_task_id));
create policy case_files_select on public.case_task_files for select to authenticated using (exists (select 1 from public.case_tasks t where t.id = case_task_id));
grant insert on public.bank_references, public.payee_exceptions, public.terminal_costs to authenticated;
create policy bank_refs_select on public.bank_references for select to authenticated using (public.staff_can_see_merchant(merchant_id));
create policy bank_refs_insert on public.bank_references for insert to authenticated with check (public.staff_can_see_merchant(merchant_id) and (select public.module_ok('money', 'edit')));
grant insert, update, delete on public.payee_requirements to authenticated;
create policy payee_req_select on public.payee_requirements for select to authenticated using ((select public.is_staff()));
create policy payee_req_write on public.payee_requirements for all to authenticated using ((select public.is_owner())) with check ((select public.is_owner()));
grant update (revoked_at) on public.payee_exceptions to authenticated;
create policy payee_exc_select on public.payee_exceptions for select to authenticated using ((select public.is_staff()));
create policy payee_exc_insert on public.payee_exceptions for insert to authenticated with check ((select public.is_owner()));
create policy payee_exc_update on public.payee_exceptions for update to authenticated using ((select public.is_owner()));
create policy termination_select on public.termination_reviews for select to authenticated using ((select public.is_owner()));
drop policy terminals_staff on public.terminals;
create policy terminals_staff on public.terminals for all to authenticated using (case when merchant_id is null then (select public.is_staff()) else public.staff_can_see_merchant(merchant_id) end) with check (case when merchant_id is null then (select public.is_staff()) else public.staff_can_see_merchant(merchant_id) end);
create policy moves_select on public.terminal_moves for select to authenticated using (exists (select 1 from public.terminals t where t.id = terminal_id) and (merchant_id is null or public.staff_can_see_merchant(merchant_id)));
create policy costs_select on public.terminal_costs for select to authenticated using (exists (select 1 from public.terminals t where t.id = terminal_id) and (merchant_id is null or public.staff_can_see_merchant(merchant_id)));
create policy costs_insert on public.terminal_costs for insert to authenticated with check ((select public.module_ok('equipment', 'edit')) and exists (select 1 from public.terminals t where t.id = terminal_id) and (merchant_id is null or public.staff_can_see_merchant(merchant_id)));
grant update (disputed, dispute_note) on public.terminal_costs to authenticated;
create policy costs_update on public.terminal_costs for update to authenticated using ((select public.is_owner()) and exists (select 1 from public.terminals t where t.id = terminal_id));
grant update (environment, account_ref, enabled, allowance, used, period_start, warn_at, overage_approved_until) on public.ds_settings to authenticated;
create policy ds_settings_select on public.ds_settings for select to authenticated using ((select public.is_owner()));
create policy ds_settings_update on public.ds_settings for update to authenticated using ((select public.is_private_owner()));
create policy ds_templates_select on public.ds_templates for select to authenticated using ((select public.is_staff()));
create policy ds_envelopes_select on public.ds_envelopes for select to authenticated using (public.ds_visible(id));
create policy ds_documents_select on public.ds_documents for select to authenticated using (public.ds_visible(envelope_id));
create policy ds_recipients_select on public.ds_recipients for select to authenticated using (public.ds_visible(envelope_id));
create policy ds_events_select on public.ds_events for select to authenticated using (public.ds_visible(envelope_id));
grant insert, update on public.sheet_sources to authenticated;
create policy sheet_sources_select on public.sheet_sources for select to authenticated using ((select public.is_staff()));
create policy sheet_sources_insert on public.sheet_sources for insert to authenticated with check ((select public.is_private_owner()));
create policy sheet_sources_update on public.sheet_sources for update to authenticated using ((select public.is_private_owner()));
create policy sheet_rows_select on public.sheet_rows for select to authenticated using ((select public.is_private_owner()) or ((select public.is_staff()) and not private));
create policy sheet_versions_select on public.sheet_row_versions for select to authenticated using (exists (select 1 from public.sheet_rows r where r.id = row_id));

-- ================================================================ starting catalog, for the owner to rename or switch off
insert into public.case_types (code, label, category, department, case_kind, sort) values
  ('other', 'Other', 'General', 'Operations', 'support', 1),
  ('chargeback_dispute', 'Chargeback dispute', 'General', 'Risk', 'dispute', 2),
  ('agent_paperwork', 'Agent profile or paperwork', 'Agent management', 'Sales Support', 'support', 3),
  ('agent_code', 'Agent code update', 'Agent management', 'Sales Support', 'support', 4),
  ('marketing', 'Marketing', 'Sales and marketing', 'Marketing', 'support', 5),
  ('referrals_promos', 'Referrals and promotions', 'Sales and marketing', 'Marketing', 'support', 6),
  ('proposal', 'Proposals and statements', 'Sales and marketing', 'Sales Support', 'support', 7),
  ('prospect', 'Prospect follow-up', 'Sales and marketing', 'Sales Support', 'support', 8),
  ('reporting_access', 'Online reporting access', 'Statements and reporting', 'Merchant Services', 'question', 9),
  ('statement_request', 'Statement request', 'Statements and reporting', 'Merchant Services', 'question', 10),
  ('gateway_enhancement', 'Gateway enhancement request', 'Product feedback', 'Sales Support', 'support', 11),
  ('feature_request', 'Feature request', 'Product feedback', 'Sales Support', 'support', 12),
  ('gateway_question', 'Gateway feature question', 'Product feedback', 'Merchant Services', 'question', 13),
  ('gift_cards', 'Gift cards', 'Technical support', 'Technical Support', 'support', 14),
  ('gateway_issue', 'Gateway issue', 'Technical support', 'Technical Support', 'support', 15),
  ('integration_issue', 'Property or POS integration issue', 'Technical support', 'Technical Support', 'support', 16),
  ('terminal_issue', 'Terminal issue or question', 'Technical support', 'Technical Support', 'equipment', 17),
  ('technical_issue', 'Technical issue', 'Technical support', 'Technical Support', 'support', 18),
  ('supplies', 'Supplies request', 'Equipment and supplies', 'Merchant Services', 'equipment', 19),
  ('equipment', 'Equipment', 'Equipment and supplies', 'Equipment', 'equipment', 20),
  ('transfer_processor', 'Transfer to processor', 'Closure and retention', 'Reception', 'support', 21),
  ('seasonal_hold', 'Seasonal hold', 'Closure and retention', 'Merchant Services', 'support', 22),
  ('retention', 'Retention or closure request', 'Closure and retention', 'Retention', 'support', 23),
  ('account_closure', 'Account closure', 'Closure and retention', 'Account Closure', 'support', 24),
  ('security_issue', 'Risk or security issue', 'Risk and compliance', 'Risk', 'support', 25),
  ('pci', 'PCI', 'Risk and compliance', 'Merchant Services', 'support', 26),
  ('ban_control', 'BAN control', 'Risk and compliance', 'Merchant Services', 'support', 27),
  ('chargebacks', 'Chargebacks', 'Risk and compliance', 'Chargebacks', 'dispute', 28),
  ('gateway_fee', 'Gateway membership fee', 'Fees and billing', 'Accounting', 'reconciliation', 29),
  ('etf_adjustment', 'Closure: adjust termination fee', 'Fees and billing', 'Accounting', 'reconciliation', 30),
  ('recurring_fee_rejection', 'Recurring fee rejection', 'Fees and billing', 'Accounting', 'reconciliation', 31),
  ('ach_log_recurring', 'ACH log, recurring', 'Fees and billing', 'Accounting', 'reconciliation', 32),
  ('ach_log', 'ACH log', 'Fees and billing', 'Accounting', 'reconciliation', 33),
  ('rates_fees', 'Rates and fees', 'Fees and billing', 'Sales Support', 'question', 34),
  ('cash_advance', 'Cash advance', 'Deposits and funding', 'Merchant Services', 'question', 35),
  ('transaction_question', 'Transaction question', 'Deposits and funding', 'Merchant Services', 'question', 36),
  ('ach_rejection', 'ACH rejection', 'Deposits and funding', 'Merchant Services', 'reconciliation', 37),
  ('deposits', 'Deposits, withdrawals and reconciling', 'Deposits and funding', 'Merchant Services', 'reconciliation', 38),
  ('bank_change_card', 'Bank change, card', 'Merchant account changes', 'Merchant Services', 'support', 39),
  ('bank_change_ach', 'Bank change, ACH', 'Merchant account changes', 'Merchant Services', 'support', 40),
  ('maintenance', 'Maintenance request', 'Merchant account changes', 'Merchant Services', 'support', 41),
  ('parent_update', 'Parent account update', 'Merchant account changes', 'Sales Support', 'support', 42),
  ('ach_application', 'ACH application', 'Applications and onboarding', 'Applications', 'support', 43),
  ('new_application', 'New application', 'Applications and onboarding', 'Applications', 'support', 44),
  ('deployment', 'Onboarding or deployment request', 'Applications and onboarding', 'Merchant Services', 'support', 45);
insert into public.case_templates (type_code, name, description, is_default, tasks) values
  ('technical_issue', 'Technical support', 'Swapping a unit is an Equipment case.', true, '[{"title": "Find out what is wrong", "department": "Technical Support", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Which device and location"}, {"label": "What the merchant sees"}, {"label": "When it started"}]}, {"title": "Troubleshoot with the merchant", "department": "Technical Support", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Power and network checked"}, {"label": "Restart and test sale tried"}, {"label": "Result noted"}]}, {"title": "Escalate to the processor or vendor", "department": "Merchant Services", "days": 2, "required": false, "attachment": false, "checks": [{"label": "Ticket reference noted"}, {"label": "Merchant told what happens next"}]}, {"title": "Confirm it works", "department": "Technical Support", "days": 3, "required": true, "attachment": false, "checks": [{"label": "Merchant confirmed"}, {"label": "Resolution noted"}]}]'),
  ('deposits', 'Funding or deposit issue', 'A case never moves money.', true, '[{"title": "Get the deposit details", "department": "Technical Support", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Dates and amounts expected"}, {"label": "What actually arrived"}]}, {"title": "Review batches and the funding report", "department": "Merchant Services", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Batches closed"}, {"label": "Funding report checked"}, {"label": "Holds or reserves checked"}]}, {"title": "Check the bank reference on file", "department": "Merchant Services", "days": 2, "required": true, "attachment": false, "checks": [{"label": "Reference is verified"}, {"label": "No change is waiting"}]}, {"title": "Escalate to the processor", "department": "Merchant Services", "days": 3, "required": false, "attachment": false, "checks": [{"label": "Ticket reference noted"}, {"label": "Merchant told"}]}, {"title": "Confirm the funds arrived", "department": "Technical Support", "days": 7, "required": true, "attachment": false, "checks": [{"label": "Merchant confirmed"}, {"label": "Deposit matched"}]}]'),
  ('account_closure', 'Account closure', 'Record the closing date on the account separately.', true, '[{"title": "Confirm the request and who made it", "department": "Technical Support", "days": 1, "required": true, "attachment": true, "checks": [{"label": "Requester is an authorized contact"}, {"label": "Reason noted"}, {"label": "Last processing date agreed"}]}, {"title": "Check for open items", "department": "Risk", "days": 2, "required": true, "attachment": false, "checks": [{"label": "Open disputes"}, {"label": "Fees and termination fee"}, {"label": "Reserve"}]}, {"title": "Send the closure to the processor", "department": "Merchant Services", "days": 3, "required": true, "attachment": false, "checks": [{"label": "Request sent"}, {"label": "Reference noted"}, {"label": "Effective date noted"}]}, {"title": "Get the equipment back", "department": "Equipment", "days": 7, "required": false, "attachment": false, "checks": [{"label": "Return label sent"}, {"label": "Device received"}]}, {"title": "Confirm with the merchant", "department": "Technical Support", "days": 10, "required": false, "attachment": false, "checks": [{"label": "Closure confirmed"}, {"label": "Final statement explained"}]}]'),
  ('account_closure', 'Account reactivation', 'Reopening the account itself needs the owner.', false, '[{"title": "Confirm the request", "department": "Technical Support", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Authorized contact"}, {"label": "Reason noted"}]}, {"title": "Verify business and bank again", "department": "Risk", "days": 2, "required": true, "attachment": true, "checks": [{"label": "Ownership unchanged"}, {"label": "Bank reference verified"}, {"label": "License current"}]}, {"title": "Send the request to the processor", "department": "Merchant Services", "days": 4, "required": true, "attachment": false, "checks": [{"label": "Request sent"}, {"label": "Reference noted"}, {"label": "Decision noted"}]}, {"title": "Confirm equipment and a first sale", "department": "Technical Support", "days": 7, "required": false, "attachment": false, "checks": [{"label": "Device works"}, {"label": "First sale seen"}]}]'),
  ('equipment', 'Equipment replacement', null, true, '[{"title": "Confirm the issue", "department": "Technical Support", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Serial number confirmed"}, {"label": "Troubleshooting done"}]}, {"title": "Arrange the replacement", "department": "Equipment", "days": 2, "required": true, "attachment": false, "checks": [{"label": "Device chosen from stock"}, {"label": "Delivery address confirmed"}]}, {"title": "Record the shipment", "department": "Equipment", "days": 3, "required": false, "attachment": false, "checks": [{"label": "Carrier and tracking recorded on the device"}]}, {"title": "Follow up on setup and return", "department": "Technical Support", "days": 10, "required": false, "attachment": false, "checks": [{"label": "New device works"}, {"label": "Old device returned"}]}]'),
  ('maintenance', 'Bank account change', 'The case is a checklist. Only the bank register makes a reference verified.', true, '[{"title": "Get the request and proof", "department": "Merchant Services", "days": 1, "required": true, "attachment": true, "checks": [{"label": "The request came from an authorized contact"}, {"label": "A voided check or bank letter is in the vault"}], "instructions": "Keep the document in the vault. Do not type account numbers here."}, {"title": "Verify with a known contact", "department": "Merchant Services", "days": 2, "required": true, "attachment": false, "checks": [{"label": "Called the number already on file, not one from the request"}, {"label": "Holder name matches the legal entity"}, {"label": "The new bank reference is verified in the register"}]}, {"title": "Send the change to the processor", "department": "Merchant Services", "days": 3, "required": true, "attachment": false, "checks": [{"label": "Change sent through the approved route"}, {"label": "Confirmation reference noted"}]}, {"title": "Confirm the first deposit", "department": "Merchant Services", "days": 7, "required": false, "attachment": false, "checks": [{"label": "Deposit reached the new account"}, {"label": "Merchant told"}]}]'),
  ('bank_change_card', 'Bank account change', 'Only the bank register makes a reference verified.', true, '[{"title": "Get the request and proof", "department": "Merchant Services", "days": 1, "required": true, "attachment": true, "checks": [{"label": "The request came from an authorized contact"}, {"label": "A voided check or bank letter is in the vault"}], "instructions": "Keep the document in the vault. Do not type account numbers here."}, {"title": "Verify with a known contact", "department": "Merchant Services", "days": 2, "required": true, "attachment": false, "checks": [{"label": "Called the number already on file, not one from the request"}, {"label": "Holder name matches the legal entity"}, {"label": "The new bank reference is verified in the register"}]}, {"title": "Send the change to the processor", "department": "Merchant Services", "days": 3, "required": true, "attachment": false, "checks": [{"label": "Change sent through the approved route"}, {"label": "Confirmation reference noted"}]}, {"title": "Confirm the first deposit", "department": "Merchant Services", "days": 7, "required": false, "attachment": false, "checks": [{"label": "Deposit reached the new account"}, {"label": "Merchant told"}]}]'),
  ('bank_change_ach', 'Bank account change', 'Only the bank register makes a reference verified.', true, '[{"title": "Get the request and proof", "department": "Merchant Services", "days": 1, "required": true, "attachment": true, "checks": [{"label": "The request came from an authorized contact"}, {"label": "A voided check or bank letter is in the vault"}], "instructions": "Keep the document in the vault. Do not type account numbers here."}, {"title": "Verify with a known contact", "department": "Merchant Services", "days": 2, "required": true, "attachment": false, "checks": [{"label": "Called the number already on file, not one from the request"}, {"label": "Holder name matches the legal entity"}, {"label": "The new bank reference is verified in the register"}]}, {"title": "Send the change to the processor", "department": "Merchant Services", "days": 3, "required": true, "attachment": false, "checks": [{"label": "Change sent through the approved route"}, {"label": "Confirmation reference noted"}]}, {"title": "Confirm the first deposit", "department": "Merchant Services", "days": 7, "required": false, "attachment": false, "checks": [{"label": "Deposit reached the new account"}, {"label": "Merchant told"}]}]'),
  ('chargeback_dispute', 'Chargeback response', 'The CRM does not send the response.', false, '[{"title": "Collect the evidence", "department": "Chargebacks", "days": 2, "required": true, "attachment": true, "checks": [{"label": "Receipt or proof of delivery"}, {"label": "Merchant statement"}]}]'),
  ('new_application', 'Onboarding', 'Statuses are changed on the application, not here.', true, '[{"title": "Review application and ownership", "department": "Onboarding", "days": 1, "required": true, "attachment": false, "checks": [{"label": "Legal name matches"}, {"label": "Owners and signer confirmed"}, {"label": "Location confirmed"}]}, {"title": "Verify the bank information", "department": "Merchant Services", "days": 2, "required": true, "attachment": true, "checks": [{"label": "Proof is in the vault"}, {"label": "Holder matches the legal entity"}, {"label": "Verified with a known contact"}, {"label": "Purpose recorded"}]}, {"title": "Submit to the processor", "department": "Onboarding", "days": 3, "required": true, "attachment": false, "checks": [{"label": "Owner approved this version"}, {"label": "Receipt recorded on the application"}]}, {"title": "Confirm the decision", "department": "Risk", "days": 5, "required": true, "attachment": false, "checks": [{"label": "Decision recorded with its date"}, {"label": "Conditions noted"}]}, {"title": "Arrange equipment and training", "department": "Technical Support", "days": 7, "required": false, "attachment": false, "checks": [{"label": "Device installed"}, {"label": "First sale seen"}]}]');
