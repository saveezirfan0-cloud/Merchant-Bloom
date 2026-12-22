-- =============================================================================
-- V5.3 Wave 1 — A2 pipeline + tasks, A3 referral view, A4 staged imports.
--
--  * Leads move through dated stages; every change records who, when and why.
--    Hold / decline / withdraw / close need a reason. Conflicting referral
--    claims are resolved by the owner before credit.
--  * Tasks with an assignee and a due date; sanitized tasks let the owner
--    release work on a selective provider without revealing it.
--  * Imports keep the original file, the mapping version, row count and control
--    total. Lines with a stable source ID are matched by that ID; a changed
--    amount is STAGED as a correction proposal (nothing moves until the owner
--    approves). Files without IDs are reconciled by grouped counts, so two
--    identical legitimate rows both survive, and an ambiguous change is held
--    for an explicit replace / add / reject decision.
--  * Unknown accounts, missing assignments and zero splits are held in the
--    exception queue instead of flowing into income or partner statements.
--  * A changed file header never posts: it is held until the owner approves a
--    new mapping version.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Exception queue (A4/A5)
-- ---------------------------------------------------------------------------
create table if not exists public.statement_exceptions (
  id               bigint generated always as identity primary key,
  processor_id     uuid references public.processors(id),
  period           date,
  import_id        uuid references public.residual_imports(id),
  residual_line_id uuid references public.residual_lines(id),
  merchant_id      uuid references public.merchants(id),
  mid              text,
  kind             text not null check (kind in ('unknown_account', 'ambiguous_account', 'missing_assignment', 'zero_split',
                                                 'missing_row', 'ambiguous_change', 'missing_expected_mid', 'layout_change')),
  amount           numeric(14,2),
  details          jsonb not null default '{}'::jsonb,
  status           text not null default 'open' check (status in ('open', 'resolved', 'rejected')),
  resolution       text,
  note             text,
  created_at       timestamptz not null default now(),
  resolved_by      uuid references public.profiles(id),
  resolved_at      timestamptz
);
create index if not exists statement_exceptions_open_idx on public.statement_exceptions (processor_id, period) where status = 'open';
create index if not exists statement_exceptions_line_idx on public.statement_exceptions (residual_line_id);
create index if not exists statement_exceptions_merchant_idx on public.statement_exceptions (merchant_id);
create index if not exists statement_exceptions_import_idx on public.statement_exceptions (import_id);
create index if not exists statement_exceptions_resolved_by_idx on public.statement_exceptions (resolved_by);
create unique index if not exists statement_exceptions_one_open_per_line
  on public.statement_exceptions (residual_line_id, kind) where status = 'open' and residual_line_id is not null;

-- ---------------------------------------------------------------------------
-- Versioned import layouts (A4/A6 "keep the version of each mapping")
-- ---------------------------------------------------------------------------
create table if not exists public.import_layouts (
  id           uuid primary key default gen_random_uuid(),
  processor_id uuid not null references public.processors(id),
  version      integer not null,
  headers      text[] not null,
  mapping      jsonb not null default '{}'::jsonb,
  amount_unit  text not null default 'dollars' check (amount_unit in ('dollars', 'cents')),
  active       boolean not null default true,
  note         text,
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now(),
  unique (processor_id, version)
);
create unique index if not exists import_layouts_one_active on public.import_layouts (processor_id) where active;
create index if not exists import_layouts_created_by_idx on public.import_layouts (created_by);

alter table public.residual_imports drop constraint if exists residual_imports_layout_fk;
alter table public.residual_imports add constraint residual_imports_layout_fk foreign key (layout_id) references public.import_layouts(id);
create index if not exists residual_imports_layout_idx on public.residual_imports (layout_id);

alter table public.correction_requests add column if not exists import_id uuid references public.residual_imports(id);
create index if not exists correction_requests_import_idx on public.correction_requests (import_id);

-- ---------------------------------------------------------------------------
-- Leads, stages, referral claims (A2)
-- ---------------------------------------------------------------------------
create table if not exists public.leads (
  id                  uuid primary key default gen_random_uuid(),
  dba_name            text not null check (length(btrim(dba_name)) > 0),
  legal_name          text,
  owner_name          text,
  contact_name        text,
  contact_email       text,
  contact_phone       text,
  source              text,
  processor_id        uuid references public.processors(id),
  iso_partner_id      uuid references public.iso_partners(id),
  referral_partner_id uuid references public.referral_partners(id),
  assigned_to         uuid references public.profiles(id),
  stage               text not null default 'lead' check (stage in (
                        'lead', 'qualified', 'documents_pending', 'submitted', 'approved', 'installed',
                        'first_settled_sale', 'first_matched_residual', 'on_hold', 'declined', 'withdrawn', 'closed')),
  stage_changed_at    timestamptz not null default now(),
  next_action         text,
  next_action_due     date,
  documents_due       text,
  last_contact_at     date,
  merchant_id         uuid references public.merchants(id),
  notes               text,
  created_by          uuid references public.profiles(id),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
create index if not exists leads_stage_idx on public.leads (stage);
create index if not exists leads_assigned_idx on public.leads (assigned_to);
create index if not exists leads_referral_idx on public.leads (referral_partner_id);
create index if not exists leads_iso_idx on public.leads (iso_partner_id);
create index if not exists leads_processor_idx on public.leads (processor_id);
create index if not exists leads_merchant_idx on public.leads (merchant_id);
create index if not exists leads_created_by_idx on public.leads (created_by);

create table if not exists public.lead_stage_events (
  id         bigint generated always as identity primary key,
  lead_id    uuid not null references public.leads(id),
  from_stage text,
  to_stage   text not null,
  reason     text,
  changed_by uuid references public.profiles(id),
  changed_at timestamptz not null default now()
);
create index if not exists lead_stage_events_lead_idx on public.lead_stage_events (lead_id, id);
create index if not exists lead_stage_events_changed_by_idx on public.lead_stage_events (changed_by);

create table if not exists public.referral_claims (
  id                  bigint generated always as identity primary key,
  lead_id             uuid not null references public.leads(id),
  referral_partner_id uuid not null references public.referral_partners(id),
  note                text,
  status              text not null default 'pending' check (status in ('pending', 'accepted', 'rejected')),
  created_by          uuid references public.profiles(id),
  created_at          timestamptz not null default now(),
  decided_by          uuid references public.profiles(id),
  decided_at          timestamptz,
  decision_note       text,
  unique (lead_id, referral_partner_id)
);
create index if not exists referral_claims_partner_idx on public.referral_claims (referral_partner_id);
create index if not exists referral_claims_created_by_idx on public.referral_claims (created_by);
create index if not exists referral_claims_decided_by_idx on public.referral_claims (decided_by);

create or replace function public.lead_is_public(p_lead_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select public.processor_is_open(l.processor_id) and public.merchant_is_public(l.merchant_id)
                     from public.leads l where l.id = p_lead_id), false)
$$;

