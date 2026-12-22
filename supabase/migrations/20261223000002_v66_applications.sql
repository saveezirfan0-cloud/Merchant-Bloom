-- V6.6.1, part 2: processor applications kept apart from accounts, versioned application forms, manual eligibility,
-- verified live status, lost revenue follow-ups and the morning digest.

create or replace function public.eastern_today() returns date language sql stable set search_path = public as $$ select (now() at time zone 'America/New_York')::date $$;

-- ---------------------------------------------------------------- forms
create table public.application_templates (
  id uuid primary key default gen_random_uuid(),
  program_id uuid references public.programs(id),   -- null: the general form
  version int not null, name text not null, fields jsonb not null check (jsonb_typeof(fields) = 'array'),
  proofs text[] not null default '{}', physical_address_required boolean not null default false, api_supported boolean not null default false,
  note text, active boolean not null default true,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create unique index application_templates_version_idx on public.application_templates (coalesce(program_id, '00000000-0000-0000-0000-000000000000'), version);
create unique index application_templates_active_idx on public.application_templates (coalesce(program_id, '00000000-0000-0000-0000-000000000000')) where active;

create sequence public.application_ref_seq;
create table public.applications (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique default 'A-' || lpad(nextval('public.application_ref_seq')::text, 5, '0'),
  source_key text unique, lead_id uuid references public.leads(id) on delete set null,
  legal_entity_id uuid not null references public.legal_entities(id), site_id uuid references public.sites(id),
  program_id uuid not null references public.programs(id),
  product text not null default 'card' check (product in ('card', 'ach', 'gift', 'cash_discount', 'other')),
  dba_name text not null check (length(btrim(dba_name)) >= 2),
  status text not null default 'draft' check (status in ('draft', 'prospect', 'received', 'incomplete', 'pre_submitted', 'withdrawn_before', 'submitted', 'underwriting', 'approved', 'declined', 'withdrawn_after')),
  status_on date not null default public.eastern_today(), status_changed_at timestamptz not null default now(),
  submitted_on date, decided_on date, receipt_ref text, replaces_id uuid references public.applications(id),
  merchant_id uuid unique references public.merchants(id),
  iso_partner_id uuid references public.iso_partners(id), assigned_to uuid references public.profiles(id) on delete set null, backup_to uuid references public.profiles(id) on delete set null,
  next_action text, next_action_due date,
  template_id uuid not null references public.application_templates(id), data jsonb not null default '{}', version int not null default 1,
  approved_version int, approved_by uuid references public.profiles(id) on delete set null, approved_at timestamptz,
  duplicate_reason text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index applications_entity_idx on public.applications (legal_entity_id);
create index applications_site_idx on public.applications (site_id);
create index applications_program_idx on public.applications (program_id, status);
create index applications_assigned_idx on public.applications (assigned_to);
create index applications_lead_idx on public.applications (lead_id);
create index applications_replaces_idx on public.applications (replaces_id);
create table public.application_versions (
  application_id uuid not null references public.applications(id), version int not null, template_id uuid not null references public.application_templates(id), data jsonb not null,
  reason text, created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(), primary key (application_id, version)
);
create table public.application_events (
  id bigint generated always as identity primary key, application_id uuid not null references public.applications(id),
  from_status text, to_status text not null, happened_on date not null, reason text, receipt_ref text, raw_status text,
  actor uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index application_events_app_idx on public.application_events (application_id);
create trigger application_events_append_only before update or delete on public.application_events for each row execute function public.append_only();
create trigger application_versions_append_only before update or delete on public.application_versions for each row execute function public.append_only();
create table public.application_proofs (
  id bigint generated always as identity primary key, application_id uuid not null references public.applications(id),
  kind text not null check (kind in ('bank_proof', 'id', 'license', 'statement', 'tax_form', 'site_photo', 'other')),
  vault_document_id uuid not null references public.vault_documents(id), expires_on date,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(), unique (application_id, vault_document_id)
);

-- ---------------------------------------------------------------- program rules a person checks before quoting or boarding
create table public.program_rules (
  id uuid primary key default gen_random_uuid(), program_id uuid not null references public.programs(id),
  kind text not null check (kind in ('state', 'entity_type', 'mcc', 'channel', 'product', 'equipment', 'license', 'max_chargeback_pct', 'max_ticket', 'reserve', 'settlement', 'fee', 'other')),
  mode text not null default 'block' check (mode in ('allow', 'block', 'require', 'limit', 'note')),
  value text not null, source_ref text not null check (length(btrim(source_ref)) >= 3), evidence_on date not null, expires_on date,
  superseded_at timestamptz, created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index program_rules_program_idx on public.program_rules (program_id);
create table public.eligibility_reviews (
  id bigint generated always as identity primary key, application_id uuid not null references public.applications(id), version int not null,
  outcome text not null check (outcome in ('suitable', 'unsuitable', 'unclear')), findings jsonb not null, note text not null check (length(btrim(note)) >= 3),
  reviewer uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index eligibility_reviews_app_idx on public.eligibility_reviews (application_id);
alter table public.agreements
  add column etf_kind text check (etf_kind in ('none', 'amount', 'percent', 'formula')), add column etf_amount numeric(14,2) check (etf_amount >= 0), add column etf_formula text, add column etf_expires_on date,
  add column reserve_terms text, add column settlement_terms text;

-- ---------------------------------------------------------------- account states and milestones
alter table public.merchants add column product text not null default 'card' check (product in ('card', 'ach', 'gift', 'cash_discount', 'other')),
  add column live_since date, add column closed_on date, add column suspended_on date, add column issuance_ref text;
create table public.account_milestones (
  merchant_id uuid not null references public.merchants(id) on delete cascade, kind text not null check (kind in ('first_transaction', 'first_settlement', 'first_residual')),
  happened_on date not null, source text not null check (length(btrim(source)) >= 3), recorded_by uuid default auth.uid() references public.profiles(id) on delete set null, recorded_at timestamptz not null default now(),
  primary key (merchant_id, kind)
);
create table public.account_events (
  id bigint generated always as identity primary key, merchant_id uuid not null references public.merchants(id) on delete cascade,
  event text not null check (event in ('registered', 'live', 'suspended', 'closed', 'reopened', 'status')), happened_on date not null, reason text,
  actor uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index account_events_merchant_idx on public.account_events (merchant_id);

create or replace function public.account_state(m public.merchants) returns text language sql stable set search_path = public as $$
  select case when m.merged_into is not null then 'merged' when m.closed_on is not null or m.status = 'closed' then 'closed'
              when m.suspended_on is not null or m.status = 'inactive' then 'suspended' when m.live_since is not null then 'live'
              when m.status = 'active' then 'unverified' else 'approved_not_live' end
$$;

create or replace function public.application_visible(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and exists (
    select 1 from public.applications a where a.id = p_id and public.program_is_public(a.program_id) and public.merchant_is_public(a.merchant_id) and public.entity_is_public(a.legal_entity_id)))
$$;
create or replace function public.link_visible(p_kind text, p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and case p_kind
    when 'merchant' then p_id is not null and public.merchant_is_public(p_id)
    when 'lead' then public.lead_is_public(p_id)
    when 'site' then public.site_is_public(p_id)
    when 'legal_entity' then public.entity_is_public(p_id)
    when 'group' then public.group_is_public(p_id)
    when 'application' then public.application_visible(p_id)
    when 'iso' then exists (select 1 from public.iso_partners where id = p_id)
    when 'referral' then exists (select 1 from public.referral_partners where id = p_id)
    else false end)
$$;

-- Every list, card and count reads this one view, so a number and its drill-down always agree.
create view public.application_list with (security_invoker = true) as
  select a.id, a.ref, a.dba_name, a.product, a.status, a.status_on, a.status_changed_at, a.submitted_on, a.decided_on, a.created_at, a.program_id, a.legal_entity_id, a.site_id, a.merchant_id, a.iso_partner_id, a.assigned_to,
         a.next_action, a.next_action_due, a.version, a.approved_version, e.legal_name, s.name as site_name, s.state, m.mid, m.live_since,
         case when a.status = 'approved' then case when a.merchant_id is null then 'pending_issuance' else public.account_state(m) end end as account_state,
         case when a.status in ('draft', 'prospect') then 'preparing' when a.status in ('received', 'incomplete', 'pre_submitted') then 'received_not_submitted' when a.status in ('submitted', 'underwriting') then 'with_processor'
              when a.status = 'withdrawn_before' then 'withdrawn_before' when a.status <> 'approved' then a.status when a.merchant_id is null then 'pending_issuance' else public.account_state(m) end as bucket
    from public.applications a join public.legal_entities e on e.id = a.legal_entity_id left join public.sites s on s.id = a.site_id left join public.merchants m on m.id = a.merchant_id;

create or replace function public.pipeline_counts(p_from date default null, p_to date default null, p_program uuid default null, p_iso uuid default null, p_assigned uuid default null)
returns table (bucket text, applications bigint, locations bigint, entities bigint) language sql stable set search_path = public as $$
  select l.bucket, count(*), count(distinct l.site_id), count(distinct l.legal_entity_id) from public.application_list l
   where (p_from is null or l.status_on >= p_from) and (p_to is null or l.status_on <= p_to) and (p_program is null or l.program_id = p_program)
     and (p_iso is null or l.iso_partner_id = p_iso) and (p_assigned is null or l.assigned_to = p_assigned) group by 1
$$;
-- A cohort is everything submitted in the period, wherever it stands now.
create or replace function public.conversion_cohort(p_from date, p_to date) returns table (submitted bigint, approved bigint, live bigint, first_residual bigint, submitted_to_live numeric, approved_to_live numeric, median_days_to_decision numeric, median_days_to_live numeric)
language sql stable set search_path = public as $$
  with c as (select l.*, l.live_since is not null and l.status = 'approved' is_live, exists (select 1 from public.account_milestones x where x.merchant_id = l.merchant_id and x.kind = 'first_residual') res
               from public.application_list l where l.submitted_on between p_from and p_to)
  select count(*), count(*) filter (where status = 'approved'), count(*) filter (where is_live), count(*) filter (where res),
         round(count(*) filter (where is_live)::numeric / nullif(count(*), 0) * 100, 1), round(count(*) filter (where is_live)::numeric / nullif(count(*) filter (where status = 'approved'), 0) * 100, 1),
         percentile_cont(0.5) within group (order by decided_on - submitted_on)::numeric, (percentile_cont(0.5) within group (order by case when is_live then live_since - decided_on end))::numeric from c
$$;

-- ---------------------------------------------------------------- creating and editing
create or replace function public.has_raw_id(v text) returns boolean language sql immutable set search_path = public as $$
  select coalesce(v ~ '(^|[^0-9])[0-9]{3}-[0-9]{2}-[0-9]{4}([^0-9]|$)' or v ~ '(^|[^0-9])[0-9]{2}-[0-9]{7}([^0-9]|$)' or v ~ '(^|[^0-9])[0-9]{9}([^0-9]|$)' or v ~ '(^|[^0-9])([0-9][ -]?){13,19}([^0-9]|$)', false)
$$;
create or replace function public.create_application(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.applications; v_tpl public.application_templates; v_prog uuid := (p ->> 'program_id')::uuid; v_ent uuid := (p ->> 'legal_entity_id')::uuid; v_site uuid := nullif(p ->> 'site_id', '')::uuid; v_prod text := coalesce(nullif(p ->> 'product', ''), 'card'); e public.legal_entities; s public.sites; v_data jsonb := '{}'; v_dup text;
begin
  if not (public.is_staff() or public.is_backend()) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('applications', 'edit');
  if nullif(p ->> 'source_key', '') is not null then
    select * into v from public.applications where source_key = p ->> 'source_key';
    if found then return jsonb_build_object('id', v.id, 'ref', v.ref, 'existing', true); end if;
  end if;
  if not exists (select 1 from public.programs where id = v_prog) or not (public.is_backend() or public.is_private_owner() or public.program_is_public(v_prog)) then raise exception 'Program not found.'; end if;
  if not public.is_backend() and (not public.link_visible('legal_entity', v_ent) or (v_site is not null and not public.link_visible('site', v_site))) then raise exception 'Record not found.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('application:' || v_ent || coalesce(v_site::text, '') || v_prog || v_prod, 0));
  select a.ref into v_dup from public.applications a where a.legal_entity_id = v_ent and a.site_id is not distinct from v_site and a.program_id = v_prog and a.product = v_prod
     and a.status not in ('declined', 'withdrawn_before', 'withdrawn_after') limit 1;
  if v_dup is not null and nullif(p ->> 'replaces_id', '') is null then
    if length(btrim(coalesce(p ->> 'duplicate_reason', ''))) < 5 then raise exception 'Application % already covers this location, program and product. The owner can allow a second one with a reason.', v_dup using errcode = 'P0001'; end if;
    if not (public.is_owner() or public.is_backend()) then raise exception 'Only the owner can allow a second application.' using errcode = '42501'; end if;
  end if;
  select * into v_tpl from public.application_templates where active and (program_id = v_prog or program_id is null) order by program_id nulls last limit 1;
  if not found then raise exception 'No application form is set up.' using errcode = 'P0001'; end if;
  -- What is already verified on file is filled in, with where it came from.
  select * into e from public.legal_entities where id = v_ent; select * into s from public.sites where id = v_site;
  select coalesce(jsonb_object_agg(k, jsonb_build_object('v', val, 's', 'known', 'src', src, 'on', public.eastern_today())), '{}') into v_data from (values
    ('legal_name', e.legal_name, 'Legal entity'), ('entity_type', e.entity_type, 'Legal entity'), ('website', coalesce(s.website, e.website), 'Company record'),
    ('legal_street', e.street, 'Legal entity'), ('legal_city', e.city, 'Legal entity'), ('legal_state', e.state, 'Legal entity'), ('legal_postal', e.postal_code, 'Legal entity'),
    ('site_street', s.street, 'Location'), ('site_city', s.city, 'Location'), ('site_state', s.state, 'Location'), ('site_postal', s.postal_code, 'Location'), ('site_phone', s.phone, 'Location'), ('site_fax', s.fax, 'Location')) x(k, val, src)
   where nullif(btrim(val), '') is not null and exists (select 1 from jsonb_array_elements(v_tpl.fields) f where f ->> 'key' = k);
  insert into public.applications (source_key, lead_id, legal_entity_id, site_id, program_id, product, dba_name, iso_partner_id, assigned_to, template_id, data, duplicate_reason, replaces_id)
  values (nullif(p ->> 'source_key', ''), nullif(p ->> 'lead_id', '')::uuid, v_ent, v_site, v_prog, v_prod, btrim(p ->> 'dba_name'), nullif(p ->> 'iso_partner_id', '')::uuid, nullif(p ->> 'assigned_to', '')::uuid, v_tpl.id, v_data,
          case when v_dup is not null then btrim(p ->> 'duplicate_reason') end, nullif(p ->> 'replaces_id', '')::uuid) returning * into v;
  insert into public.application_versions (application_id, version, template_id, data, reason) values (v.id, 1, v.template_id, v.data, 'Started');
  insert into public.application_events (application_id, to_status, happened_on, reason) values (v.id, 'draft', v.status_on, case when v.replaces_id is not null then 'Resubmission' else 'Started' end);
  return jsonb_build_object('id', v.id, 'ref', v.ref, 'existing', false);
end $$;

-- p_data: {field: {"v": value, "s": "known"|"unknown"|"not_applicable"}}. A change after approval cancels the approval.
create or replace function public.save_application(p_id uuid, p_version int, p_data jsonb, p_reason text default null) returns int
language plpgsql security definer set search_path = public as $$
declare a public.applications; f jsonb; v_new jsonb; v jsonb; v_old jsonb; k text;
begin
  perform public.require_module('applications', 'edit');
  select * into a from public.applications where id = p_id for update;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  if a.status not in ('draft', 'prospect', 'received', 'incomplete', 'pre_submitted') then raise exception 'A submitted application cannot be edited. Start a resubmission.' using errcode = 'P0001'; end if;
  if a.version <> p_version then raise exception 'Someone saved a newer version. Reload before editing.' using errcode = 'P0001'; end if;
  v_new := a.data;
  for f in select * from jsonb_array_elements((select fields from public.application_templates where id = a.template_id)) loop
    k := f ->> 'key'; continue when not p_data ? k;
    v := p_data -> k; v_old := a.data -> k;
    if coalesce(v ->> 's', 'known') not in ('known', 'unknown', 'not_applicable') then raise exception 'Unknown answer state.'; end if;
    if f ->> 'type' in ('text', 'long', 'reference') and public.has_raw_id(v ->> 'v') then
      raise exception '% looks like a tax, identity, bank or card number. Keep it in the document vault and enter the reference here.', f ->> 'label' using errcode = 'P0001';
    end if;
    if nullif(btrim(v ->> 'v'), '') is null and coalesce(v ->> 's', 'known') = 'known' then v_new := v_new - k;
    elsif v_old is null or v_old ->> 'v' is distinct from v ->> 'v' or v_old ->> 's' is distinct from coalesce(v ->> 's', 'known') then
      v_new := v_new || jsonb_build_object(k, jsonb_build_object('v', case when coalesce(v ->> 's', 'known') = 'known' then btrim(v ->> 'v') end, 's', coalesce(v ->> 's', 'known'),
                 'src', coalesce(nullif(v ->> 'src', ''), public.person_name(auth.uid()), 'Typed'), 'on', public.eastern_today()));
    end if;
  end loop;
  if v_new = a.data then return a.version; end if;
  update public.applications set data = v_new, version = a.version + 1, approved_version = null, approved_by = null, approved_at = null, updated_at = now() where id = p_id;
  insert into public.application_versions (application_id, version, template_id, data, reason) values (p_id, a.version + 1, a.template_id, v_new, nullif(btrim(p_reason), ''));
  return a.version + 1;
end $$;

create or replace function public.check_application(p_id uuid) returns table (field text, label text, problem text, blocking boolean)
language plpgsql stable security definer set search_path = public as $$
declare a public.applications; t public.application_templates; f jsonb; v jsonb; n numeric; st text; m record; s public.sites; e public.legal_entities; p text;
begin
  select * into a from public.applications where id = p_id;
  if not found or not (public.is_backend() or public.application_visible(p_id)) then raise exception 'Application not found.'; end if;
  select * into t from public.application_templates where id = a.template_id; select * into s from public.sites where id = a.site_id; select * into e from public.legal_entities where id = a.legal_entity_id;
  for f in select * from jsonb_array_elements(t.fields) loop
    v := a.data -> (f ->> 'key'); st := coalesce(v ->> 's', 'missing'); field := f ->> 'key'; label := f ->> 'label'; blocking := true;
    if st = 'missing' then if coalesce((f ->> 'required')::boolean, false) then problem := 'Missing'; return next; end if; continue; end if;
    if st = 'unknown' then problem := 'Marked unknown'; blocking := coalesce((f ->> 'required')::boolean, false); return next; continue; end if;
    if st = 'not_applicable' then if coalesce((f ->> 'required')::boolean, false) and not coalesce((f ->> 'may_be_na')::boolean, false) then problem := 'Cannot be marked not applicable'; return next; end if; continue; end if;
    if f ->> 'type' in ('number', 'percent', 'money') then
      begin n := replace(v ->> 'v', ',', '')::numeric; exception when others then problem := 'Not a number'; return next; continue; end;
      if n < 0 then problem := 'Cannot be negative'; return next; elsif f ->> 'type' = 'percent' and n > 100 then problem := 'Above 100%'; return next; end if;
    elsif f ->> 'type' = 'select' and not (f -> 'options') ? (v ->> 'v') then problem := 'Not one of the choices'; return next; end if;
  end loop;
  -- Each mix stands on its own and adds up to 100.
  for m in select x ->> 'mix' mix, bool_or(coalesce((x ->> 'required')::boolean, false)) req, count(*) filter (where a.data ? (x ->> 'key')) filled,
                  sum(case when a.data -> (x ->> 'key') ->> 'v' ~ '^[0-9.]+$' then (a.data -> (x ->> 'key') ->> 'v')::numeric else 0 end) total
             from jsonb_array_elements(t.fields) x where x ? 'mix' group by 1 loop
    if (m.filled > 0 or m.req) and m.total <> 100 then field := 'mix:' || m.mix; label := initcap(replace(m.mix, '_', ' ')) || ' mix'; problem := 'Adds up to ' || trim_scale(m.total) || '%, not 100%'; blocking := true; return next; end if;
  end loop;
  for f in select * from jsonb_array_elements(t.fields) x where x ? 'needs_when' loop
    -- needs_when: {"field": "third_party", "is": "yes"} or {"field": "channel_other", "above": 0}
    v := a.data -> (f -> 'needs_when' ->> 'field');
    if ((f -> 'needs_when' ? 'is' and v ->> 'v' = f -> 'needs_when' ->> 'is') or (f -> 'needs_when' ? 'above' and v ->> 'v' ~ '^[0-9.]+$' and (v ->> 'v')::numeric > (f -> 'needs_when' ->> 'above')::numeric))
       and nullif(btrim(a.data -> (f ->> 'key') ->> 'v'), '') is null then field := f ->> 'key'; label := f ->> 'label'; problem := 'Needed because of another answer'; blocking := true; return next; end if;
  end loop;
  if a.site_id is null then field := 'site'; label := 'Location'; problem := 'Choose the processing location'; blocking := true; return next;
  elsif t.physical_address_required and (s.is_po_box or coalesce(a.data -> 'site_street' ->> 'v', '') ~* '^\s*(p\.?\s*o\.?|post\s+office)\s*box') then field := 'site'; label := 'Location'; problem := 'This program needs a physical address, not a PO box'; blocking := true; return next; end if;
  if a.data -> 'legal_name' ->> 'v' is not null and lower(btrim(a.data -> 'legal_name' ->> 'v')) <> lower(btrim(e.legal_name)) then field := 'legal_name'; label := 'Legal name'; problem := 'Differs from the company record (' || e.legal_name || ')'; blocking := true; return next; end if;
  if not exists (select 1 from public.contact_links l where l.link_kind = 'application' and l.link_id = p_id and l.role = 'signer' and l.effective_to is null) then field := 'signer'; label := 'Signer'; problem := 'Link at least one signer'; blocking := true; return next; end if;
  foreach p in array t.proofs loop
    if not exists (select 1 from public.application_proofs x join public.vault_documents d on d.id = x.vault_document_id where x.application_id = p_id and x.kind = p and d.purged_at is null and d.status = 'verified' and coalesce(x.expires_on, d.expires_on, 'infinity') >= public.eastern_today()) then
      field := 'proof:' || p; label := initcap(replace(p, '_', ' '));
      problem := case when exists (select 1 from public.application_proofs x join public.vault_documents d on d.id = x.vault_document_id where x.application_id = p_id and x.kind = p and coalesce(x.expires_on, d.expires_on) < public.eastern_today()) then 'Expired' when exists (select 1 from public.application_proofs x where x.application_id = p_id and x.kind = p) then 'Not verified yet' else 'Missing' end;
      blocking := true; return next;
    end if;
  end loop;
  if not coalesce((select r.version = a.version and r.outcome = 'suitable' from public.eligibility_reviews r where r.application_id = p_id order by r.id desc limit 1), false) then
    field := 'eligibility'; label := 'Eligibility'; problem := 'No suitable review of this version'; blocking := true; return next;
  end if;
  if t.program_id is null then field := 'form'; label := 'Form'; problem := 'The program has no form of its own yet. Compare with the processor''s paper form.'; blocking := false; return next; end if;
end $$;

create or replace function public.approve_application(p_id uuid, p_version int) returns void
language plpgsql security definer set search_path = public as $$
declare a public.applications; v text;
begin
  if not public.is_owner() then raise exception 'Only the owner approves an application for submission.' using errcode = '42501'; end if;
  select * into a from public.applications where id = p_id for update;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  if a.version <> p_version then raise exception 'The application changed after you opened it. Read it again before approving.' using errcode = 'P0001'; end if;
  select string_agg(c.label || ': ' || c.problem, '; ') into v from public.check_application(p_id) c where c.blocking;
  if v is not null then raise exception 'Not ready. %', v using errcode = 'P0001'; end if;
  update public.applications set approved_version = version, approved_by = auth.uid(), approved_at = now() where id = p_id;
end $$;

create or replace function public.attach_proof(p_id uuid, p_kind text, p_document uuid, p_expires date default null) returns void
language plpgsql security definer set search_path = public as $$
declare a public.applications; d public.vault_documents;
begin
  perform public.require_module('applications', 'edit');
  select * into a from public.applications where id = p_id;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  select * into d from public.vault_documents where id = p_document;
  if not found or d.purged_at is not null or (d.private and not public.is_private_owner()) then raise exception 'Document not found.'; end if;
  -- The document has to belong to this applicant: its lead, or an account of the same legal entity.
  if not (coalesce(d.lead_id = a.lead_id, false) or exists (select 1 from public.merchants m where m.id = d.merchant_id and m.legal_entity_id = a.legal_entity_id)) then raise exception 'That document belongs to someone else.' using errcode = 'P0001'; end if;
  if coalesce(p_expires, d.expires_on) < public.eastern_today() then raise exception 'That document has expired. Ask for a current copy.' using errcode = 'P0001'; end if;
  insert into public.application_proofs (application_id, kind, vault_document_id, expires_on) values (p_id, p_kind, p_document, coalesce(p_expires, d.expires_on)) on conflict do nothing;
  update public.applications set approved_version = null, approved_by = null, approved_at = null where id = p_id and approved_version is not null;
end $$;

-- What the program's recorded rules say about this application. Unknown is an answer; it is never read as allowed.
create or replace function public.check_eligibility(p_id uuid) returns table (rule_id uuid, kind text, rule text, result text, detail text, source_ref text, evidence_on date)
language plpgsql stable security definer set search_path = public as $$
declare a public.applications; r public.program_rules; v text; hit boolean; s public.sites; e public.legal_entities;
begin
  select * into a from public.applications where id = p_id;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  select * into s from public.sites where id = a.site_id; select * into e from public.legal_entities where id = a.legal_entity_id;
  for r in select * from public.program_rules q where q.program_id = a.program_id and q.superseded_at is null order by q.kind, q.value loop
    rule_id := r.id; kind := r.kind; rule := r.mode || ': ' || r.value; source_ref := r.source_ref; evidence_on := r.evidence_on; detail := null;
    v := case r.kind when 'state' then coalesce(s.state, a.data -> 'site_state' ->> 'v') when 'entity_type' then coalesce(a.data -> 'entity_type' ->> 'v', e.entity_type) when 'mcc' then a.data -> 'mcc' ->> 'v' when 'product' then a.product
           when 'equipment' then a.data -> 'equipment' ->> 'v' when 'max_chargeback_pct' then a.data -> 'chargeback_pct' ->> 'v' when 'max_ticket' then a.data -> 'high_ticket' ->> 'v' end;
    if r.expires_on < public.eastern_today() then result := 'unknown'; detail := 'The evidence expired on ' || r.expires_on;
    elsif r.mode = 'note' or r.kind in ('reserve', 'settlement', 'fee', 'other') then result := 'read'; detail := r.value;
    elsif r.kind = 'license' then
      result := case when exists (select 1 from public.application_proofs x join public.vault_documents d on d.id = x.vault_document_id where x.application_id = p_id and x.kind = 'license' and d.status = 'verified' and coalesce(x.expires_on, d.expires_on, 'infinity') >= public.eastern_today()) then 'ok' else 'restricted' end;
      detail := case when result = 'ok' then 'License on file' else 'No current license on file' end;
    elsif r.kind = 'channel' then
      if not a.data ? r.value then result := 'unknown'; detail := 'The channel mix is not filled in';
      else hit := coalesce(nullif(regexp_replace(a.data -> r.value ->> 'v', '[^0-9.]', '', 'g'), '')::numeric, 0) > 0; result := case when hit and r.mode = 'block' then 'restricted' else 'ok' end; end if;
    elsif nullif(btrim(v), '') is null then result := 'unknown'; detail := 'Not filled in';
    elsif r.kind in ('max_chargeback_pct', 'max_ticket') then result := case when v !~ '^[0-9.,]+$' then 'unknown' when replace(v, ',', '')::numeric > r.value::numeric then 'restricted' else 'ok' end; detail := v;
    else
      hit := lower(btrim(v)) = any (select lower(btrim(x)) from unnest(string_to_array(r.value, ',')) x);
      result := case when (r.mode = 'block' and hit) or (r.mode = 'allow' and not hit) then 'restricted' else 'ok' end; detail := v;
    end if;
    return next;
  end loop;
end $$;
create or replace function public.review_eligibility(p_id uuid, p_version int, p_outcome text, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare a public.applications; v jsonb; v_bad int;
begin
  perform public.require_module('applications', 'edit');
  select * into a from public.applications where id = p_id;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  if a.version <> p_version then raise exception 'The application changed after you opened it.' using errcode = 'P0001'; end if;
  select coalesce(jsonb_agg(to_jsonb(c)), '[]'), count(*) filter (where c.result in ('restricted', 'unknown')) into v, v_bad from public.check_eligibility(p_id) c;
  if p_outcome = 'suitable' and v_bad > 0 and not public.is_owner() then raise exception 'There are % restricted or unknown conditions. Only the owner can accept them, with a reason.', v_bad using errcode = '42501'; end if;
  insert into public.eligibility_reviews (application_id, version, outcome, findings, note) values (p_id, p_version, p_outcome, v, p_note);
end $$;

-- One status at a time, in order, with its date and reason. Repeating a step does nothing.
create or replace function public.move_application(p_id uuid, p_to text, p_on date default null, p_reason text default null, p_receipt text default null, p_raw text default null) returns boolean
language plpgsql security definer set search_path = public as $$
declare a public.applications; v_on date := coalesce(p_on, public.eastern_today());
begin
  if not public.is_backend() then perform public.require_module('applications', 'edit'); end if;
  select * into a from public.applications where id = p_id for update;
  if not found or not (public.is_backend() or public.application_visible(p_id)) then raise exception 'Application not found.'; end if;
  if a.status = p_to then return false; end if;
  if not (p_to = any (case a.status
      when 'draft' then array['prospect', 'received', 'incomplete', 'pre_submitted', 'withdrawn_before'] when 'prospect' then array['received', 'incomplete', 'pre_submitted', 'withdrawn_before']
      when 'received' then array['incomplete', 'pre_submitted', 'withdrawn_before'] when 'incomplete' then array['received', 'pre_submitted', 'withdrawn_before']
      when 'pre_submitted' then array['submitted', 'incomplete', 'withdrawn_before'] when 'submitted' then array['underwriting', 'approved', 'declined', 'withdrawn_after']
      when 'underwriting' then array['approved', 'declined', 'withdrawn_after'] when 'approved' then array['withdrawn_after'] else array[]::text[] end)) then
    raise exception 'An application cannot go from % to %.', replace(a.status, '_', ' '), replace(p_to, '_', ' ') using errcode = 'P0001';
  end if;
  if v_on > public.eastern_today() or v_on < a.status_on then raise exception 'The date must be between % and today.', a.status_on using errcode = 'P0001'; end if;
  if p_to in ('declined', 'withdrawn_before', 'withdrawn_after', 'incomplete') and length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give the reason.' using errcode = 'P0001'; end if;
  if p_to = 'withdrawn_after' and a.merchant_id is not null then raise exception 'An account was issued. Close the account instead.' using errcode = 'P0001'; end if;
  if p_to = 'submitted' then
    if a.approved_version is distinct from a.version then raise exception 'The owner has to approve this version first.' using errcode = 'P0001'; end if;
    if length(btrim(coalesce(p_receipt, ''))) < 3 then raise exception 'Enter the processor''s receipt or confirmation. The CRM does not submit anything itself.' using errcode = 'P0001'; end if;
  end if;
  update public.applications set status = p_to, status_on = v_on, status_changed_at = now(), updated_at = now(), receipt_ref = coalesce(nullif(btrim(p_receipt), ''), receipt_ref),
         submitted_on = case when p_to = 'submitted' then v_on else submitted_on end, decided_on = case when p_to in ('approved', 'declined') then v_on else decided_on end where id = p_id;
  insert into public.application_events (application_id, from_status, to_status, happened_on, reason, receipt_ref, raw_status) values (p_id, a.status, p_to, v_on, nullif(btrim(p_reason), ''), nullif(btrim(p_receipt), ''), p_raw);
  return true;
end $$;
create or replace function public.resubmit_application(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.applications; r jsonb;
begin
  select * into a from public.applications where id = p_id;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  if a.status not in ('declined', 'withdrawn_before', 'withdrawn_after') then raise exception 'Only a declined or withdrawn application can be started again.' using errcode = 'P0001'; end if;
  r := public.create_application(jsonb_build_object('source_key', 'again:' || p_id, 'replaces_id', p_id, 'lead_id', a.lead_id, 'legal_entity_id', a.legal_entity_id, 'site_id', a.site_id, 'program_id', a.program_id, 'product', a.product, 'dba_name', a.dba_name, 'iso_partner_id', a.iso_partner_id, 'assigned_to', a.assigned_to));
  if not (r ->> 'existing')::boolean then
    perform public.save_application((r ->> 'id')::uuid, 1, (select coalesce(jsonb_object_agg(key, value || jsonb_build_object('src', 'Earlier application ' || a.ref)), '{}') from jsonb_each(a.data)), 'Copied from ' || a.ref);
  end if;
  return r;
end $$;
create or replace function public.save_application_template(p_program uuid, p_name text, p_fields jsonb, p_proofs text[], p_physical boolean, p_note text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; n int; f jsonb;
begin
  if not public.is_owner() then raise exception 'Only the owner can change an application form.' using errcode = '42501'; end if;
  if p_program is not null and not (public.is_private_owner() or public.program_is_public(p_program)) then raise exception 'Program not found.'; end if;
  if jsonb_typeof(p_fields) <> 'array' or jsonb_array_length(p_fields) = 0 then raise exception 'Add at least one field.' using errcode = 'P0001'; end if;
  for f in select * from jsonb_array_elements(p_fields) loop
    if coalesce(f ->> 'key', '') !~ '^[a-z][a-z0-9_]{1,40}$' or length(coalesce(f ->> 'label', '')) < 2 or coalesce(f ->> 'type', '') not in ('text', 'long', 'number', 'percent', 'money', 'date', 'select', 'yesno', 'reference') then raise exception 'Field "%" is not set up correctly.', coalesce(f ->> 'label', f ->> 'key', '?') using errcode = 'P0001'; end if;
  end loop;
  if (select count(*) <> count(distinct x ->> 'key') from jsonb_array_elements(p_fields) x) then raise exception 'Two fields share a key.' using errcode = 'P0001'; end if;
  select coalesce(max(version), 0) + 1 into n from public.application_templates where program_id is not distinct from p_program;
  update public.application_templates set active = false where program_id is not distinct from p_program and active;
  insert into public.application_templates (program_id, version, name, fields, proofs, physical_address_required, note) values (p_program, n, btrim(p_name), p_fields, coalesce(p_proofs, '{}'), coalesce(p_physical, false), p_note) returning id into v;
  return v;
end $$;
-- A draft moves to the current form only when someone asks. Answers to fields the form still has are kept.
create or replace function public.use_current_form(p_id uuid) returns int
language plpgsql security definer set search_path = public as $$
declare a public.applications; t public.application_templates; v jsonb;
begin
  perform public.require_module('applications', 'edit');
  select * into a from public.applications where id = p_id for update;
  if not found or not public.application_visible(p_id) then raise exception 'Application not found.'; end if;
  if a.status not in ('draft', 'prospect', 'received', 'incomplete', 'pre_submitted') then raise exception 'A submitted application keeps its form.' using errcode = 'P0001'; end if;
  select * into t from public.application_templates where active and (program_id = a.program_id or program_id is null) order by program_id nulls last limit 1;
  if t.id = a.template_id then return a.version; end if;
  select coalesce(jsonb_object_agg(key, value), '{}') into v from jsonb_each(a.data) where key in (select f ->> 'key' from jsonb_array_elements(t.fields) f);
  update public.applications set template_id = t.id, data = v, version = a.version + 1, approved_version = null, approved_by = null, approved_at = null, updated_at = now() where id = p_id;
  insert into public.application_versions (application_id, version, template_id, data, reason) values (p_id, a.version + 1, t.id, v, 'Moved to form version ' || t.version);
  return a.version + 1;
end $$;

-- ---------------------------------------------------------------- accounts
create or replace function public.guard_account_state() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('mb.account_state', true), '') = 'on' or public.is_backend() then return new; end if;
  if (new.live_since, new.closed_on, new.suspended_on, new.issuance_ref) is distinct from (old.live_since, old.closed_on, old.suspended_on, old.issuance_ref) then raise exception 'Use Record activity, Close or Reopen on the account.' using errcode = 'P0001'; end if;
  if old.closed_on is not null and new.status <> 'closed' then raise exception 'This account is closed. The owner can reopen it.' using errcode = 'P0001'; end if;
  return new;
end $$;
create trigger guard_account_state before update on public.merchants for each row execute function public.guard_account_state();
create or replace function public.log_account_status() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('mb.account_state', true), '') <> 'on' and new.status is distinct from old.status then
    insert into public.account_events (merchant_id, event, happened_on, reason) values (new.id, 'status', public.eastern_today(), old.status || ' to ' || new.status);
  end if;
  return null;
end $$;
create trigger log_account_status after update of status on public.merchants for each row execute function public.log_account_status();

-- A MID is registered by a person with proof that it was issued. It is not live until activity is recorded.
create or replace function public.register_account(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare a public.applications; v uuid; v_mid text := btrim(coalesce(p ->> 'mid', '')); v_prog uuid; v_ent uuid; v_site uuid; v_on date := coalesce(nullif(p ->> 'opened_on', '')::date, public.eastern_today());
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('merchants', 'edit');
  if v_mid = '' then raise exception 'Enter the MID exactly as issued, with any leading zeros.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p ->> 'issuance_ref', ''))) < 3 then raise exception 'Enter the proof that this MID was issued.' using errcode = 'P0001'; end if;
  if nullif(p ->> 'application_id', '') is not null then
    select * into a from public.applications where id = (p ->> 'application_id')::uuid for update;
    if not found or not public.application_visible(a.id) then raise exception 'Application not found.'; end if;
    if a.merchant_id is not null then raise exception 'This application already has its account.' using errcode = 'P0001'; end if;
    if a.status <> 'approved' then raise exception 'The application has not been approved.' using errcode = 'P0001'; end if;
  end if;
  v_prog := coalesce(a.program_id, nullif(p ->> 'program_id', '')::uuid); v_ent := coalesce(a.legal_entity_id, nullif(p ->> 'legal_entity_id', '')::uuid); v_site := coalesce(a.site_id, nullif(p ->> 'site_id', '')::uuid);
  if v_prog is null or not (public.is_private_owner() or public.program_is_public(v_prog)) then raise exception 'Program not found.'; end if;
  if (v_ent is not null and not public.link_visible('legal_entity', v_ent)) or (v_site is not null and not public.link_visible('site', v_site)) then raise exception 'Record not found.'; end if;
  perform set_config('mb.account_state', 'on', true);
  begin
    insert into public.merchants (mid, dba_name, legal_name, program_id, legal_entity_id, site_id, product, iso_partner_id, assigned_to, status, opened_on, issuance_ref, city, state)
    values (v_mid, coalesce(a.dba_name, btrim(p ->> 'dba_name')), (select legal_name from public.legal_entities where id = v_ent), v_prog, v_ent, v_site, coalesce(a.product, nullif(p ->> 'product', ''), 'card'),
            coalesce(a.iso_partner_id, nullif(p ->> 'iso_partner_id', '')::uuid), coalesce(a.assigned_to, nullif(p ->> 'assigned_to', '')::uuid), 'pending', v_on, btrim(p ->> 'issuance_ref'),
            (select city from public.sites where id = v_site), (select state from public.sites where id = v_site)) returning id into v;
  exception when unique_violation then raise exception 'That MID already exists on this program.' using errcode = 'P0001'; end;
  if a.id is not null then
    update public.applications set merchant_id = v, updated_at = now() where id = a.id;
    insert into public.contact_links (contact_id, link_kind, link_id, role) select contact_id, 'merchant', v, role from public.contact_links where link_kind = 'application' and link_id = a.id and effective_to is null on conflict do nothing;
  end if;
  insert into public.account_events (merchant_id, event, happened_on, reason) values (v, 'registered', v_on, btrim(p ->> 'issuance_ref'));
  perform set_config('mb.account_state', '', true);
  return v;
end $$;
create or replace function public.record_milestone(p_merchant uuid, p_kind text, p_on date, p_source text) returns void
language plpgsql security definer set search_path = public as $$
declare m public.merchants;
begin
  if not public.is_backend() then perform public.require_module('merchants', 'edit'); end if;
  select * into m from public.merchants where id = p_merchant for update;
  if not found or not (public.is_backend() or public.staff_can_see_merchant(p_merchant)) then raise exception 'Merchant not found.'; end if;
  if p_on > public.eastern_today() then raise exception 'The date cannot be in the future.' using errcode = 'P0001'; end if;
  insert into public.account_milestones (merchant_id, kind, happened_on, source) values (p_merchant, p_kind, p_on, p_source) on conflict (merchant_id, kind) do nothing;
  if p_kind in ('first_transaction', 'first_settlement') and m.live_since is null and m.closed_on is null then
    perform set_config('mb.account_state', 'on', true);
    update public.merchants set live_since = p_on, status = 'active' where id = p_merchant;
    insert into public.account_events (merchant_id, event, happened_on, reason) values (p_merchant, 'live', p_on, p_source);
    perform set_config('mb.account_state', '', true);
  end if;
end $$;
create or replace function public.set_account_state(p_merchant uuid, p_event text, p_on date, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare m public.merchants;
begin
  perform public.require_module('merchants', 'edit');
  select * into m from public.merchants where id = p_merchant for update;
  if not found or not public.staff_can_see_merchant(p_merchant) then raise exception 'Merchant not found.'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  if p_on is null or p_on > public.eastern_today() or p_on < m.opened_on then raise exception 'Check the date.' using errcode = 'P0001'; end if;
  if p_event = 'reopened' and not public.is_owner() then raise exception 'Only the owner can reopen an account.' using errcode = '42501'; end if;
  if (p_event = 'closed' and m.closed_on is not null) or (p_event = 'reopened' and m.closed_on is null and m.suspended_on is null and m.status not in ('closed', 'inactive')) then raise exception 'The account is already in that state.' using errcode = 'P0001'; end if;
  if p_event not in ('closed', 'reopened', 'suspended') then raise exception 'Unknown change.'; end if;
  perform set_config('mb.account_state', 'on', true);
  update public.merchants set closed_on = case p_event when 'closed' then p_on when 'reopened' then null else closed_on end, suspended_on = case p_event when 'suspended' then p_on else null end,
         status = case p_event when 'closed' then 'closed' when 'suspended' then 'inactive' else case when live_since is not null then 'active' else 'pending' end end where id = p_merchant;
  insert into public.account_events (merchant_id, event, happened_on, reason) values (p_merchant, p_event, p_on, btrim(p_reason));
  perform set_config('mb.account_state', '', true);
end $$;
-- Published statement activity is evidence too. An amount alone is a residual, not proof of processing.
create or replace function public.sync_milestones() returns int
language plpgsql security definer set search_path = public as $$
declare v int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  insert into public.account_milestones (merchant_id, kind, happened_on, source)
  select l.merchant_id, 'first_residual', min(l.period), 'Statement for ' || to_char(min(l.period), 'Mon YYYY') from public.residual_lines l
   where l.merchant_id is not null and not l.voided and not l.held and l.published_at is not null and l.original_amount <> 0 group by 1 on conflict do nothing;
  perform set_config('mb.account_state', 'on', true);
  with x as (select l.merchant_id id, min(l.period) p from public.residual_lines l where not l.voided and (l.volume > 0 or l.transactions > 0) group by 1),
  u as (update public.merchants m set live_since = greatest(x.p, m.opened_on) from x where x.id = m.id and m.live_since is null returning m.id, m.live_since)
  insert into public.account_events (merchant_id, event, happened_on, reason) select id, 'live', live_since, 'Activity on a processor statement' from u;
  get diagnostics v = row_count;
  update public.merchants set status = 'active' where status = 'pending' and live_since is not null and closed_on is null;
  perform set_config('mb.account_state', '', true);
  return v;
end $$;

-- ---------------------------------------------------------------- lost revenue and follow-ups
create table public.revenue_estimates (
  id bigint generated always as identity primary key, application_id uuid references public.applications(id), merchant_id uuid references public.merchants(id) on delete cascade,
  monthly_amount numeric(14,2) not null check (monthly_amount >= 0), basis text not null check (length(btrim(basis)) >= 5), rate_status text not null check (rate_status in ('approved', 'estimated')), source_date date not null,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(), check (num_nonnulls(application_id, merchant_id) = 1)
);
create index revenue_estimates_app_idx on public.revenue_estimates (application_id);
create index revenue_estimates_merchant_idx on public.revenue_estimates (merchant_id);
create table public.follow_up_rules (kind text primary key, label text not null, enabled boolean not null default true, after_days int not null check (after_days between 0 and 365), due_days int not null check (due_days between 0 and 90), owner_id uuid references public.profiles(id) on delete set null, backup_id uuid references public.profiles(id) on delete set null);
insert into public.follow_up_rules (kind, label, after_days, due_days) values
  ('missing_documents', 'Missing documents', 3, 2), ('stalled_application', 'Stalled application', 5, 2), ('approved_not_live', 'Approved, not live', 10, 2), ('awaiting_settlement', 'Awaiting first settlement', 7, 2), ('awaiting_residual', 'Awaiting first residual', 45, 3),
  ('late_statement', 'Late statement', 0, 1), ('missing_deposit', 'Missing deposit', 10, 2), ('deposit_gap', 'Deposit does not match', 0, 2), ('residual_variance', 'Residual variance', 0, 2), ('feed_incident', 'Shared feed outage', 0, 1),
  ('inactive_merchant', 'Inactive merchant', 0, 3), ('dispute_deadline', 'Dispute deadline', 3, 0), ('unanswered_support', 'Unanswered support message', 1, 0), ('unreturned_terminal', 'Unreturned terminal', 14, 3);
create table public.follow_ups (
  id bigint generated always as identity primary key, issue_key text not null, kind text not null references public.follow_up_rules(kind), title text not null, detail text, since date,
  merchant_id uuid references public.merchants(id) on delete cascade, application_id uuid references public.applications(id), processor_id uuid references public.processors(id), period date,
  projected_monthly numeric(14,2), confirmed_gap numeric(14,2), private boolean not null default false, task_id uuid references public.tasks(id) on delete set null,
  status text not null default 'open' check (status in ('open', 'cleared', 'resolved')), outcome text, recovered_amount numeric(14,2) check (recovered_amount >= 0), href text,
  opened_at timestamptz not null default now(), closed_at timestamptz, closed_by uuid references public.profiles(id) on delete set null
);
create unique index follow_ups_open_idx on public.follow_ups (issue_key) where status = 'open';
create index follow_ups_merchant_idx on public.follow_ups (merchant_id);
create index follow_ups_app_idx on public.follow_ups (application_id);

-- Everything that currently needs someone. A quiet or late feed is one issue; its accounts are left alone until it recovers.
create or replace function public.current_issues() returns table (issue_key text, kind text, title text, detail text, since date, merchant_id uuid, application_id uuid, processor_id uuid, period date, projected numeric, confirmed numeric, private boolean, assignee uuid, href text)
language sql stable security definer set search_path = public as $$
  with t as (select public.eastern_today() d), ru as (select r.kind k, r.after_days n from public.follow_up_rules r where r.enabled),
  late as (select h.processor_id, min(h.processor) nm, string_agg(h.program, ', ') pr, max(h.last_good_at)::date last_ok, bool_or(not public.processor_is_open(h.processor_id)) priv from public.connection_health() h where h.stale
             -- A program that never sent a file is late only once an account has been live long enough to be on one.
             and (h.last_good_at is not null or exists (select 1 from public.merchants m where m.program_id = h.program_id and m.live_since < public.eastern_today() - 45)) group by 1),
  act as (select * from public.activity_review()),
  out as (select l.processor_id from late l union select a.processor_id from act a where a.kind = 'feed_incident'),
  est_app as (select distinct on (e.application_id) e.application_id, e.monthly_amount from public.revenue_estimates e where e.application_id is not null order by 1, e.id desc),
  est_mer as (select distinct on (e.merchant_id) e.merchant_id, e.monthly_amount from public.revenue_estimates e where e.merchant_id is not null order by 1, e.id desc),
  ap as (select a.*, g.processor_id from public.applications a join public.programs g on g.id = a.program_id),
  mer as (select m.*, public.account_state(m) st from public.merchants m where m.merged_into is null),
  dep as (select i.processor_id, i.period, max(i.created_at)::date got from public.residual_imports i where i.voided_at is null group by 1, 2)
  select 'stalled:' || a.id || ':' || a.status, 'stalled_application', a.dba_name || ': application has not moved', a.ref || ', ' || replace(a.status, '_', ' ') || ' since ' || a.status_on, a.status_on, a.merchant_id, a.id, a.processor_id, null::date, x.monthly_amount, null::numeric,
         not public.program_is_public(a.program_id), a.assigned_to, '/applications/' || a.id
    from ap a cross join t join ru on ru.k = 'stalled_application' left join est_app x on x.application_id = a.id where a.status in ('prospect', 'received', 'incomplete', 'pre_submitted', 'submitted', 'underwriting') and a.status_changed_at::date <= t.d - ru.n
  union all
  select 'documents:' || a.id, 'missing_documents', a.dba_name || ': documents missing', (select string_agg(replace(p, '_', ' '), ', ') from unnest(f.proofs) p where not exists (select 1 from public.application_proofs q where q.application_id = a.id and q.kind = p)), a.status_on, null, a.id, a.processor_id, null, null, null, not public.program_is_public(a.program_id), a.assigned_to, '/applications/' || a.id
    from ap a cross join t join ru on ru.k = 'missing_documents' join public.application_templates f on f.id = a.template_id
   where a.status in ('received', 'incomplete', 'pre_submitted') and a.created_at::date <= t.d - ru.n and exists (select 1 from unnest(f.proofs) p where not exists (select 1 from public.application_proofs q where q.application_id = a.id and q.kind = p))
  union all
  select 'notlive:' || a.id, 'approved_not_live', a.dba_name || ': approved, not processing', case when a.merchant_id is null then 'The MID has not been issued.' else 'No transaction or settlement recorded.' end, a.decided_on, a.merchant_id, a.id, a.processor_id, null, coalesce(x.monthly_amount, y.monthly_amount), null,
         not public.program_is_public(a.program_id) or not public.merchant_is_public(a.merchant_id), a.assigned_to, '/applications/' || a.id
    from ap a cross join t join ru on ru.k = 'approved_not_live' left join mer m on m.id = a.merchant_id left join est_app x on x.application_id = a.id left join est_mer y on y.merchant_id = a.merchant_id
   where a.status = 'approved' and (a.merchant_id is null or m.st = 'approved_not_live') and a.decided_on <= t.d - ru.n and a.processor_id not in (select processor_id from out)
  union all
  select 'settle:' || m.id, 'awaiting_settlement', m.dba_name || ': no first settlement yet', 'Live since ' || m.live_since, m.live_since, m.id, null, m.processor_id, null, x.monthly_amount, null, not public.merchant_is_public(m.id), m.assigned_to, '/merchants/' || m.id
    from mer m cross join t join ru on ru.k = 'awaiting_settlement' left join est_mer x on x.merchant_id = m.id
   where m.st = 'live' and m.live_since <= t.d - ru.n and exists (select 1 from public.account_milestones q where q.merchant_id = m.id and q.kind = 'first_transaction') and not exists (select 1 from public.account_milestones q where q.merchant_id = m.id and q.kind in ('first_settlement', 'first_residual')) and m.processor_id not in (select processor_id from out)
  union all
  select 'residual:' || m.id, 'awaiting_residual', m.dba_name || ': no first residual yet', 'Live since ' || m.live_since || '. Missing evidence, not a confirmed shortage.', m.live_since, m.id, null, m.processor_id, null, x.monthly_amount, null, not public.merchant_is_public(m.id), m.assigned_to, '/merchants/' || m.id
    from mer m cross join t join ru on ru.k = 'awaiting_residual' left join est_mer x on x.merchant_id = m.id
   where m.st = 'live' and m.live_since <= t.d - ru.n and not exists (select 1 from public.account_milestones q where q.merchant_id = m.id and q.kind = 'first_residual') and m.processor_id not in (select processor_id from out)
  union all
  select 'late:' || l.processor_id || ':' || coalesce(l.last_ok::text, 'never'), 'late_statement', l.nm || ': statement is late', l.pr || '. Last good file ' || coalesce(l.last_ok::text, 'never') || '.', l.last_ok, null, null, l.processor_id, null, null, null, l.priv, null, '/connections' from late l join ru on ru.k = 'late_statement'
  union all
  select 'incident:' || a.processor_id || ':' || a.period, 'feed_incident', a.processor || ': most accounts went quiet', a.note, a.period, null, null, a.processor_id, a.period, null, null, not public.processor_is_open(a.processor_id), null, '/activity' from act a join ru on ru.k = 'feed_incident' where a.kind = 'feed_incident' and a.processor_id not in (select processor_id from late)
  union all
  select 'inactive:' || a.merchant_id || ':' || a.period, 'inactive_merchant', a.dba_name || ': no activity', a.note, a.period, a.merchant_id, null, a.processor_id, a.period, null, null, not public.merchant_is_public(a.merchant_id), (select assigned_to from public.merchants where id = a.merchant_id), '/merchants/' || a.merchant_id
    from act a join ru on ru.k = 'inactive_merchant' where a.kind = 'inactive' and a.processor_id not in (select processor_id from out)
  union all
  select 'deposit:' || d.processor_id || ':' || d.period, 'missing_deposit', p.name || ': no deposit for ' || to_char(d.period, 'Mon YYYY'), 'The statement arrived on ' || d.got || '.', d.got, null, null, d.processor_id, d.period, null, null, p.visibility <> 'open', null, '/money'
    from dep d join public.processors p on p.id = d.processor_id cross join t join ru on ru.k = 'missing_deposit' where d.got <= t.d - ru.n and d.period >= t.d - interval '6 months' and not exists (select 1 from public.deposits x where x.processor_id = d.processor_id and x.period = d.period)
  union all
  select 'gap:' || d.processor_id || ':' || d.period, 'deposit_gap', p.name || ': deposit does not match ' || to_char(d.period, 'Mon YYYY'), 'Statement ' || s.total || ', received ' || r.got || '.', d.got, null, null, d.processor_id, d.period, null, s.total - r.got, p.visibility <> 'open', null, '/money'
    from dep d join public.processors p on p.id = d.processor_id cross join t join ru on ru.k = 'deposit_gap'
    cross join lateral (select sum(v.current_amount) total from public.residuals_view v where v.processor_id = d.processor_id and v.period = d.period) s
    cross join lateral (select sum(x.amount) got from public.deposits x where x.processor_id = d.processor_id and x.period = d.period) r
   where d.period >= t.d - interval '6 months' and r.got is not null and abs(s.total - r.got) >= 0.01
  union all
  select 'variance:' || e.id, 'residual_variance', coalesce(m.dba_name, 'MID ' || e.mid) || ': confirmed shortage', 'From the statement for ' || to_char(e.period, 'Mon YYYY') || '.', e.created_at::date, e.merchant_id, null, e.processor_id, e.period, null, abs(e.amount), not public.processor_is_open(e.processor_id) or not public.merchant_is_public(e.merchant_id), m.assigned_to, '/exceptions'
    from public.statement_exceptions e left join public.merchants m on m.id = e.merchant_id join ru on ru.k = 'residual_variance' where e.status = 'open' and e.kind = 'fixed_shortfall' and e.amount is not null
  union all
  select 'dispute:' || c.id, 'dispute_deadline', c.ref || ': dispute deadline', 'Due ' || to_char(c.due_at at time zone 'America/New_York', 'Mon DD, HH12:MI AM'), c.created_at::date, c.merchant_id, null, null, null, null, c.dispute_amount, c.private or not public.merchant_is_public(c.merchant_id), c.assigned_to, '/cases/' || c.id
    from public.cases c join ru on ru.k = 'dispute_deadline' where c.kind = 'dispute' and c.status in ('open', 'waiting') and c.due_at < now() + make_interval(days => ru.n)
  union all
  select 'support:' || c.id, 'unanswered_support', c.ref || ': no answer yet', c.subject, c.created_at::date, c.merchant_id, null, null, null, null, null, c.private or not public.merchant_is_public(c.merchant_id), c.assigned_to, '/cases/' || c.id
    from public.cases c join ru on ru.k = 'unanswered_support' where c.kind = 'support' and c.status = 'open' and c.created_at < now() - make_interval(days => ru.n) and not exists (select 1 from public.case_events e where e.case_id = c.id and e.actor_id is not null)
  union all
  select 'terminal:' || x.id, 'unreturned_terminal', m.dba_name || ': terminal ' || x.serial || ' not returned', 'Replaced on ' || x.removed_on, x.removed_on, m.id, null, m.processor_id, null, null, null, not public.merchant_is_public(m.id), m.assigned_to, '/merchants/' || m.id
    from public.terminals x join public.merchants m on m.id = x.merchant_id cross join t join ru on ru.k = 'unreturned_terminal' where x.status = 'replaced' and x.removed_on <= t.d - ru.n
$$;

create or replace function public.run_work_monitors() returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; v_rule public.follow_up_rules; v_set public.ops_settings; v_boss uuid; v_who uuid; v_task uuid; v_fu bigint; v_new int := 0; v_clear int := 0; v_keys text[] := '{}'; k text;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.apply_due_relationships(); perform public.sync_milestones();
  select * into v_set from public.ops_settings where id;
  select id into v_boss from public.profiles where is_designated_owner and active and role = 'owner' limit 1;
  for r in select * from public.current_issues() loop
    v_keys := v_keys || r.issue_key;
    insert into public.follow_ups (issue_key, kind, title, detail, since, merchant_id, application_id, processor_id, period, projected_monthly, confirmed_gap, private, href)
    values (r.issue_key, r.kind, r.title, r.detail, r.since, r.merchant_id, r.application_id, r.processor_id, r.period, r.projected, r.confirmed, r.private, r.href)
    on conflict (issue_key) where status = 'open' do update set detail = excluded.detail, projected_monthly = excluded.projected_monthly, confirmed_gap = excluded.confirmed_gap, private = excluded.private returning id into v_fu;
    continue when (select task_id is not null from public.follow_ups where id = v_fu) or (select opened_at < now() from public.follow_ups where id = v_fu);
    v_new := v_new + 1;
    if r.private then
      -- Private work reaches the designated owner only.
      perform public.raise_alert('issue:' || r.issue_key, 'follow_up', 'warning', 'private', null, r.title, r.detail, r.href); continue;
    end if;
    select * into v_rule from public.follow_up_rules where kind = r.kind;
    v_who := coalesce((select id from public.profiles where id = r.assignee and active and role in ('owner', 'staff')), (select id from public.profiles where id = v_rule.owner_id and active), (select id from public.profiles where id = v_set.case_owner and active), v_boss);
    continue when v_who is null;
    perform set_config('mb.task_internal', 'on', true);
    insert into public.tasks (title, details, assigned_to, backup_to, due_on, original_due_on, merchant_id, protected, assigned_by, work_state)
    values (r.title, r.detail, v_who, nullif(coalesce(v_rule.backup_id, v_set.backup_person), v_who), public.eastern_today() + v_rule.due_days, public.eastern_today() + v_rule.due_days, r.merchant_id, v_who is distinct from v_boss, case when v_who is distinct from v_boss then v_boss end, case when v_who is distinct from v_boss then 'assigned' end) returning id into v_task;
    perform set_config('mb.task_internal', '', true);
    update public.follow_ups set task_id = v_task where id = v_fu;
  end loop;
  for r in select f.id, f.task_id from public.follow_ups f where f.status = 'open' and f.issue_key <> all (v_keys) loop
    update public.follow_ups set status = 'cleared', closed_at = now(), outcome = 'The condition cleared' where id = r.id;
    perform set_config('mb.task_internal', 'on', true);
    update public.tasks set status = 'cancelled' where id = r.task_id and status = 'open' and coalesce(work_state, 'assigned') in ('assigned', 'acknowledged');
    perform set_config('mb.task_internal', '', true);
    v_clear := v_clear + 1;
  end loop;
  update public.alerts set resolved_at = now() where kind = 'follow_up' and resolved_at is null and substr(dedupe_key, 7) <> all (v_keys);
  -- Reminders by the hour, for work that has one.
  for r in select t.* from public.tasks t where t.status = 'open' and t.due_at is not null and t.assigned_to is not null and t.due_at < now() + interval '24 hours' loop
    k := case when r.due_at < now() then 'task-late:' else 'task-soon:' end || r.id || ':' || r.version;
    perform public.raise_alert(k, 'task_reminder', case when r.due_at < now() then 'warning' else 'info' end, 'user', r.assigned_to, case when r.due_at < now() then 'Past its deadline: ' else 'Due soon: ' end || r.title, 'Due ' || to_char(r.due_at at time zone r.due_tz, 'Mon DD, HH12:MI AM'), '/tasks/' || r.id);
    if r.due_at < now() and r.assigned_by is not null then perform public.raise_alert('boss-' || k, 'task_reminder', 'warning', 'user', r.assigned_by, 'Overdue assignment: ' || r.title, public.person_name(r.assigned_to), '/tasks/' || r.id); end if;
  end loop;
  update public.alerts a set resolved_at = now() where a.kind = 'task_reminder' and a.resolved_at is null and not exists (select 1 from public.tasks t where t.status = 'open' and a.href = '/tasks/' || t.id and a.dedupe_key like '%:' || t.version);
  return jsonb_build_object('new', v_new, 'cleared', v_clear, 'open', cardinality(v_keys));
end $$;
create or replace function public.close_follow_up(p_id bigint, p_outcome text, p_recovered numeric default null) returns void
language plpgsql security definer set search_path = public as $$
declare f public.follow_ups; t public.tasks;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into f from public.follow_ups where id = p_id for update;
  if not found or (not public.is_private_owner() and (f.private or not public.merchant_is_public(f.merchant_id))) then raise exception 'Follow-up not found.'; end if;
  if f.status <> 'open' then return; end if;
  select * into t from public.tasks where id = f.task_id;
  if not public.is_owner() then raise exception 'Submit the task; the owner closes the follow-up.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_outcome, ''))) < 3 then raise exception 'Record the outcome.' using errcode = 'P0001'; end if;
  update public.follow_ups set status = 'resolved', outcome = btrim(p_outcome), recovered_amount = p_recovered, closed_at = now(), closed_by = auth.uid() where id = p_id;
end $$;
-- Counts, known projections and how many have no estimate. Never a zero for "unknown".
create or replace function public.opportunity_summary() returns table (kind text, label text, issues bigint, projected numeric, without_estimate bigint, confirmed numeric)
language sql stable set search_path = public as $$
  select f.kind, r.label, count(*), sum(f.projected_monthly), count(*) filter (where f.projected_monthly is null), sum(f.confirmed_gap) from public.follow_ups f join public.follow_up_rules r on r.kind = f.kind where f.status = 'open' group by 1, 2
$$;

-- ---------------------------------------------------------------- morning digest
create or replace function public.digest_for(p_profile uuid, p_private boolean) returns jsonb
language sql stable security definer set search_path = public as $$
  with p as (select role = 'owner' boss from public.profiles where id = p_profile and active and role in ('owner', 'staff')), since as (select now() - interval '24 hours' t)
  select jsonb_build_object(
    'unassigned', (select coalesce(jsonb_agg(jsonb_build_object('title', a.dba_name, 'detail', a.ref || ', ' || replace(a.status, '_', ' '), 'href', '/applications/' || a.id) order by a.created_at), '[]') from public.applications a
                    where a.assigned_to is null and a.status not in ('approved', 'declined', 'withdrawn_before', 'withdrawn_after') and (p_private or (public.program_is_public(a.program_id) and public.entity_is_public(a.legal_entity_id)))),
    'overdue', (select coalesce(jsonb_agg(jsonb_build_object('title', t.title, 'detail', public.person_name(t.assigned_to) || ', due ' || t.due_on, 'href', '/tasks/' || t.id) order by t.due_on), '[]') from public.tasks t
                  where t.status = 'open' and (t.due_at < now() or t.due_on < public.eastern_today()) and (p.boss or p_profile in (t.assigned_to, t.backup_to)) and (p_private or (not t.sanitized and public.merchant_is_public(t.merchant_id) and (t.lead_id is null or public.lead_is_public(t.lead_id))))),
    'stale', (select coalesce(jsonb_agg(jsonb_build_object('title', x.processor || ', ' || x.program, 'detail', 'Last good file ' || coalesce(to_char(x.last_at at time zone 'America/New_York', 'Mon DD YYYY'), 'never'), 'href', '/connections')), '[]') from (
                 select r.name processor, g.name program, (select max(i.created_at) from public.residual_imports i where i.processor_id = r.id and i.voided_at is null) last_at, c.expected_every_days ed from public.programs g join public.processors r on r.id = g.processor_id join public.connection_routes c on c.program_id = g.id
                  where c.live_status = 'live' and (p_private or public.program_is_public(g.id)) and exists (select 1 from public.merchants m where m.program_id = g.id and m.status = 'active')) x where x.last_at is null or x.last_at + make_interval(days => x.ed) < now()),
    'jobs', (select coalesce(jsonb_agg(jsonb_build_object('title', 'Background job "' || h.job || '" ' || case when h.last_error is not null then 'failed' else 'is late' end, 'detail', 'Last success ' || coalesce(to_char(h.last_ok_at at time zone 'America/New_York', 'Mon DD HH24:MI'), 'never'), 'href', '/overview')), '[]') from public.job_heartbeats h where h.last_error is not null or h.last_ok_at is null or h.last_ok_at < now() - case when h.job = 'backup' then interval '26 hours' else interval '2 hours' end),
    'changed', (select coalesce(jsonb_agg(jsonb_build_object('title', q.title, 'detail', q.detail, 'href', q.href) order by q.at desc), '[]') from (
                 select distinct on (z.href) z.* from (
                   select a.dba_name title, 'Application ' || replace(e.to_status, '_', ' ') detail, '/applications/' || a.id href, e.created_at at from public.application_events e join public.applications a on a.id = e.application_id cross join since where e.created_at > since.t and (p_private or (public.program_is_public(a.program_id) and public.entity_is_public(a.legal_entity_id)))
                   union all select m.dba_name, 'Account ' || e.event, '/merchants/' || m.id, e.created_at from public.account_events e join public.merchants m on m.id = e.merchant_id cross join since where e.created_at > since.t and (p_private or public.merchant_is_public(m.id))
                   union all select l.dba_name, 'Lead stage: ' || replace(e.to_stage, '_', ' '), '/leads/' || l.id, e.changed_at from public.lead_stage_events e join public.leads l on l.id = e.lead_id cross join since where e.changed_at > since.t and (p_private or public.lead_is_public(l.id))) z order by z.href, z.at desc) q),
    'as_of', now()) from p
$$;
create or replace function public.morning_digest() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return public.digest_for(auth.uid(), public.is_private_owner());
end $$;

CREATE OR REPLACE FUNCTION public.queue_digests(p_now timestamp with time zone DEFAULT now())
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; v_kind text; v_date date; v_body text; v_n int := 0; v_hits int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  for r in select p.id, p.email, d.*, extract(hour from p_now at time zone d.timezone)::int hr
             from public.reminder_prefs d join public.profiles p on p.id = d.profile_id
            where p.active and p.role in ('owner', 'staff') loop
    v_date := (p_now at time zone r.timezone)::date;
    foreach v_kind in array array['morning', 'evening'] loop
      continue when v_kind = 'morning' and not (r.morning_agenda and r.hr = r.morning_hour);
      continue when v_kind = 'evening' and not (r.end_of_day and r.hr = r.evening_hour);
      insert into public.digest_log (profile_id, kind, for_date) values (r.id, v_kind, v_date) on conflict do nothing;
      get diagnostics v_hits = row_count;
      continue when v_hits = 0;
      -- Private items stay in the CRM: only their number is mentioned.
      if v_kind = 'morning' then
        select concat_ws(E'\n', 'Your agenda for ' || to_char(v_date, 'Mon DD'), '',
          'Meetings:', coalesce((select string_agg('- ' || to_char(m.starts_at at time zone r.timezone, 'HH24:MI') || ' ' || m.title, E'\n' order by m.starts_at)
             from public.meetings m where m.owner_id = r.id and m.status = 'scheduled' and (m.starts_at at time zone r.timezone)::date = v_date and public.merchant_is_public(m.merchant_id)), '- none'), '',
          'Tasks due:', coalesce((select string_agg('- ' || t.title || ' (' || t.due_on || ')', E'\n' order by t.due_on)
             from public.tasks t where t.assigned_to = r.id and t.status = 'open' and t.due_on <= v_date + r.days_ahead and not t.sanitized and public.merchant_is_public(t.merchant_id)), '- none'), '',
          'Open cases: ' || (select count(*) from public.cases c where c.assigned_to = r.id and c.status in ('open', 'waiting')), '',
          'New applications without an owner: ' || jsonb_array_length(d.j -> 'unassigned'),
          'Overdue steps: ' || jsonb_array_length(d.j -> 'overdue'),
          'Late data sources: ' || coalesce((select string_agg((x ->> 'title') || ' (' || (x ->> 'detail') || ')', '; ') from jsonb_array_elements(d.j -> 'stale') x), 'none'),
          'Changed in the last day: ' || jsonb_array_length(d.j -> 'changed'),
          case when jsonb_array_length(d.j -> 'jobs') > 0 then 'Warning: ' || (select string_agg(x ->> 'title', '; ') from jsonb_array_elements(d.j -> 'jobs') x) end) into v_body
          from (select public.digest_for(r.id, false) j) d;
      else
        select concat_ws(E'\n', 'Your day, ' || to_char(v_date, 'Mon DD'), '',
          'Tasks completed: ' || (select count(*) from public.tasks t where t.completed_by = r.id and (t.completed_at at time zone r.timezone)::date = v_date),
          'Meetings held: ' || (select count(*) from public.meetings m where m.owner_id = r.id and m.status = 'held' and (m.starts_at at time zone r.timezone)::date = v_date),
          'Still open and due: ' || (select count(*) from public.tasks t where t.assigned_to = r.id and t.status = 'open' and t.due_on <= v_date),
          'Outcomes to record: ' || (select count(*) from public.meetings m where m.owner_id = r.id and m.starts_at < p_now and (m.status = 'scheduled' or (m.status = 'held' and coalesce(btrim(m.outcome), '') = '')))) into v_body;
      end if;
      insert into public.outbox_messages (to_email, subject, body, kind)
      values (r.email, case v_kind when 'morning' then 'Your agenda for today' else 'Your day in Merchant Bloom' end, v_body, 'digest');
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end $function$;

-- ---------------------------------------------------------------- the general form
insert into public.application_templates (program_id, version, name, note, proofs, fields) values (null, 1, 'General application', 'Used until a program has its own form.', '{bank_proof,id}', $j$[
 {"key":"legal_name","label":"Legal name","section":"Business","type":"text","required":true},
 {"key":"entity_type","label":"Business type","section":"Business","type":"select","required":true,"options":["sole_proprietor","partnership","corporation","llc","nonprofit","government"]},
 {"key":"tax_ref","label":"Tax ID, vault reference","section":"Business","type":"reference","required":true},
 {"key":"industry","label":"What the business sells","section":"Business","type":"text","required":true},
 {"key":"mcc","label":"MCC","section":"Business","type":"text","required":true},
 {"key":"started_on","label":"Business start date","section":"Business","type":"date"},
 {"key":"website","label":"Website","section":"Business","type":"text","may_be_na":true},
 {"key":"legal_street","label":"Legal street","section":"Legal address","type":"text","required":true},
 {"key":"legal_city","label":"Legal city","section":"Legal address","type":"text","required":true},
 {"key":"legal_state","label":"Legal state","section":"Legal address","type":"text","required":true},
 {"key":"legal_postal","label":"Legal ZIP","section":"Legal address","type":"text","required":true},
 {"key":"site_street","label":"Location street","section":"Processing location","type":"text","required":true},
 {"key":"site_city","label":"Location city","section":"Processing location","type":"text","required":true},
 {"key":"site_state","label":"Location state","section":"Processing location","type":"text","required":true},
 {"key":"site_postal","label":"Location ZIP","section":"Processing location","type":"text","required":true},
 {"key":"site_phone","label":"Location phone","section":"Processing location","type":"text"},
 {"key":"site_fax","label":"Fax","section":"Processing location","type":"text","may_be_na":true},
 {"key":"monthly_volume","label":"Monthly volume","section":"Processing","type":"money","required":true},
 {"key":"monthly_count","label":"Transactions a month","section":"Processing","type":"number","required":true},
 {"key":"average_ticket","label":"Average ticket","section":"Processing","type":"money","required":true},
 {"key":"high_ticket","label":"Highest ticket","section":"Processing","type":"money","required":true},
 {"key":"chargeback_pct","label":"Chargebacks, % of volume","section":"Processing","type":"percent"},
 {"key":"entry_swiped","label":"Card present","section":"Card entry","type":"percent","mix":"card_entry","required":true},
 {"key":"entry_keyed","label":"Keyed by staff","section":"Card entry","type":"percent","mix":"card_entry","required":true},
 {"key":"entry_online","label":"Entered online","section":"Card entry","type":"percent","mix":"card_entry","required":true},
 {"key":"channel_store","label":"In store","section":"Sales channel","type":"percent","mix":"sales_channel","required":true},
 {"key":"channel_web","label":"Website","section":"Sales channel","type":"percent","mix":"sales_channel","required":true},
 {"key":"channel_phone","label":"Mail or phone","section":"Sales channel","type":"percent","mix":"sales_channel","required":true},
 {"key":"channel_other","label":"Other","section":"Sales channel","type":"percent","mix":"sales_channel","required":true},
 {"key":"channel_other_text","label":"Describe the other channel","section":"Sales channel","type":"text","needs_when":{"field":"channel_other","above":0}},
 {"key":"third_party","label":"Does a third party store, handle or see card data?","section":"Third parties","type":"yesno","required":true},
 {"key":"third_party_details","label":"Third party and what it can see","section":"Third parties","type":"long","needs_when":{"field":"third_party","is":"yes"}},
 {"key":"equipment","label":"Equipment","section":"Equipment","type":"text","may_be_na":true},
 {"key":"equipment_qty","label":"Number of devices","section":"Equipment","type":"number"}]$j$);

-- ---------------------------------------------------------------- security
do $$
declare t text;
begin
  foreach t in array array['application_templates', 'applications', 'application_versions', 'application_events', 'application_proofs', 'program_rules', 'eligibility_reviews', 'account_milestones', 'account_events', 'revenue_estimates', 'follow_up_rules', 'follow_ups'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
    execute format('grant select on public.%I to authenticated', t);
    if t not in ('application_versions', 'application_events', 'account_events', 'follow_ups') then execute format('create trigger audit_%s after insert or update or delete on public.%I for each row execute function public.write_audit()', t, t); end if;
  end loop;
  foreach t in array array['applications', 'application_versions', 'application_events', 'application_proofs', 'eligibility_reviews', 'program_rules', 'application_templates', 'revenue_estimates'] loop
    execute format('create policy %I on public.%I as restrictive for select to authenticated using ((select public.module_ok(''applications'', ''view'')))', t || '_module_view', t);
  end loop;
end $$;
revoke all on public.application_list from anon, authenticated; grant select on public.application_list to authenticated, service_role;
grant insert on public.program_rules, public.revenue_estimates to authenticated;
grant update (superseded_at) on public.program_rules to authenticated;
grant update (assigned_to, backup_to, next_action, next_action_due, site_id, iso_partner_id) on public.applications to authenticated;
grant update (enabled, after_days, due_days, owner_id, backup_id) on public.follow_up_rules to authenticated;
create policy templates_select on public.application_templates for select to authenticated using ((select public.is_private_owner()) or ((select public.is_staff()) and (program_id is null or public.program_is_public(program_id))));
create policy applications_select on public.applications for select to authenticated using (public.application_visible(id));
create policy applications_update on public.applications for update to authenticated using (public.application_visible(id) and (select public.module_ok('applications', 'edit'))) with check (site_id is null or public.link_visible('site', site_id));
create policy application_versions_select on public.application_versions for select to authenticated using (public.application_visible(application_id));
create policy application_events_select on public.application_events for select to authenticated using (public.application_visible(application_id));
create policy application_proofs_select on public.application_proofs for select to authenticated using (public.application_visible(application_id));
create policy eligibility_select on public.eligibility_reviews for select to authenticated using (public.application_visible(application_id));
create policy program_rules_select on public.program_rules for select to authenticated using ((select public.is_private_owner()) or ((select public.is_staff()) and public.program_is_public(program_id)));
create policy program_rules_insert on public.program_rules for insert to authenticated with check ((select public.is_owner()) and ((select public.is_private_owner()) or public.program_is_public(program_id)));
create policy program_rules_update on public.program_rules for update to authenticated using ((select public.is_owner()) and ((select public.is_private_owner()) or public.program_is_public(program_id)));
create policy milestones_select on public.account_milestones for select to authenticated using (public.staff_can_see_merchant(merchant_id));
create policy account_events_select on public.account_events for select to authenticated using (public.staff_can_see_merchant(merchant_id));
create policy estimates_select on public.revenue_estimates for select to authenticated using ((application_id is not null and public.application_visible(application_id)) or (merchant_id is not null and public.staff_can_see_merchant(merchant_id)));
create policy estimates_insert on public.revenue_estimates for insert to authenticated with check ((select public.is_owner()) and ((application_id is not null and public.application_visible(application_id)) or (merchant_id is not null and public.staff_can_see_merchant(merchant_id))));
create policy rules_select on public.follow_up_rules for select to authenticated using ((select public.is_staff()));
create policy rules_update on public.follow_up_rules for update to authenticated using ((select public.is_owner()));
create policy follow_ups_select on public.follow_ups for select to authenticated using ((select public.is_private_owner()) or ((select public.is_staff()) and not private and public.merchant_is_public(merchant_id) and (application_id is null or public.application_visible(application_id)) and (processor_id is null or public.processor_is_open(processor_id))));
-- Whoever has an application changed under them needs a fresh approval.
create or replace function public.application_edited() returns trigger language plpgsql set search_path = public as $$
begin
  if (new.site_id, new.iso_partner_id) is distinct from (old.site_id, old.iso_partner_id) and new.version = old.version then
    if old.status not in ('draft', 'prospect', 'received', 'incomplete', 'pre_submitted') then raise exception 'A submitted application cannot be edited. Start a resubmission.' using errcode = 'P0001'; end if;
    new.approved_version := null; new.approved_by := null; new.approved_at := null;
  end if;
  new.updated_at := now(); return new;
end $$;
create trigger application_edited before update on public.applications for each row execute function public.application_edited();
create or replace function public.application_signer_changed() returns trigger language plpgsql security definer set search_path = public as $$
declare r public.contact_links := coalesce(new, old);
begin
  if r.link_kind = 'application' then update public.applications set approved_version = null, approved_by = null, approved_at = null where id = r.link_id and approved_version is not null and status in ('draft', 'prospect', 'received', 'incomplete', 'pre_submitted'); end if;
  return null;
end $$;
create trigger application_signer_changed after insert or update on public.contact_links for each row execute function public.application_signer_changed();

do $$
declare f text;
begin
  foreach f in array array['guard_account_state()', 'log_account_status()', 'sync_milestones()', 'current_issues()', 'run_work_monitors()', 'digest_for(uuid, boolean)', 'application_edited()', 'application_signer_changed()', 'queue_digests(timestamptz)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f); execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['eastern_today()', 'has_raw_id(text)', 'account_state(public.merchants)', 'application_visible(uuid)', 'link_visible(text, uuid)', 'pipeline_counts(date, date, uuid, uuid, uuid)', 'conversion_cohort(date, date)', 'create_application(jsonb)', 'save_application(uuid, int, jsonb, text)', 'check_application(uuid)', 'approve_application(uuid, int)',
    'attach_proof(uuid, text, uuid, date)', 'check_eligibility(uuid)', 'review_eligibility(uuid, int, text, text)', 'move_application(uuid, text, date, text, text, text)', 'resubmit_application(uuid)', 'save_application_template(uuid, text, jsonb, text[], boolean, text)', 'use_current_form(uuid)', 'register_account(jsonb)', 'record_milestone(uuid, text, date, text)',
    'set_account_state(uuid, text, date, text)', 'close_follow_up(bigint, text, numeric)', 'opportunity_summary()', 'morning_digest()'] loop
    execute format('revoke execute on function public.%s from public, anon', f); execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
select public.sync_milestones();