-- Stage and referral credit change only through the functions below.
create or replace function public.guard_lead()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.stage := 'lead';
    new.stage_changed_at := now();
    new.created_by := auth.uid();
    new.created_at := now();
    new.referral_partner_id := null; -- credit follows an accepted claim
    new.merchant_id := null;
    if new.processor_id is not null and not public.processor_is_open(new.processor_id)
       and not (public.is_private_owner() or public.is_backend()) then
      raise exception 'Unknown processor.' using errcode = 'P0001';
    end if;
    return new;
  end if;
  if coalesce(current_setting('mb.lead_internal', true), '') <> 'on' and not public.is_backend() then
    if new.stage is distinct from old.stage or new.stage_changed_at is distinct from old.stage_changed_at then
      raise exception 'Use "Move stage" so the change is recorded with a reason.' using errcode = 'P0001';
    end if;
    if new.referral_partner_id is distinct from old.referral_partner_id then
      raise exception 'Referral credit follows an accepted claim.' using errcode = 'P0001';
    end if;
    if new.merchant_id is distinct from old.merchant_id then
      raise exception 'Convert the lead to link it to an account.' using errcode = 'P0001';
    end if;
  end if;
  if (new.created_by, new.created_at) is distinct from (old.created_by, old.created_at) then
    raise exception 'Creation details cannot change.' using errcode = 'P0001';
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists guard_lead on public.leads;
create trigger guard_lead before insert or update on public.leads
  for each row execute function public.guard_lead();

create or replace function public.lead_created()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.lead_stage_events (lead_id, from_stage, to_stage, reason, changed_by)
  values (new.id, null, 'lead', 'Created', auth.uid());
  return null;
end $$;
drop trigger if exists lead_created on public.leads;
create trigger lead_created after insert on public.leads
  for each row execute function public.lead_created();

create or replace function public.move_lead_stage(p_lead_id uuid, p_stage text, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_lead public.leads;
begin
  if not public.is_staff() then
    raise exception 'Only staff can move leads.' using errcode = '42501';
  end if;
  select * into v_lead from public.leads where id = p_lead_id for update;
  if not found or not (public.is_private_owner() or public.lead_is_public(p_lead_id)) then
    raise exception 'Lead not found.';
  end if;
  if p_stage = v_lead.stage then
    raise exception 'The lead is already at that stage.' using errcode = 'P0001';
  end if;
  if p_stage in ('on_hold', 'declined', 'withdrawn', 'closed') and length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'A reason is required to put a lead on hold, decline, withdraw or close it.' using errcode = 'P0001';
  end if;
  if p_stage in ('first_settled_sale', 'first_matched_residual') and v_lead.merchant_id is null then
    raise exception 'Convert the lead to an account before recording settlement or residuals.' using errcode = 'P0001';
  end if;
  perform set_config('mb.lead_internal', 'on', true);
  update public.leads set stage = p_stage, stage_changed_at = now() where id = p_lead_id;
  perform set_config('mb.lead_internal', '', true);
  insert into public.lead_stage_events (lead_id, from_stage, to_stage, reason, changed_by)
  values (p_lead_id, v_lead.stage, p_stage, nullif(btrim(coalesce(p_reason, '')), ''), auth.uid());
end $$;

create or replace function public.add_referral_claim(p_lead_id uuid, p_referral_partner_id uuid, p_note text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.is_staff() then
    raise exception 'Only staff can record referral claims.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.leads where id = p_lead_id)
     or not (public.is_private_owner() or public.lead_is_public(p_lead_id)) then
    raise exception 'Lead not found.';
  end if;
  insert into public.referral_claims (lead_id, referral_partner_id, note, created_by)
  values (p_lead_id, p_referral_partner_id, nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.decide_referral_claim(p_claim_id bigint, p_accept boolean, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_claim public.referral_claims;
begin
  if not public.is_owner() then
    raise exception 'Only the owner resolves referral claims.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Give a reason for the decision.' using errcode = 'P0001';
  end if;
  select * into v_claim from public.referral_claims where id = p_claim_id for update;
  if not found or not (public.is_private_owner() or public.lead_is_public(v_claim.lead_id)) then
    raise exception 'Claim not found.';
  end if;
  if v_claim.status <> 'pending' then
    raise exception 'This claim was already %.', v_claim.status using errcode = 'P0001';
  end if;
  update public.referral_claims set status = case when p_accept then 'accepted' else 'rejected' end,
         decided_by = auth.uid(), decided_at = now(), decision_note = btrim(p_note)
   where id = p_claim_id;
  if p_accept then
    update public.referral_claims set status = 'rejected', decided_by = auth.uid(), decided_at = now(),
           decision_note = 'Another claim was accepted: ' || btrim(p_note)
     where lead_id = v_claim.lead_id and id <> p_claim_id and status = 'pending';
    perform set_config('mb.lead_internal', 'on', true);
    update public.leads set referral_partner_id = v_claim.referral_partner_id where id = v_claim.lead_id;
    update public.merchants set referral_partner_id = v_claim.referral_partner_id
     where id = (select merchant_id from public.leads where id = v_claim.lead_id);
    perform set_config('mb.lead_internal', '', true);
  end if;
end $$;

-- Lead -> account. Staff cannot set splits here; the owner approves those separately.
create or replace function public.convert_lead(p_lead_id uuid, p_processor text, p_mid text, p_location text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_lead public.leads;
  v_mid  uuid;
begin
  if not public.is_staff() then
    raise exception 'Only staff can convert leads.' using errcode = '42501';
  end if;
  select * into v_lead from public.leads where id = p_lead_id for update;
  if not found or not (public.is_private_owner() or public.lead_is_public(p_lead_id)) then
    raise exception 'Lead not found.';
  end if;
  if v_lead.merchant_id is not null then
    raise exception 'This lead is already linked to an account.' using errcode = 'P0001';
  end if;
  if nullif(btrim(coalesce(p_mid, '')), '') is null then
    raise exception 'Enter the MID issued by the processor.' using errcode = 'P0001';
  end if;
  insert into public.merchants (mid, dba_name, legal_name, processor, status, iso_partner_id, contact_name,
                                contact_email, contact_phone, location_name, referral_partner_id, assigned_to, source)
  values (btrim(p_mid), v_lead.dba_name, v_lead.legal_name, p_processor, 'pending', v_lead.iso_partner_id,
          v_lead.contact_name, v_lead.contact_email, v_lead.contact_phone, nullif(btrim(coalesce(p_location, '')), ''),
          v_lead.referral_partner_id, v_lead.assigned_to, v_lead.source)
  returning id into v_mid;
  if v_lead.contact_name is not null then
    insert into public.merchant_contacts (merchant_id, role, full_name, email, phone)
    values (v_mid, 'primary', v_lead.contact_name, v_lead.contact_email, v_lead.contact_phone);
  end if;
  perform set_config('mb.lead_internal', 'on', true);
  update public.leads set merchant_id = v_mid where id = p_lead_id;
  perform set_config('mb.lead_internal', '', true);
  return v_mid;
exception when unique_violation then
  raise exception 'That MID already exists on this program.' using errcode = 'P0001';
end $$;

-- What a referral partner may see: its own introductions and their status. No
-- merchant file, no processor, no amounts other than approved compensation.
create or replace function public.my_referrals()
returns table (ref text, dba_name text, stage text, stage_changed_at timestamptz, introduced_on date, claim_status text)
language sql stable security definer set search_path = public as $$
  select 'R-' || upper(substr(md5(l.id::text), 1, 8)), l.dba_name, l.stage, l.stage_changed_at, l.created_at::date, c.status
    from public.referral_claims c
    join public.leads l on l.id = c.lead_id
   where c.referral_partner_id = public.my_referral_partner_id()
   order by l.created_at desc
$$;

-- ---------------------------------------------------------------------------
-- Tasks
-- ---------------------------------------------------------------------------
create table if not exists public.tasks (
  id           uuid primary key default gen_random_uuid(),
  title        text not null check (length(btrim(title)) > 0),
  details      text,
  assigned_to  uuid references public.profiles(id),
  backup_to    uuid references public.profiles(id),
  due_on       date,
  status       text not null default 'open' check (status in ('open', 'done', 'cancelled')),
  lead_id      uuid references public.leads(id),
  merchant_id  uuid references public.merchants(id),
  -- Sanitized release on a selective provider: neutral reference only, never a link.
  sanitized    boolean not null default false,
  program_id   uuid references public.programs(id),
  neutral_ref  text,
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now(),
  completed_by uuid references public.profiles(id),
  completed_at timestamptz,
  updated_at   timestamptz not null default now(),
  constraint sanitized_tasks_have_no_links check (not sanitized or (lead_id is null and merchant_id is null and program_id is not null))
);
create index if not exists tasks_assigned_idx on public.tasks (assigned_to, status, due_on);
create index if not exists tasks_backup_idx on public.tasks (backup_to);
create index if not exists tasks_lead_idx on public.tasks (lead_id);
create index if not exists tasks_merchant_idx on public.tasks (merchant_id);
create index if not exists tasks_program_idx on public.tasks (program_id);
create index if not exists tasks_created_by_idx on public.tasks (created_by);
create index if not exists tasks_completed_by_idx on public.tasks (completed_by);

create or replace function public.stamp_task()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.created_at := now();
    if new.sanitized then
      new.neutral_ref := 'T-' || upper(substr(md5(gen_random_uuid()::text), 1, 8));
    end if;
  else
    if (new.created_by, new.created_at, new.sanitized, new.program_id, new.lead_id, new.merchant_id)
       is distinct from (old.created_by, old.created_at, old.sanitized, old.program_id, old.lead_id, old.merchant_id)
       and not public.is_private_owner() then
      raise exception 'Only the title, assignee, due date and status of a task can change.' using errcode = 'P0001';
    end if;
  end if;
  if new.status = 'done' and (tg_op = 'INSERT' or old.status <> 'done') then
    new.completed_by := auth.uid();
    new.completed_at := now();
  elsif new.status <> 'done' then
    new.completed_by := null;
    new.completed_at := null;
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists stamp_task on public.tasks;
create trigger stamp_task before insert or update on public.tasks
  for each row execute function public.stamp_task();

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------
alter table public.statement_exceptions enable row level security;
alter table public.import_layouts       enable row level security;
alter table public.leads                enable row level security;
alter table public.lead_stage_events    enable row level security;
alter table public.referral_claims      enable row level security;
alter table public.tasks                enable row level security;

drop policy if exists statement_exceptions_select on public.statement_exceptions;
create policy statement_exceptions_select on public.statement_exceptions for select to authenticated
  using (public.is_private_owner()
         or (public.is_staff() and public.processor_is_open(processor_id) and public.merchant_is_public(merchant_id)));

drop policy if exists import_layouts_select on public.import_layouts;
create policy import_layouts_select on public.import_layouts for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id)));

drop policy if exists leads_select on public.leads;
create policy leads_select on public.leads for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id) and public.merchant_is_public(merchant_id)));
drop policy if exists leads_insert on public.leads;
create policy leads_insert on public.leads for insert to authenticated with check (public.is_staff());
drop policy if exists leads_update on public.leads;
create policy leads_update on public.leads for update to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id) and public.merchant_is_public(merchant_id)))
  with check (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id)));

drop policy if exists lead_stage_events_select on public.lead_stage_events;
create policy lead_stage_events_select on public.lead_stage_events for select to authenticated
  using (exists (select 1 from public.leads l where l.id = lead_id));
drop policy if exists referral_claims_select on public.referral_claims;
create policy referral_claims_select on public.referral_claims for select to authenticated
  using (public.is_staff() and exists (select 1 from public.leads l where l.id = lead_id));

drop policy if exists tasks_select on public.tasks;
create policy tasks_select on public.tasks for select to authenticated
  using (public.is_private_owner()
         or (public.is_staff() and not sanitized and public.merchant_is_public(merchant_id)
             and (lead_id is null or public.lead_is_public(lead_id)))
         or (sanitized and (assigned_to = (select auth.uid()) or backup_to = (select auth.uid()))
             and public.has_program_grant(program_id)));
drop policy if exists tasks_insert on public.tasks;
create policy tasks_insert on public.tasks for insert to authenticated
  with check (public.is_private_owner()
              or (public.is_staff() and not sanitized and public.merchant_is_public(merchant_id)
                  and (lead_id is null or public.lead_is_public(lead_id))));
drop policy if exists tasks_update on public.tasks;
create policy tasks_update on public.tasks for update to authenticated
  using (public.is_private_owner()
         or (public.is_staff() and not sanitized and public.merchant_is_public(merchant_id)
             and (lead_id is null or public.lead_is_public(lead_id)))
         or (sanitized and (assigned_to = (select auth.uid()) or backup_to = (select auth.uid()))
             and public.has_program_grant(program_id)))
  with check (public.is_private_owner()
              or (public.is_staff() and not sanitized)
              or (sanitized and public.has_program_grant(program_id)));

-- ---------------------------------------------------------------------------
-- Statement import engine
-- ---------------------------------------------------------------------------
create or replace function public.split_for_merchant(p_merchant public.merchants)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(p_merchant.split_pct_override, p.default_split_pct, 0)
    from (select 1) x left join public.iso_partners p on p.id = p_merchant.iso_partner_id
$$;

-- Inserts one statement line and opens any hold it needs. Internal only.
create or replace function public.post_statement_line(
  p_import public.residual_imports, p_merchant_id uuid, p_mid text, p_dba text, p_line_type text,
  p_amount numeric, p_volume numeric, p_txns integer, p_source_id text, p_row integer,
  p_unknown_kind text default 'unknown_account')
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_m     public.merchants;
  v_split numeric(5,2) := 0;
  v_hold  text;
  v_id    uuid;
begin
  if p_merchant_id is not null then
    select * into v_m from public.merchants where id = p_merchant_id;
    v_split := public.split_for_merchant(v_m);
    if v_m.iso_partner_id is null and not v_m.house_approved then
      v_hold := 'missing_assignment';
    elsif v_m.iso_partner_id is not null and v_split = 0 then
      v_hold := 'zero_split';
    end if;
  else
    v_hold := p_unknown_kind;
  end if;

  insert into public.residual_lines (import_id, merchant_id, mid, dba_name, iso_partner_id, split_pct, processor,
                                     processor_id, program_id, period, line_type, volume, transactions,
                                     original_amount, source_row, source_line_id, held, published_at)
  values (p_import.id, p_merchant_id, p_mid, coalesce(v_m.dba_name, p_dba, p_mid), v_m.iso_partner_id, v_split,
          p_import.processor, p_import.processor_id, v_m.program_id, p_import.period, p_line_type, p_volume, p_txns,
          p_amount, p_row, p_source_id, v_hold is not null,
          case when v_hold is null and public.is_backend() then now() end)
  returning id into v_id;

  if v_hold is not null then
    insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
    values (p_import.processor_id, p_import.period, p_import.id, v_id, p_merchant_id, p_mid, v_hold, p_amount,
            jsonb_build_object('row', p_row, 'source_line_id', p_source_id, 'dba_name', coalesce(v_m.dba_name, p_dba)));
  end if;
  return v_id;
end $$;

create or replace function public.import_statement(
  p_file_name   text,
  p_file_sha256 text,
  p_processor   text,
  p_period      date,
  p_rows        jsonb,
  p_meta        jsonb default '{}'::jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_proc      public.processors;
  v_import    public.residual_imports;
  v_existing  public.residual_imports;
  v_layout    public.import_layouts;
  v_headers   text[];
  v_period    date := date_trunc('month', p_period)::date;
  v_row       jsonb;
  r           record;
  b           record;
  v_line      record;
  v_current   numeric(14,2);
  v_mid       text;
  v_type      text;
  v_amount    numeric(14,2);
  v_volume    numeric(14,2);
  v_txns      integer;
  v_sid       text;
  v_mcount    int;
  v_merchant  uuid;
  v_matched   uuid[];
  v_hit       uuid;
  v_new       jsonb;
  v_missing   uuid[];
  v_total     int := 0;
  v_inserted  int := 0;
  v_dupes     int := 0;
  v_errors    int := 0;
  v_revisions int := 0;
  v_ambiguous int := 0;
  v_missing_n int := 0;
  v_expected  int := 0;
  v_sum       numeric(14,2) := 0;
  v_control   numeric(14,2) := 0;
  v_held      int := 0;
  v_held_amt  numeric(14,2) := 0;
  v_issues    jsonb := '[]'::jsonb;
begin
  if not (public.is_staff() or public.is_backend()) then
    raise exception 'Only staff can import residuals.' using errcode = '42501';
  end if;
  if nullif(btrim(p_processor), '') is null then
    raise exception 'Processor is required.';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception 'Rows must be a JSON array.';
  end if;
  if jsonb_array_length(p_rows) > 20000 then
    raise exception 'Too many rows in one file (max 20,000). Split the file.' using errcode = 'P0001';
  end if;

  select * into v_proc from public.processors where lower(btrim(name)) = lower(btrim(p_processor));
  if not found then
    if public.is_backend() then
      insert into public.processors (name, visibility) values (btrim(p_processor), 'open') returning * into v_proc;
    else
      raise exception 'Unknown processor "%". The owner registers new processors first.', btrim(p_processor)
        using errcode = 'P0001';
    end if;
  end if;
  if v_proc.visibility <> 'open' and not (public.is_private_owner() or public.is_backend()) then
    raise exception 'Unknown processor "%". The owner registers new processors first.', btrim(p_processor)
      using errcode = 'P0001';
  end if;

  -- One import per processor + month at a time.
  perform pg_advisory_xact_lock(hashtext('mb-import:' || v_proc.id::text || ':' || v_period::text));

  if public.is_period_locked(v_period) then
    raise exception '% is closed. Ask the owner to reopen the month before importing.', to_char(v_period, 'Mon YYYY')
      using errcode = 'P0001';
  end if;

  select * into v_existing from public.residual_imports
   where file_sha256 = lower(p_file_sha256) and voided_at is null;
  if found then
    return jsonb_build_object(
      'status', 'duplicate_file',
      'import_id', v_existing.id,
      'file_name', v_existing.file_name,
      'imported_at', v_existing.created_at,
      'message', 'This exact file was already imported. Nothing was changed.');
  end if;

  -- Layout: a changed header never posts silently.
  if jsonb_typeof(p_meta -> 'headers') = 'array' then
    select array_agg(h order by h) into v_headers
      from (select distinct lower(btrim(x)) h from jsonb_array_elements_text(p_meta -> 'headers') x) s;
    select * into v_layout from public.import_layouts where processor_id = v_proc.id and active;
    if found and v_layout.headers is distinct from v_headers then
      insert into public.statement_exceptions (processor_id, period, kind, details)
      values (v_proc.id, v_period, 'layout_change',
              jsonb_build_object('file_name', p_file_name, 'headers', to_jsonb(v_headers),
                                 'expected', to_jsonb(v_layout.headers), 'layout_version', v_layout.version,
                                 'mapping', p_meta -> 'mapping', 'amount_unit', p_meta ->> 'amount_unit'));
      return jsonb_build_object(
        'status', 'layout_changed',
        'layout_version', v_layout.version,
        'expected_headers', to_jsonb(v_layout.headers),
        'found_headers', to_jsonb(v_headers),
        'message', 'The file layout changed since mapping version ' || v_layout.version ||
                   '. Nothing was imported. The owner must approve the new layout first.');
    elsif not found then
      insert into public.import_layouts (processor_id, version, headers, mapping, amount_unit, created_by, note)
      values (v_proc.id, 1, v_headers, coalesce(p_meta -> 'mapping', '{}'::jsonb),
              coalesce(nullif(p_meta ->> 'amount_unit', ''), 'dollars'), auth.uid(), 'First file for this processor')
      returning * into v_layout;
    end if;
  end if;

  insert into public.residual_imports (file_name, file_sha256, processor, processor_id, period, imported_by,
                                       layout_id, layout_version, headers)
  values (p_file_name, lower(p_file_sha256), v_proc.name, v_proc.id, v_period, auth.uid(),
          v_layout.id, v_layout.version, v_headers)
  returning * into v_import;
  if p_meta ? 'original' then
    insert into public.residual_import_files (import_id, content) values (v_import.id, p_meta ->> 'original');
  end if;

  -- 1) Parse + resolve every row once.
  if to_regclass('pg_temp.mb_rows') is not null then
    drop table pg_temp.mb_rows;
  end if;
  create temp table mb_rows (
    row_no int, mid text, dba text, line_type text, amount numeric(14,2), volume numeric(14,2), txns int,
    source_id text, merchant_id uuid, match_count int, bucket text
  ) on commit drop;

  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_total := v_total + 1;
    v_mid  := nullif(btrim(v_row ->> 'mid'), '');
    v_type := left(lower(coalesce(nullif(btrim(regexp_replace(v_row ->> 'line_type', '\s+', ' ', 'g')), ''), 'residual')), 60);
    v_sid  := nullif(btrim(v_row ->> 'source_line_id'), '');
    begin
      v_amount := (v_row ->> 'amount')::numeric(14,2);
      v_volume := nullif(v_row ->> 'volume', '')::numeric(14,2);
      v_txns   := nullif(v_row ->> 'transactions', '')::numeric::integer;
    exception when others then
      v_amount := null;
    end;

    if v_mid is null or v_amount is null then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'error',
                     'message', case when v_mid is null then 'Missing MID' else 'Invalid residual amount' end);
      continue;
    end if;
    if v_sid is not null and exists (select 1 from pg_temp.mb_rows where source_id = v_sid) then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'error',
                     'message', format('Line ID %s appears twice in this file', v_sid));
      continue;
    end if;

    select count(*), (array_agg(id))[1] into v_mcount, v_merchant
      from public.merchants where processor_id = v_proc.id and mid = v_mid and merged_into is null;
    v_control := v_control + v_amount;
    insert into pg_temp.mb_rows values ((v_row ->> 'row')::int, v_mid,
      coalesce(nullif(btrim(v_row ->> 'dba_name'), ''), v_mid), v_type, v_amount, v_volume, v_txns, v_sid,
      case when v_mcount = 1 then v_merchant end, v_mcount,
      coalesce(case when v_mcount = 1 then v_merchant::text end, 'mid:' || v_mid) || '|' || v_type);
  end loop;

  -- 2) Rows with a stable source ID: matched by ID, never by amount or order.
  for r in select * from pg_temp.mb_rows where source_id is not null order by row_no loop
    select l.id, l.mid, l.original_amount into v_line
      from public.residual_lines l
     where l.processor_id = v_proc.id and l.period = v_period and l.source_line_id = r.source_id and not l.voided;
    if not found then
      perform public.post_statement_line(v_import, r.merchant_id, r.mid, r.dba, r.line_type, r.amount, r.volume, r.txns,
                                         r.source_id, r.row_no,
                                         case when r.match_count > 1 then 'ambiguous_account' else 'unknown_account' end);
      v_inserted := v_inserted + 1;
      v_sum := v_sum + r.amount;
      continue;
    end if;
    if v_line.mid <> r.mid then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'error',
                     'message', format('Line ID %s already belongs to MID %s', r.source_id, v_line.mid));
      continue;
    end if;
    select coalesce((select corrected_amount from public.residual_corrections
                      where residual_line_id = v_line.id order by id desc limit 1), v_line.original_amount)
      into v_current;
    if v_current = r.amount then
      v_dupes := v_dupes + 1;
      v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'duplicate',
                     'message', format('Line %s already imported — unchanged', r.source_id));
    elsif exists (select 1 from public.correction_requests where residual_line_id = v_line.id and status = 'pending') then
      v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'revision_pending',
                     'message', format('Line %s changed again; a revision is already waiting for approval', r.source_id));
    else
      insert into public.correction_requests (residual_line_id, amount_at_request, proposed_amount, reason, requested_by, import_id)
      values (v_line.id, v_current, r.amount,
              format('Revised in %s, line %s: %s → %s', p_file_name, r.source_id, v_current, r.amount),
              auth.uid(), v_import.id);
      v_revisions := v_revisions + 1;
      v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'revision',
                     'message', format('Line %s changed %s → %s: staged for owner approval, balances unchanged',
                                       r.source_id, v_current, r.amount));
    end if;
  end loop;

  -- 3) Rows without IDs: reconcile grouped counts per account + line type.
  for b in select distinct bucket, merchant_id, mid, line_type, match_count from pg_temp.mb_rows where source_id is null loop
    v_matched := '{}';
    v_new := '[]'::jsonb;
    for r in select * from pg_temp.mb_rows where source_id is null and bucket = b.bucket order by row_no loop
      select x.id into v_hit from (
        select l.id, l.original_amount,
               coalesce((select corrected_amount from public.residual_corrections c
                          where c.residual_line_id = l.id order by c.id desc limit 1), l.original_amount) cur
          from public.residual_lines l
         where l.processor_id = v_proc.id and l.period = v_period and l.source_line_id is null and not l.voided
           and l.line_type = b.line_type
           and ((b.merchant_id is not null and l.merchant_id = b.merchant_id)
                or (b.merchant_id is null and l.merchant_id is null and l.mid = b.mid))
           and not (l.id = any (v_matched))) x
       where x.cur = r.amount or x.original_amount = r.amount
       order by (x.cur = r.amount) desc, x.id
       limit 1;
      if v_hit is not null then
        v_matched := v_matched || v_hit;
        v_dupes := v_dupes + 1;
        v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'duplicate',
                       'message', format('Already imported for %s / %s%s — skipped', v_proc.name, to_char(v_period, 'Mon YYYY'),
                                         case when r.line_type <> 'residual' then ' / ' || r.line_type else '' end));
        v_hit := null;
      else
        v_new := v_new || to_jsonb(r);
      end if;
    end loop;

    select coalesce(array_agg(l.id order by l.id), '{}') into v_missing
      from public.residual_lines l
     where l.processor_id = v_proc.id and l.period = v_period and l.source_line_id is null and not l.voided
       and l.line_type = b.line_type
       and ((b.merchant_id is not null and l.merchant_id = b.merchant_id)
            or (b.merchant_id is null and l.merchant_id is null and l.mid = b.mid))
       and not (l.id = any (v_matched));

    if jsonb_array_length(v_new) > 0 and cardinality(v_missing) > 0 then
      -- A changed amount next to a missing row: never infer a replacement.
      for v_row in select * from jsonb_array_elements(v_new) loop
        insert into public.statement_exceptions (processor_id, period, import_id, merchant_id, mid, kind, amount, details)
        values (v_proc.id, v_period, v_import.id, b.merchant_id, b.mid, 'ambiguous_change', (v_row ->> 'amount')::numeric,
                v_row || jsonb_build_object('candidates', to_jsonb(v_missing)));
        v_ambiguous := v_ambiguous + 1;
        v_issues := v_issues || jsonb_build_object('row', v_row -> 'row_no', 'mid', b.mid, 'type', 'held',
                       'message', format('%s does not match an existing line: decide replace, add or reject', v_row ->> 'amount'));
      end loop;
    else
      for v_row in select * from jsonb_array_elements(v_new) loop
        perform public.post_statement_line(v_import, b.merchant_id, b.mid, v_row ->> 'dba', b.line_type,
                                           (v_row ->> 'amount')::numeric, (v_row ->> 'volume')::numeric,
                                           (v_row ->> 'txns')::int, null, (v_row ->> 'row_no')::int,
                                           case when b.match_count > 1 then 'ambiguous_account' else 'unknown_account' end);
        v_inserted := v_inserted + 1;
        v_sum := v_sum + (v_row ->> 'amount')::numeric;
      end loop;
    end if;

    if cardinality(v_missing) > 0 then
      insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
      select v_proc.id, v_period, v_import.id, l.id, l.merchant_id, l.mid, 'missing_row', l.original_amount,
             jsonb_build_object('file_name', p_file_name, 'line_type', l.line_type)
        from public.residual_lines l where l.id = any (v_missing)
      on conflict (residual_line_id, kind) where status = 'open' and residual_line_id is not null do nothing;
      v_missing_n := v_missing_n + cardinality(v_missing);
    end if;
  end loop;

  -- 4) Expected accounts that are absent from the file.
  if coalesce((p_meta ->> 'partial')::boolean, false) is false then
    insert into public.statement_exceptions (processor_id, period, import_id, merchant_id, mid, kind, details)
    select v_proc.id, v_period, v_import.id, m.id, m.mid, 'missing_expected_mid',
           jsonb_build_object('file_name', p_file_name, 'dba_name', m.dba_name)
      from public.merchants m
     where m.processor_id = v_proc.id and m.status = 'active' and m.merged_into is null
       and (m.effective_from is null or m.effective_from <= (v_period + interval '1 month - 1 day')::date)
       and (m.effective_to is null or m.effective_to >= v_period)
       and not exists (select 1 from public.residual_lines l where l.merchant_id = m.id and l.period = v_period and not l.voided)
       and not exists (select 1 from pg_temp.mb_rows x where x.merchant_id = m.id)
       and not exists (select 1 from public.statement_exceptions e where e.merchant_id = m.id and e.period = v_period
                         and e.kind = 'missing_expected_mid' and e.status = 'open');
    get diagnostics v_expected = row_count;
  end if;

  select count(*), coalesce(sum(original_amount), 0) into v_held, v_held_amt
    from public.residual_lines where import_id = v_import.id and held;

  update public.residual_imports
     set total_rows = v_total, inserted_rows = v_inserted, duplicate_rows = v_dupes, error_rows = v_errors,
         new_merchants = 0, inserted_amount = v_sum, issues = v_issues, control_total = v_control,
         held_rows = v_held, held_amount = v_held_amt, revision_rows = v_revisions
   where id = v_import.id;

  return jsonb_build_object(
    'status', 'ok',
    'import_id', v_import.id,
    'total_rows', v_total,
    'inserted', v_inserted,
    'duplicates', v_dupes,
    'errors', v_errors,
    'new_merchants', 0,
    'inserted_amount', v_sum,
    'control_total', v_control,
    'held', v_held,
    'held_amount', v_held_amt,
    'revisions', v_revisions,
    'ambiguous', v_ambiguous,
    'missing_rows', v_missing_n,
    'missing_expected', v_expected,
    'layout_version', v_layout.version);
end $$;

-- The original entry point keeps working (seed, scripts, older clients).
create or replace function public.import_residuals(
  p_file_name text, p_file_sha256 text, p_processor text, p_period date, p_rows jsonb)
returns jsonb language sql security definer set search_path = public as $$
  select public.import_statement(p_file_name, p_file_sha256, p_processor, p_period, p_rows, '{}'::jsonb)
$$;

-- Owner approves a new mapping version after a header change.
create or replace function public.approve_layout(p_processor_id uuid, p_headers text[], p_mapping jsonb,
                                                 p_amount_unit text, p_note text)
returns integer language plpgsql security definer set search_path = public as $$
declare
  v_version int;
  v_headers text[];
begin
  if not public.is_owner() or not (public.is_private_owner() or public.processor_is_open(p_processor_id)) then
    raise exception 'Only the owner can approve a file layout.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Record why the new layout is correct.' using errcode = 'P0001';
  end if;
  select array_agg(h order by h) into v_headers from (select distinct lower(btrim(x)) h from unnest(p_headers) x) s;
  select coalesce(max(version), 0) + 1 into v_version from public.import_layouts where processor_id = p_processor_id;
  update public.import_layouts set active = false where processor_id = p_processor_id and active;
  insert into public.import_layouts (processor_id, version, headers, mapping, amount_unit, created_by, note)
  values (p_processor_id, v_version, v_headers, coalesce(p_mapping, '{}'::jsonb), coalesce(p_amount_unit, 'dollars'),
          auth.uid(), btrim(p_note));
  update public.statement_exceptions set status = 'resolved', resolution = 'layout_approved', note = btrim(p_note),
         resolved_by = auth.uid(), resolved_at = now()
   where processor_id = p_processor_id and kind = 'layout_change' and status = 'open'
     and details -> 'headers' = to_jsonb(v_headers);
  return v_version;
end $$;

-- Owner decides an ambiguous changed row: replace one candidate, add as new, or reject.
create or replace function public.decide_ambiguous_row(p_exception_id bigint, p_decision text, p_line_id uuid, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_ex     public.statement_exceptions;
  v_import public.residual_imports;
  v_line   uuid;
begin
  if not public.is_owner() then
    raise exception 'Only the owner decides held rows.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Record a reason for the decision.' using errcode = 'P0001';
  end if;
  select * into v_ex from public.statement_exceptions where id = p_exception_id for update;
  if not found or not (public.is_private_owner()
                       or (public.processor_is_open(v_ex.processor_id) and public.merchant_is_public(v_ex.merchant_id))) then
    raise exception 'Exception not found.';
  end if;
  if v_ex.kind <> 'ambiguous_change' or v_ex.status <> 'open' then
    raise exception 'This item is not an open ambiguous change.' using errcode = 'P0001';
  end if;
  if public.is_period_locked(v_ex.period) then
    raise exception '% is closed.', to_char(v_ex.period, 'Mon YYYY') using errcode = 'P0001';
  end if;

  if p_decision = 'replace' then
    if p_line_id is null or not (v_ex.details -> 'candidates' ? p_line_id::text) then
      raise exception 'Choose one of the existing lines this row replaces.' using errcode = 'P0001';
    end if;
    insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
    values (p_line_id, 0, v_ex.amount, 'Replacement approved: ' || btrim(p_note));
    update public.statement_exceptions set status = 'resolved', resolution = 'replaced', note = btrim(p_note),
           resolved_by = auth.uid(), resolved_at = now()
     where residual_line_id = p_line_id and kind = 'missing_row' and status = 'open';
    v_line := p_line_id;
  elsif p_decision = 'add' then
    select * into v_import from public.residual_imports where id = v_ex.import_id;
    v_line := public.post_statement_line(v_import, v_ex.merchant_id, v_ex.mid, v_ex.details ->> 'dba', v_ex.details ->> 'line_type',
                                         v_ex.amount, (v_ex.details ->> 'volume')::numeric, (v_ex.details ->> 'txns')::int,
                                         null, (v_ex.details ->> 'row_no')::int);
  elsif p_decision <> 'reject' then
    raise exception 'Decision must be replace, add or reject.' using errcode = 'P0001';
  end if;

  update public.statement_exceptions
     set status = case when p_decision = 'reject' then 'rejected' else 'resolved' end,
         resolution = p_decision, note = btrim(p_note), resolved_by = auth.uid(), resolved_at = now(),
         residual_line_id = coalesce(residual_line_id, case when p_decision = 'add' then v_line end)
   where id = p_exception_id;
  return jsonb_build_object('status', p_decision, 'line_id', v_line);
end $$;

-- Account file (00): processor + MID as text, location, partner, split, house approval. Owner only (sets splits).
create or replace function public.import_accounts(p_rows jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_row     jsonb;
  v_proc    public.processors;
  v_partner uuid;
  v_mid     text;
  v_split   numeric;
  v_id      uuid;
  v_created int := 0;
  v_updated int := 0;
  v_errors  jsonb := '[]'::jsonb;
begin
  if not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner imports account files (they set partner splits).' using errcode = '42501';
  end if;
  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_mid := nullif(btrim(v_row ->> 'mid'), '');
    select * into v_proc from public.processors where lower(btrim(name)) = lower(btrim(v_row ->> 'processor'));
    if v_mid is null or v_proc.id is null
       or (v_proc.visibility <> 'open' and not (public.is_private_owner() or public.is_backend())) then
      v_errors := v_errors || jsonb_build_object('row', v_row -> 'row', 'message',
                    case when v_mid is null then 'Missing MID' else 'Unknown processor — register it first' end);
      continue;
    end if;
    v_partner := null;
    if nullif(btrim(v_row ->> 'partner'), '') is not null then
      select id into v_partner from public.iso_partners where code = upper(btrim(v_row ->> 'partner'));
      if v_partner is null then
        v_errors := v_errors || jsonb_build_object('row', v_row -> 'row', 'message', 'Unknown partner ' || (v_row ->> 'partner'));
        continue;
      end if;
    end if;
    v_split := nullif(btrim(v_row ->> 'split_pct'), '')::numeric;
    select id into v_id from public.merchants where processor_id = v_proc.id and mid = v_mid and merged_into is null limit 1;
    if v_id is null then
      insert into public.merchants (mid, dba_name, processor_id, location_name, iso_partner_id, split_pct_override,
                                    house_approved, status)
      values (v_mid, coalesce(nullif(btrim(v_row ->> 'dba_name'), ''), v_proc.name || ' ' || v_mid || coalesce(' ' || nullif(btrim(v_row ->> 'location'), ''), '')),
              v_proc.id, nullif(btrim(v_row ->> 'location'), ''), v_partner, v_split,
              lower(coalesce(v_row ->> 'house_approved', '')) in ('yes', 'y', 'true', '1'), 'active');
      v_created := v_created + 1;
    else
      update public.merchants set iso_partner_id = v_partner, split_pct_override = v_split,
             location_name = coalesce(nullif(btrim(v_row ->> 'location'), ''), location_name),
             house_approved = lower(coalesce(v_row ->> 'house_approved', '')) in ('yes', 'y', 'true', '1')
       where id = v_id;
      v_updated := v_updated + 1;
    end if;
  end loop;
  return jsonb_build_object('created', v_created, 'updated', v_updated, 'errors', v_errors);
end $$;

-- ---------------------------------------------------------------------------
-- Report view: registry name (follows renames), source ID, hold + publication
-- ---------------------------------------------------------------------------
create or replace view public.residuals_view with (security_invoker = true) as
select
  l.id, l.import_id, l.merchant_id, l.mid, l.dba_name,
  l.iso_partner_id, p.name as iso_partner_name, p.code as iso_partner_code,
  coalesce(pr.name, l.processor) as processor, l.period, l.volume, l.transactions, l.split_pct,
  l.original_amount,
  coalesce(lc.corrected_amount, l.original_amount)                                       as current_amount,
  coalesce(lc.correction_count, 0)::int                                                  as correction_count,
  lc.last_corrected_at,
  round(coalesce(lc.corrected_amount, l.original_amount) * l.split_pct / 100, 2)         as iso_payout,
  case when public.is_staff() then
    coalesce(lc.corrected_amount, l.original_amount)
      - round(coalesce(lc.corrected_amount, l.original_amount) * l.split_pct / 100, 2)
  end                                                                                    as house_net,
  l.created_at,
  l.source_row,
  l.line_type,
  l.processor_id,
  l.program_id,
  l.source_line_id,
  l.held,
  l.published_at
from public.residual_lines l
left join public.iso_partners p on p.id = l.iso_partner_id
left join public.processors pr on pr.id = l.processor_id
left join lateral (
  select c.corrected_amount, c.created_at as last_corrected_at,
         (select count(*) from public.residual_corrections c2 where c2.residual_line_id = l.id) as correction_count
    from public.residual_corrections c
   where c.residual_line_id = l.id
   order by c.id desc
   limit 1
) lc on true
where not l.voided;


-- Unresolved dollars stay out of company and partner totals.
create or replace view public.period_summary with (security_invoker = true) as
select period,
       iso_partner_id,
       iso_partner_name,
       count(*)::int                  as merchant_count,
       sum(coalesce(volume, 0))       as volume,
       sum(original_amount)           as original_total,
       sum(current_amount)            as current_total,
       sum(iso_payout)                as iso_payout_total,
       sum(house_net)                 as house_net_total,
       sum(correction_count)::int     as correction_count
  from public.residuals_view
 where not held
 group by period, iso_partner_id, iso_partner_name;

-- ---------------------------------------------------------------------------
-- Exception resolution (owner) and publication
-- ---------------------------------------------------------------------------
-- Re-reads the account behind a held line; returns the hold that still applies (or null).
create or replace function public.recheck_line(p_line_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_line  public.residual_lines;
  v_m     public.merchants;
  v_split numeric(5,2);
  v_hold  text;
begin
  select * into v_line from public.residual_lines where id = p_line_id for update;
  if v_line.merchant_id is null then
    return 'unknown_account';
  end if;
  select * into v_m from public.merchants where id = v_line.merchant_id;
  v_split := public.split_for_merchant(v_m);
  if v_m.iso_partner_id is null and not v_m.house_approved then
    v_hold := 'missing_assignment';
  elsif v_m.iso_partner_id is not null and v_split = 0 then
    v_hold := 'zero_split';
  end if;
  if v_line.held and v_line.published_at is null then
    update public.residual_lines
       set iso_partner_id = v_m.iso_partner_id,
           split_pct = case when v_m.iso_partner_id is null then 0 else v_split end,
           program_id = coalesce(program_id, v_m.program_id),
           dba_name = dba_name
     where id = p_line_id;
  end if;
  return v_hold;
end $$;

create or replace function public.resolve_exception(p_exception_id bigint, p_action text, p_note text,
                                                    p_merchant_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_ex   public.statement_exceptions;
  v_line public.residual_lines;
  v_m    public.merchants;
  v_hold text;
begin
  if not public.is_owner() then
    raise exception 'Only the owner resolves exceptions.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Record a reason for the decision.' using errcode = 'P0001';
  end if;
  select * into v_ex from public.statement_exceptions where id = p_exception_id for update;
  if not found or not (public.is_private_owner()
                       or (public.processor_is_open(v_ex.processor_id) and public.merchant_is_public(v_ex.merchant_id))) then
    raise exception 'Exception not found.';
  end if;
  if v_ex.status <> 'open' then
    raise exception 'This exception was already %.', v_ex.status using errcode = 'P0001';
  end if;
  if v_ex.kind = 'ambiguous_change' then
    raise exception 'Decide replace, add or reject for this row.' using errcode = 'P0001';
  end if;
  if v_ex.period is not null and public.is_period_locked(v_ex.period) and p_action not in ('acknowledge', 'exclude') then
    raise exception '% is closed.', to_char(v_ex.period, 'Mon YYYY') using errcode = 'P0001';
  end if;
  if v_ex.residual_line_id is not null then
    select * into v_line from public.residual_lines where id = v_ex.residual_line_id;
  end if;

  if p_action = 'link' then
    -- Unknown or ambiguous account -> the owner names the account.
    if v_ex.kind not in ('unknown_account', 'ambiguous_account') then
      raise exception 'Only an unknown account can be linked.' using errcode = 'P0001';
    end if;
    select * into v_m from public.merchants where id = p_merchant_id;
    if not found or v_m.processor_id is distinct from v_line.processor_id
       or not (public.is_private_owner() or public.merchant_is_public(v_m.id)) then
      raise exception 'Choose an account on the same processor.' using errcode = 'P0001';
    end if;
    update public.residual_lines set merchant_id = v_m.id, program_id = v_m.program_id where id = v_line.id;
    v_hold := public.recheck_line(v_line.id);
    update public.statement_exceptions set merchant_id = v_m.id where id = p_exception_id;
  elsif p_action = 'recheck' then
    -- The owner fixed the assignment or split on the account; release if it now passes.
    if v_ex.kind not in ('missing_assignment', 'zero_split') then
      raise exception 'Recheck applies to assignment and split holds.' using errcode = 'P0001';
    end if;
    v_hold := public.recheck_line(v_line.id);
    if v_hold is not null then
      raise exception 'The account still has a % problem. Fix the account first.', replace(v_hold, '_', ' ')
        using errcode = 'P0001';
    end if;
  elsif p_action = 'house' then
    -- Owner accepts the line as house income (no partner share) for this line only.
    if v_ex.kind not in ('missing_assignment', 'zero_split') then
      raise exception 'Only assignment and split holds can be accepted as house.' using errcode = 'P0001';
    end if;
    update public.residual_lines set split_pct = 0 where id = v_line.id;
    v_hold := null;
  elsif p_action = 'exclude' then
    -- Stays out of income and statements for good.
    update public.statement_exceptions set status = 'rejected', resolution = 'excluded', note = btrim(p_note),
           resolved_by = auth.uid(), resolved_at = now() where id = p_exception_id;
    return jsonb_build_object('status', 'excluded');
  elsif p_action = 'acknowledge' then
    if v_ex.kind not in ('missing_row', 'missing_expected_mid', 'layout_change') then
      raise exception 'This exception needs a decision, not an acknowledgement.' using errcode = 'P0001';
    end if;
  else
    raise exception 'Unknown action %.', p_action using errcode = 'P0001';
  end if;

  update public.statement_exceptions set status = 'resolved', resolution = p_action, note = btrim(p_note),
         resolved_by = auth.uid(), resolved_at = now() where id = p_exception_id;

  if v_line.id is not null and p_action in ('link', 'recheck', 'house') then
    if v_hold is null then
      update public.residual_lines set held = false where id = v_line.id;
    else
      insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
      values (v_line.processor_id, v_line.period, v_line.import_id, v_line.id, v_line.merchant_id, v_line.mid, v_hold,
              v_line.original_amount, jsonb_build_object('after', p_action));
    end if;
  end if;
  return jsonb_build_object('status', 'resolved', 'still_held', v_hold);
end $$;

-- What blocks publication of a processor-month.
create or replace function public.period_blockers(p_processor_id uuid, p_period date)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'open_exceptions', (select count(*) from public.statement_exceptions e
                         where e.processor_id = p_processor_id and e.period = date_trunc('month', p_period)::date
                           and e.status = 'open'),
    'unresolved_amount', (select coalesce(sum(amount), 0) from public.statement_exceptions e
                           where e.processor_id = p_processor_id and e.period = date_trunc('month', p_period)::date
                             and e.status = 'open'
                             and e.kind in ('unknown_account', 'ambiguous_account', 'missing_assignment', 'zero_split', 'ambiguous_change')),
    'pending_revisions', (select count(*) from public.correction_requests r join public.residual_lines l on l.id = r.residual_line_id
                           where l.processor_id = p_processor_id and l.period = date_trunc('month', p_period)::date
                             and r.status = 'pending'),
    'unpublished_lines', (select count(*) from public.residual_lines l
                           where l.processor_id = p_processor_id and l.period = date_trunc('month', p_period)::date
                             and not l.voided and not l.held and l.published_at is null))
  where public.is_private_owner() or (public.is_staff() and public.processor_is_open(p_processor_id))
$$;

-- Partners see a month only after the owner publishes it with nothing open.
create or replace function public.publish_period(p_processor_id uuid, p_period date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_b jsonb;
  v_n int;
begin
  if not public.is_owner() or not (public.is_private_owner() or public.processor_is_open(p_processor_id)) then
    raise exception 'Only the owner publishes statements.' using errcode = '42501';
  end if;
  v_b := public.period_blockers(p_processor_id, p_period);
  if (v_b ->> 'open_exceptions')::int > 0 or (v_b ->> 'pending_revisions')::int > 0 then
    raise exception 'Review the % open exception(s) and % pending revision(s) before publishing.',
      v_b ->> 'open_exceptions', v_b ->> 'pending_revisions' using errcode = 'P0001';
  end if;
  update public.residual_lines set published_at = now()
   where processor_id = p_processor_id and period = date_trunc('month', p_period)::date
     and not voided and not held and published_at is null;
  get diagnostics v_n = row_count;
  return jsonb_build_object('published', v_n);
end $$;

-- ---------------------------------------------------------------------------
-- Audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['statement_exceptions', 'import_layouts', 'leads', 'lead_stage_events', 'referral_claims', 'tasks'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I
                    for each row execute function public.write_audit()', t);
  end loop;
end $$;

revoke all on public.statement_exceptions, public.import_layouts, public.leads, public.lead_stage_events,
  public.referral_claims, public.tasks from anon, authenticated;
grant select on public.statement_exceptions, public.import_layouts, public.lead_stage_events, public.referral_claims to authenticated;
grant select, insert, update on public.leads, public.tasks to authenticated;
grant all on public.statement_exceptions, public.import_layouts, public.leads, public.lead_stage_events,
  public.referral_claims, public.tasks to service_role;
grant select on public.residuals_view, public.period_summary to authenticated, service_role;

revoke execute on function public.guard_lead(), public.lead_created(), public.stamp_task(), public.recheck_line(uuid),
  public.post_statement_line(public.residual_imports, uuid, text, text, text, numeric, numeric, integer, text, integer, text),
  public.split_for_merchant(public.merchants)
  from public, anon, authenticated;
revoke execute on function public.lead_is_public(uuid), public.move_lead_stage(uuid, text, text),
  public.add_referral_claim(uuid, uuid, text), public.decide_referral_claim(bigint, boolean, text),
  public.convert_lead(uuid, text, text, text), public.my_referrals(),
  public.import_statement(text, text, text, date, jsonb, jsonb), public.import_residuals(text, text, text, date, jsonb),
  public.approve_layout(uuid, text[], jsonb, text, text), public.decide_ambiguous_row(bigint, text, uuid, text),
  public.import_accounts(jsonb), public.resolve_exception(bigint, text, text, uuid),
  public.period_blockers(uuid, date), public.publish_period(uuid, date)
  from public, anon;
grant execute on function public.lead_is_public(uuid), public.move_lead_stage(uuid, text, text),
  public.add_referral_claim(uuid, uuid, text), public.decide_referral_claim(bigint, boolean, text),
  public.convert_lead(uuid, text, text, text), public.my_referrals(),
  public.import_statement(text, text, text, date, jsonb, jsonb), public.import_residuals(text, text, text, date, jsonb),
  public.approve_layout(uuid, text[], jsonb, text, text), public.decide_ambiguous_row(bigint, text, uuid, text),
  public.import_accounts(jsonb), public.resolve_exception(bigint, text, text, uuid),
  public.period_blockers(uuid, date), public.publish_period(uuid, date)
  to authenticated, service_role;
