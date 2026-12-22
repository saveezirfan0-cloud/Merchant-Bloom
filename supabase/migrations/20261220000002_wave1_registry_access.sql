-- =============================================================================
-- V5.3 Wave 1 — A1 directory/registry, A3 access model.
--
--  * Processors and programs get immutable IDs. Only the designated owner (with
--    two-factor) can see, rename or open a private ("locked"/"selective")
--    processor. New processors and programs start owner-only.
--  * One MID is unique per program, not globally: Beta 001 is unrelated to
--    Alpha 001.
--  * Restricted merchants and private programs are invisible to everyone but the
--    designated owner: lists, search, totals, exports, audit and API.
--  * Owner-only "My Comments" with version history.
--  * Contacts by role, owners/legal entities, terminal history.
--  * Referral partners: read-only role that sees only its own introductions.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Designated owner (the only identity that can discover private records)
-- ---------------------------------------------------------------------------
alter table public.profiles add column if not exists is_designated_owner boolean not null default false;
create unique index if not exists profiles_one_designated_owner on public.profiles ((true)) where is_designated_owner;

create or replace function public.is_designated_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select is_designated_owner from public.profiles
                    where id = auth.uid() and active and role = 'owner'), false)
     and public.mfa_satisfied()
$$;

-- Private records need the designated owner AND a two-factor session, always.
create or replace function public.is_private_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_designated_owner() and coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
$$;

-- Nobody promotes themselves: designation, role and partner links change only
-- through the owner's Users page (role/partner) or the backend (designation).
create or replace function public.guard_profile_changes()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.is_backend() then
    return new;
  end if;
  if new.is_designated_owner is distinct from old.is_designated_owner then
    raise exception 'The designated owner can only be changed by the account administrator (recovery procedure).'
      using errcode = '42501';
  end if;
  if new.id = auth.uid() and (new.role is distinct from old.role or new.active is distinct from old.active) then
    raise exception 'You cannot change your own role or access.' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists guard_profile_changes on public.profiles;
create trigger guard_profile_changes before update on public.profiles
  for each row execute function public.guard_profile_changes();

-- ---------------------------------------------------------------------------
-- Referral partners + role
-- ---------------------------------------------------------------------------
create table if not exists public.referral_partners (
  id            uuid primary key default gen_random_uuid(),
  name          text not null unique,
  code          text not null unique check (code ~ '^[A-Z0-9_]{1,20}$'),
  contact_name  text,
  contact_email text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

alter table public.profiles add column if not exists referral_partner_id uuid references public.referral_partners(id);
create index if not exists profiles_referral_partner_idx on public.profiles (referral_partner_id);
alter table public.profiles drop constraint if exists only_iso_users_have_partner;
alter table public.profiles add constraint only_iso_users_have_partner check (role = 'iso' or iso_partner_id is null);
alter table public.profiles drop constraint if exists referral_users_need_partner;
alter table public.profiles add constraint referral_users_need_partner
  check ((coalesce(role::text, '') = 'referral') = (referral_partner_id is not null));

-- ISO partner codes may be a single character (test data uses partners "A" and "B").
alter table public.iso_partners drop constraint if exists iso_partners_code_check;
alter table public.iso_partners add constraint iso_partners_code_check check (code ~ '^[A-Z0-9_]{1,20}$');

create or replace function public.my_referral_partner_id()
returns uuid language sql stable security definer set search_path = public as $$
  select referral_partner_id from public.profiles
   where id = auth.uid() and active and role = 'referral' and public.iso_mfa_satisfied()
$$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_role     public.app_role;
  v_partner  uuid;
  v_referral uuid;
begin
  begin
    v_role := nullif(new.raw_app_meta_data ->> 'role', '')::public.app_role;
  exception when invalid_text_representation then
    v_role := null;
  end;

  if v_role = 'iso' then
    select id into v_partner from public.iso_partners
     where code = upper(new.raw_app_meta_data ->> 'iso_partner_code');
    if v_partner is null then v_role := null; end if;
  elsif v_role::text = 'referral' then
    select id into v_referral from public.referral_partners
     where code = upper(new.raw_app_meta_data ->> 'referral_partner_code');
    if v_referral is null then v_role := null; end if;
  end if;

  insert into public.profiles (id, email, full_name, role, iso_partner_id, referral_partner_id)
  values (new.id, coalesce(new.email, ''),
          coalesce(new.raw_app_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'full_name'),
          v_role, v_partner, v_referral)
  on conflict (id) do nothing;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- Processor / program registry
-- ---------------------------------------------------------------------------
create table if not exists public.processors (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  -- open: staff see it. selective: hidden; the owner may release sanitized tasks
  -- to named staff. locked: owner only, overrides every grant.
  visibility  text not null default 'locked' check (visibility in ('open', 'selective', 'locked')),
  created_at  timestamptz not null default now(),
  created_by  uuid,
  updated_at  timestamptz not null default now()
);
create unique index if not exists processors_name_unique on public.processors (lower(btrim(name)));

create table if not exists public.programs (
  id           uuid primary key default gen_random_uuid(),
  processor_id uuid not null references public.processors(id),
  name         text not null,
  -- e.g. standard, low risk, medium risk, ACH, restricted. Free text: new industries need no code.
  category     text not null default 'standard',
  owner_only   boolean not null default true,
  is_default   boolean not null default false,
  -- Neutral reference used when sanitized work is released (no provider clue).
  neutral_ref  text not null default ('PRG-' || upper(substr(md5(gen_random_uuid()::text), 1, 6))),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create unique index if not exists programs_name_unique on public.programs (processor_id, lower(btrim(name)));
create unique index if not exists programs_one_default on public.programs (processor_id) where is_default;
create index if not exists programs_processor_idx on public.programs (processor_id);

create table if not exists public.processor_name_history (
  id           bigint generated always as identity primary key,
  processor_id uuid not null references public.processors(id),
  old_name     text not null,
  new_name     text not null,
  changed_by   uuid,
  changed_at   timestamptz not null default now()
);
create index if not exists processor_name_history_proc_idx on public.processor_name_history (processor_id);

create table if not exists public.program_grants (
  id          bigint generated always as identity primary key,
  program_id  uuid not null references public.programs(id),
  profile_id  uuid not null references public.profiles(id),
  granted_by  uuid,
  granted_at  timestamptz not null default now(),
  revoked_by  uuid,
  revoked_at  timestamptz
);
create unique index if not exists program_grants_one_active on public.program_grants (program_id, profile_id) where revoked_at is null;
create index if not exists program_grants_profile_idx on public.program_grants (profile_id);

-- Backfill: every processor name already in use becomes an OPEN processor with a
-- default standard program (these are the existing, non-private demo processors).
insert into public.processors (name, visibility)
select distinct btrim(processor), 'open' from (
  select processor from public.merchants where processor is not null and btrim(processor) <> ''
  union select processor from public.residual_lines
  union select processor from public.residual_imports) s
on conflict do nothing;
insert into public.programs (processor_id, name, category, owner_only, is_default)
select id, 'Standard', 'standard', false, true from public.processors p
 where not exists (select 1 from public.programs g where g.processor_id = p.id and g.is_default);

-- ---------------------------------------------------------------------------
-- Merchants: program-scoped MID, location, directory fields, restriction
-- ---------------------------------------------------------------------------
create table if not exists public.legal_entities (
  id          uuid primary key default gen_random_uuid(),
  legal_name  text not null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create table if not exists public.business_owners (
  id              uuid primary key default gen_random_uuid(),
  legal_entity_id uuid not null references public.legal_entities(id) on delete cascade,
  full_name       text not null,
  ownership_pct   numeric(5,2) check (ownership_pct between 0 and 100),
  email           text,
  phone           text,
  created_at      timestamptz not null default now()
);
create index if not exists business_owners_entity_idx on public.business_owners (legal_entity_id);

alter table public.merchants add column if not exists processor_id     uuid references public.processors(id);
alter table public.merchants add column if not exists program_id       uuid references public.programs(id);
alter table public.merchants add column if not exists legal_entity_id  uuid references public.legal_entities(id);
alter table public.merchants add column if not exists location_name    text;
alter table public.merchants add column if not exists effective_from   date;
alter table public.merchants add column if not exists effective_to     date;
alter table public.merchants add column if not exists restricted       boolean not null default false;
alter table public.merchants add column if not exists house_approved   boolean not null default false;
alter table public.merchants add column if not exists referral_partner_id uuid references public.referral_partners(id);
alter table public.merchants add column if not exists assigned_to      uuid references public.profiles(id);
alter table public.merchants add column if not exists source           text;
alter table public.merchants add column if not exists documents_due    text;
alter table public.merchants add column if not exists last_contact_at  date;
alter table public.merchants add column if not exists next_action      text;
alter table public.merchants add column if not exists next_action_due  date;
alter table public.merchants add column if not exists merged_into      uuid references public.merchants(id);
alter table public.merchants drop constraint if exists merchants_effective_dates;
alter table public.merchants add constraint merchants_effective_dates check (effective_to is null or effective_from is null or effective_to >= effective_from);

update public.merchants m set processor_id = p.id
  from public.processors p where m.processor_id is null and lower(btrim(m.processor)) = lower(btrim(p.name));
update public.merchants m set program_id = g.id
  from public.programs g where m.program_id is null and g.processor_id = m.processor_id and g.is_default;

alter table public.merchants drop constraint if exists merchants_mid_key;
create unique index if not exists merchants_program_mid_unique on public.merchants (program_id, mid);
create index if not exists merchants_processor_mid_idx on public.merchants (processor_id, mid);
create index if not exists merchants_program_idx on public.merchants (program_id);
create index if not exists merchants_legal_entity_idx on public.merchants (legal_entity_id);
create index if not exists merchants_referral_idx on public.merchants (referral_partner_id);
create index if not exists merchants_assigned_idx on public.merchants (assigned_to);
create index if not exists merchants_merged_idx on public.merchants (merged_into);

-- Processor text <-> registry. Staff may only use open processors; the program
-- defaults to the processor's default program; the stored name follows renames.
create or replace function public.resolve_merchant_program()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_proc public.processors;
begin
  -- A processor rename only rewrites the display name on its accounts.
  if tg_op = 'UPDATE' and coalesce(current_setting('mb.processor_sync', true), '') = 'on' then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.processor is distinct from old.processor
     and new.program_id is not distinct from old.program_id and new.processor_id is not distinct from old.processor_id then
    new.program_id := null;
    new.processor_id := null;
  end if;
  if new.program_id is not null then
    select p.* into v_proc from public.programs g join public.processors p on p.id = g.processor_id where g.id = new.program_id;
  elsif new.processor_id is not null then
    select * into v_proc from public.processors where id = new.processor_id;
  elsif nullif(btrim(new.processor), '') is not null then
    select * into v_proc from public.processors where lower(btrim(name)) = lower(btrim(new.processor));
    if not found and public.is_backend() then
      -- Seeds and service scripts may introduce a processor; the app cannot.
      insert into public.processors (name, visibility) values (btrim(new.processor), 'open') returning * into v_proc;
    end if;
    if v_proc.id is null or (v_proc.visibility <> 'open' and not (public.is_private_owner() or public.is_backend())) then
      raise exception 'Unknown processor "%". The owner registers new processors first.', btrim(new.processor)
        using errcode = 'P0001';
    end if;
  end if;

  if v_proc.id is not null then
    if v_proc.visibility <> 'open' and not (public.is_private_owner() or public.is_backend()) then
      raise exception 'Unknown processor.' using errcode = 'P0001';
    end if;
    new.processor_id := v_proc.id;
    new.processor := v_proc.name;
    if new.program_id is null then
      select id into new.program_id from public.programs where processor_id = v_proc.id and is_default;
    end if;
  else
    new.processor_id := null;
    new.program_id := null;
  end if;
  if tg_op = 'INSERT' then
    if new.restricted and not (public.is_private_owner() or public.is_backend()) then
      raise exception 'Only the designated owner can restrict or release a merchant.' using errcode = '42501';
    end if;
    if new.house_approved and not (public.is_owner() or public.is_backend()) then
      raise exception 'Only the owner can approve a house account.' using errcode = '42501';
    end if;
  else
    if new.restricted is distinct from old.restricted and not (public.is_private_owner() or public.is_backend()) then
      raise exception 'Only the designated owner can restrict or release a merchant.' using errcode = '42501';
    end if;
    if new.house_approved is distinct from old.house_approved and not (public.is_owner() or public.is_backend()) then
      raise exception 'Only the owner can approve a house account.' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;
-- runs after guard_merchant_assignment (alphabetical order of trigger names)
drop trigger if exists resolve_merchant_program on public.merchants;
create trigger resolve_merchant_program before insert or update on public.merchants
  for each row execute function public.resolve_merchant_program();

-- Keep merchants.processor (display snapshot) in step with renames.
create or replace function public.processor_renamed()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.name is distinct from old.name then
    insert into public.processor_name_history (processor_id, old_name, new_name, changed_by)
    values (new.id, old.name, new.name, auth.uid());
    perform set_config('mb.processor_sync', 'on', true);
    update public.merchants set processor = new.name where processor_id = new.id;
    perform set_config('mb.processor_sync', '', true);
  end if;
  -- Relocking (or going selective) removes every active grant immediately.
  if new.visibility is distinct from old.visibility and new.visibility <> 'open' then
    update public.program_grants g set revoked_at = now(), revoked_by = auth.uid()
      from public.programs p
     where p.id = g.program_id and p.processor_id = new.id and g.revoked_at is null
       and (new.visibility = 'locked' or old.visibility = 'locked');
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists processor_renamed on public.processors;
create trigger processor_renamed before update on public.processors
  for each row execute function public.processor_renamed();

create or replace function public.stamp_processor()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.created_by := auth.uid();
  new.name := btrim(new.name);
  return new;
end $$;
drop trigger if exists stamp_processor on public.processors;
create trigger stamp_processor before insert on public.processors
  for each row execute function public.stamp_processor();

-- A new processor always gets a default program that starts owner-only.
create or replace function public.processor_default_program()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.programs (processor_id, name, category, owner_only, is_default)
  values (new.id, 'Standard', 'standard', new.visibility <> 'open', true)
  on conflict do nothing;
  return null;
end $$;
drop trigger if exists processor_default_program on public.processors;
create trigger processor_default_program after insert on public.processors
  for each row execute function public.processor_default_program();

-- ---------------------------------------------------------------------------
-- Visibility helpers (used by every policy below)
-- ---------------------------------------------------------------------------
-- Statement line registry columns (needed by the visibility helpers below).
alter table public.residual_lines add column if not exists processor_id   uuid references public.processors(id);
alter table public.residual_lines add column if not exists program_id     uuid references public.programs(id);
alter table public.residual_lines add column if not exists source_line_id text;
alter table public.residual_lines add column if not exists held           boolean not null default false;
alter table public.residual_lines add column if not exists published_at   timestamptz;
alter table public.residual_lines alter column merchant_id drop not null;
update public.residual_lines l set processor_id = p.id from public.processors p
 where l.processor_id is null and lower(btrim(l.processor)) = lower(p.name);
update public.residual_lines l set program_id = m.program_id from public.merchants m
 where l.program_id is null and m.id = l.merchant_id;
-- Everything that existed before V5.3 had already been shown to partners.
update public.residual_lines set published_at = created_at where published_at is null;

drop index if exists public.residual_lines_unique_line_active;
create unique index if not exists residual_lines_source_id_active
  on public.residual_lines (processor_id, period, source_line_id) where not voided and source_line_id is not null;
create index if not exists residual_lines_bucket_idx
  on public.residual_lines (processor_id, period, mid, line_type) where not voided;
create index if not exists residual_lines_processor_idx on public.residual_lines (processor_id);
create index if not exists residual_lines_program_idx on public.residual_lines (program_id);
create index if not exists residual_lines_merchant_idx on public.residual_lines (merchant_id);

create or replace function public.processor_is_open(p_processor_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select visibility = 'open' from public.processors where id = p_processor_id), true)
$$;

-- A program staff may see: its processor is open and the program is not owner-only.
create or replace function public.program_is_public(p_program_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_program_id is null or coalesce((
    select p.visibility = 'open' and not g.owner_only
      from public.programs g join public.processors p on p.id = g.processor_id where g.id = p_program_id), false)
$$;

create or replace function public.merchant_is_public(p_merchant_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_merchant_id is null or coalesce((
    select not m.restricted and public.program_is_public(m.program_id) from public.merchants m where m.id = p_merchant_id), false)
$$;

-- Staff-level visibility of any merchant-linked record. The designated owner (2FA) sees everything.
create or replace function public.staff_can_see_merchant(p_merchant_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and public.merchant_is_public(p_merchant_id))
$$;

create or replace function public.line_is_public(p_line_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select public.processor_is_open(l.processor_id) and public.program_is_public(l.program_id)
                          and public.merchant_is_public(l.merchant_id)
                     from public.residual_lines l where l.id = p_line_id), false)
$$;

create or replace function public.staff_can_see_line(p_line_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and public.line_is_public(p_line_id))
$$;

-- ---------------------------------------------------------------------------
-- Directory: contacts by role, terminals, owners
-- ---------------------------------------------------------------------------
create table if not exists public.merchant_contacts (
  id          uuid primary key default gen_random_uuid(),
  merchant_id uuid not null references public.merchants(id) on delete cascade,
  role        text not null default 'primary',
  full_name   text not null,
  email       text,
  phone       text,
  created_at  timestamptz not null default now()
);
create index if not exists merchant_contacts_merchant_idx on public.merchant_contacts (merchant_id);

create table if not exists public.terminals (
  id           uuid primary key default gen_random_uuid(),
  merchant_id  uuid not null references public.merchants(id) on delete cascade,
  serial       text not null,
  model        text,
  status       text not null default 'installed' check (status in ('ordered', 'installed', 'replaced', 'returned', 'lost')),
  installed_on date,
  removed_on   date,
  notes        text,
  created_at   timestamptz not null default now()
);
create index if not exists terminals_merchant_idx on public.terminals (merchant_id);
create index if not exists terminals_serial_idx on public.terminals (lower(serial));

-- ---------------------------------------------------------------------------
-- Residual lines and imports: registry links + stable source IDs + holds
-- ---------------------------------------------------------------------------
alter table public.residual_imports add column if not exists processor_id   uuid references public.processors(id);
alter table public.residual_imports add column if not exists layout_id      uuid;
alter table public.residual_imports add column if not exists layout_version integer;
alter table public.residual_imports add column if not exists headers        text[];
alter table public.residual_imports add column if not exists control_total  numeric(14,2);
alter table public.residual_imports add column if not exists held_rows      integer not null default 0;
alter table public.residual_imports add column if not exists held_amount    numeric(14,2) not null default 0;
alter table public.residual_imports add column if not exists revision_rows  integer not null default 0;
update public.residual_imports i set processor_id = p.id from public.processors p
 where i.processor_id is null and lower(btrim(i.processor)) = lower(p.name);
create index if not exists residual_imports_processor_idx on public.residual_imports (processor_id, period);

-- The original file, kept for evidence (staff-visible for open processors only).
create table if not exists public.residual_import_files (
  import_id uuid primary key references public.residual_imports(id),
  content   text not null
);

create or replace function public.protect_residual_lines()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Residual lines are permanent and cannot be deleted. Record a correction instead.'
      using errcode = 'P0001';
  end if;

  if (new.id, new.import_id, new.mid, new.dba_name, new.processor, new.processor_id, new.period, new.line_type,
      new.source_line_id, new.volume, new.transactions, new.original_amount, new.source_row, new.created_at)
     is distinct from
     (old.id, old.import_id, old.mid, old.dba_name, old.processor, old.processor_id, old.period, old.line_type,
      old.source_line_id, old.volume, old.transactions, old.original_amount, old.source_row, old.created_at) then
    raise exception 'Original residual amounts cannot be overwritten. Record a correction instead.'
      using errcode = 'P0001';
  end if;

  -- An unknown-account line may be linked to an account once (owner review).
  if new.merchant_id is distinct from old.merchant_id and old.merchant_id is not null then
    raise exception 'This residual already belongs to an account and cannot be moved.' using errcode = 'P0001';
  end if;
  if new.program_id is distinct from old.program_id and old.program_id is not null then
    raise exception 'The program of a residual line cannot change.' using errcode = 'P0001';
  end if;

  if old.voided and not new.voided then
    raise exception 'A voided residual line cannot be restored. Re-import the file instead.' using errcode = 'P0001';
  end if;
  if old.published_at is not null and new.published_at is distinct from old.published_at then
    raise exception 'A published line stays published.' using errcode = 'P0001';
  end if;

  if (new.iso_partner_id, new.split_pct) is distinct from (old.iso_partner_id, old.split_pct)
     and old.iso_partner_id is not null and not (old.held and old.published_at is null) then
    raise exception 'This residual is already attributed to an ISO partner and cannot be re-attributed.'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- Owner-only "My Comments" (designated owner with 2FA; versioned, archivable)
-- ---------------------------------------------------------------------------
create table if not exists public.owner_comments (
  id          bigint generated always as identity primary key,
  entity_type text not null check (entity_type in ('processor', 'program', 'schedule', 'merchant', 'partner', 'residual', 'case', 'lead')),
  entity_id   text not null,
  body        text not null check (length(btrim(body)) > 0),
  archived_at timestamptz,
  created_by  uuid,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists owner_comments_entity_idx on public.owner_comments (entity_type, entity_id);
create table if not exists public.owner_comment_versions (
  id         bigint generated always as identity primary key,
  comment_id bigint not null references public.owner_comments(id),
  body       text not null,
  archived   boolean not null default false,
  saved_at   timestamptz not null default now()
);
create index if not exists owner_comment_versions_comment_idx on public.owner_comment_versions (comment_id);

create or replace function public.version_owner_comment()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Comments are archived, not deleted.' using errcode = 'P0001';
  end if;
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.created_at := now();
  else
    if (new.entity_type, new.entity_id, new.created_by, new.created_at) is distinct from
       (old.entity_type, old.entity_id, old.created_by, old.created_at) then
      raise exception 'Only the text or archive state of a comment can change.' using errcode = 'P0001';
    end if;
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists version_owner_comment on public.owner_comments;
create trigger version_owner_comment before insert or update or delete on public.owner_comments
  for each row execute function public.version_owner_comment();

create or replace function public.snapshot_owner_comment()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.owner_comment_versions (comment_id, body, archived) values (new.id, new.body, new.archived_at is not null);
  return null;
end $$;
drop trigger if exists snapshot_owner_comment on public.owner_comments;
create trigger snapshot_owner_comment after insert or update on public.owner_comments
  for each row execute function public.snapshot_owner_comment();

-- ---------------------------------------------------------------------------
-- Audit: private rows are visible to the designated owner only.
-- ---------------------------------------------------------------------------
alter table public.audit_log add column if not exists private boolean not null default false;

create or replace function public.audit_row_is_private(p_table text, p_row jsonb)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if p_row is null then return false; end if;
  case p_table
    when 'owner_comments', 'owner_comment_versions', 'processor_name_history', 'program_grants' then
      return true;
    when 'processors' then
      return coalesce(p_row ->> 'visibility', 'locked') <> 'open';
    when 'programs' then
      return not public.program_is_public((p_row ->> 'id')::uuid) or coalesce((p_row ->> 'owner_only')::boolean, true);
    when 'merchants' then
      return coalesce((p_row ->> 'restricted')::boolean, false)
          or not public.program_is_public(nullif(p_row ->> 'program_id', '')::uuid);
    when 'merchant_notes', 'merchant_contacts', 'terminals', 'merchant_change_requests' then
      return not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid);
    when 'residual_lines' then
      return not public.processor_is_open(nullif(p_row ->> 'processor_id', '')::uuid)
          or not public.program_is_public(nullif(p_row ->> 'program_id', '')::uuid)
          or not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid);
    when 'residual_corrections', 'correction_requests' then
      return not public.line_is_public(nullif(p_row ->> 'residual_line_id', '')::uuid);
    when 'residual_imports' then
      return not public.processor_is_open(nullif(p_row ->> 'processor_id', '')::uuid);
    when 'tasks' then
      return coalesce((p_row ->> 'sanitized')::boolean, false)
          or not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid);
    when 'statement_exceptions' then
      return not public.processor_is_open(nullif(p_row ->> 'processor_id', '')::uuid)
          or not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid);
    else
      return false;
  end case;
end $$;

create or replace function public.write_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
begin
  if tg_op = 'UPDATE' and (v_old - 'updated_at') = (v_new - 'updated_at') then
    return null;
  end if;
  -- Owner comments never copy their text into the shared log.
  if tg_table_name = 'owner_comments' then
    v_old := v_old - 'body';
    v_new := v_new - 'body';
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, old_data, new_data, private)
  values (auth.uid(),
          (select email from public.profiles where id = auth.uid()),
          lower(tg_op), tg_table_name,
          coalesce(v_new ->> 'id', v_old ->> 'id', v_new ->> 'merchant_id', v_old ->> 'merchant_id',
                   v_new ->> 'import_id', v_old ->> 'import_id', v_new ->> 'period', v_old ->> 'period'),
          v_old, v_new,
          public.audit_row_is_private(tg_table_name, v_old) or public.audit_row_is_private(tg_table_name, v_new));
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- Row Level Security for new + existing tables
-- ---------------------------------------------------------------------------
alter table public.processors             enable row level security;
alter table public.programs               enable row level security;
alter table public.processor_name_history enable row level security;
alter table public.program_grants         enable row level security;
alter table public.referral_partners      enable row level security;
alter table public.legal_entities         enable row level security;
alter table public.business_owners        enable row level security;
alter table public.merchant_contacts      enable row level security;
alter table public.terminals              enable row level security;
alter table public.residual_import_files  enable row level security;
alter table public.owner_comments         enable row level security;
alter table public.owner_comment_versions enable row level security;

-- processors / programs
drop policy if exists processors_select on public.processors;
create policy processors_select on public.processors for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and visibility = 'open'));
drop policy if exists processors_owner_insert on public.processors;
create policy processors_owner_insert on public.processors for insert to authenticated
  with check (public.is_private_owner());
drop policy if exists processors_owner_update on public.processors;
create policy processors_owner_update on public.processors for update to authenticated
  using (public.is_private_owner()) with check (public.is_private_owner());

drop policy if exists programs_select on public.programs;
create policy programs_select on public.programs for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.program_is_public(id)));
drop policy if exists programs_owner_insert on public.programs;
create policy programs_owner_insert on public.programs for insert to authenticated with check (public.is_private_owner());
drop policy if exists programs_owner_update on public.programs;
create policy programs_owner_update on public.programs for update to authenticated
  using (public.is_private_owner()) with check (public.is_private_owner());

drop policy if exists processor_name_history_select on public.processor_name_history;
create policy processor_name_history_select on public.processor_name_history for select to authenticated
  using (public.is_private_owner());
drop policy if exists program_grants_select on public.program_grants;
create policy program_grants_select on public.program_grants for select to authenticated
  using (public.is_private_owner());

-- referral partners: staff see the directory; a referral user sees only itself.
drop policy if exists referral_partners_select on public.referral_partners;
create policy referral_partners_select on public.referral_partners for select to authenticated
  using (public.is_staff() or id = public.my_referral_partner_id());
drop policy if exists referral_partners_owner_insert on public.referral_partners;
create policy referral_partners_owner_insert on public.referral_partners for insert to authenticated with check (public.is_owner());
drop policy if exists referral_partners_owner_update on public.referral_partners;
create policy referral_partners_owner_update on public.referral_partners for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- legal entities / owners: staff
drop policy if exists legal_entities_staff on public.legal_entities;
create policy legal_entities_staff on public.legal_entities for all to authenticated
  using (public.is_staff()) with check (public.is_staff());
drop policy if exists business_owners_staff on public.business_owners;
create policy business_owners_staff on public.business_owners for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- contacts / terminals follow merchant visibility (staff only)
drop policy if exists merchant_contacts_staff on public.merchant_contacts;
create policy merchant_contacts_staff on public.merchant_contacts for all to authenticated
  using (public.staff_can_see_merchant(merchant_id)) with check (public.staff_can_see_merchant(merchant_id));
drop policy if exists terminals_staff on public.terminals;
create policy terminals_staff on public.terminals for all to authenticated
  using (public.staff_can_see_merchant(merchant_id)) with check (public.staff_can_see_merchant(merchant_id));

drop policy if exists residual_import_files_select on public.residual_import_files;
create policy residual_import_files_select on public.residual_import_files for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and exists (
    select 1 from public.residual_imports i where i.id = import_id and public.processor_is_open(i.processor_id))));

-- owner comments: designated owner with 2FA only (no other role, not even a second owner)
drop policy if exists owner_comments_owner on public.owner_comments;
create policy owner_comments_owner on public.owner_comments for all to authenticated
  using (public.is_private_owner()) with check (public.is_private_owner());
drop policy if exists owner_comment_versions_owner on public.owner_comment_versions;
create policy owner_comment_versions_owner on public.owner_comment_versions for select to authenticated
  using (public.is_private_owner());

-- merchants: private programs / restricted merchants are owner-only
drop policy if exists merchants_select on public.merchants;
create policy merchants_select on public.merchants for select to authenticated
  using (public.is_private_owner()
         or (not restricted and public.program_is_public(program_id)
             and (public.is_staff() or (iso_partner_id is not null and iso_partner_id = public.my_iso_partner_id()))));
drop policy if exists merchants_staff_update on public.merchants;
create policy merchants_staff_update on public.merchants for update to authenticated
  using (public.is_private_owner() or (public.is_staff() and not restricted and public.program_is_public(program_id)))
  with check (public.is_private_owner() or (public.is_staff() and not restricted and public.program_is_public(program_id)));
drop policy if exists merchants_owner_delete on public.merchants;
create policy merchants_owner_delete on public.merchants for delete to authenticated
  using (public.is_owner() and (public.is_private_owner() or (not restricted and public.program_is_public(program_id))));

drop policy if exists merchant_notes_staff_select on public.merchant_notes;
create policy merchant_notes_staff_select on public.merchant_notes for select to authenticated using (public.staff_can_see_merchant(merchant_id));
drop policy if exists merchant_notes_staff_insert on public.merchant_notes;
create policy merchant_notes_staff_insert on public.merchant_notes for insert to authenticated with check (public.staff_can_see_merchant(merchant_id));
drop policy if exists merchant_notes_staff_update on public.merchant_notes;
create policy merchant_notes_staff_update on public.merchant_notes for update to authenticated
  using (public.staff_can_see_merchant(merchant_id)) with check (public.staff_can_see_merchant(merchant_id));

-- imports
drop policy if exists imports_select on public.residual_imports;
create policy imports_select on public.residual_imports for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id)));

-- residual lines: ISO users see only PUBLISHED, unheld, public lines attributed to them
drop policy if exists lines_select on public.residual_lines;
create policy lines_select on public.residual_lines for select to authenticated
  using (public.is_private_owner()
         or (public.processor_is_open(processor_id) and public.program_is_public(program_id)
             and public.merchant_is_public(merchant_id)
             and (public.is_staff()
                  or (iso_partner_id is not null and iso_partner_id = public.my_iso_partner_id()
                      and published_at is not null and not held))));

drop policy if exists corrections_select on public.residual_corrections;
create policy corrections_select on public.residual_corrections for select to authenticated
  using (exists (select 1 from public.residual_lines l where l.id = residual_line_id));

drop policy if exists correction_requests_staff_select on public.correction_requests;
create policy correction_requests_staff_select on public.correction_requests for select to authenticated
  using (public.staff_can_see_line(residual_line_id));
drop policy if exists merchant_change_requests_staff_select on public.merchant_change_requests;
create policy merchant_change_requests_staff_select on public.merchant_change_requests for select to authenticated
  using (public.staff_can_see_merchant(merchant_id));

-- audit: private rows only for the designated owner
drop policy if exists audit_select on public.audit_log;
create policy audit_select on public.audit_log for select to authenticated
  using (public.is_staff() and (not private or public.is_private_owner()));

-- ---------------------------------------------------------------------------
-- Approvals: definer functions must respect the same visibility as RLS
-- ---------------------------------------------------------------------------
create or replace function public.request_correction(p_line_id uuid, p_amount numeric, p_reason text)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  v_line    public.residual_lines;
  v_current numeric(14,2);
  v_id      bigint;
begin
  if not public.is_staff() then
    raise exception 'Only staff can propose corrections.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'A reason is required (at least 3 characters).' using errcode = 'P0001';
  end if;
  if p_amount is null then
    raise exception 'Enter a valid amount.' using errcode = 'P0001';
  end if;
  select * into v_line from public.residual_lines where id = p_line_id;
  if not found or not public.staff_can_see_line(p_line_id) then
    raise exception 'Residual line not found.';
  end if;
  if v_line.voided then
    raise exception 'This residual belongs to a voided import and cannot be corrected.' using errcode = 'P0001';
  end if;
  if public.is_period_locked(v_line.period) then
    raise exception '% is closed. Ask the owner to reopen the month first.', to_char(v_line.period, 'Mon YYYY')
      using errcode = 'P0001';
  end if;
  select coalesce((select corrected_amount from public.residual_corrections
                    where residual_line_id = p_line_id order by id desc limit 1), v_line.original_amount)
    into v_current;
  if round(p_amount, 2) = v_current then
    raise exception 'The proposed amount is the same as the current amount.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.correction_requests where residual_line_id = p_line_id and status = 'pending') then
    raise exception 'A correction for this line is already waiting for owner approval.' using errcode = 'P0001';
  end if;
  insert into public.correction_requests (residual_line_id, amount_at_request, proposed_amount, reason, requested_by)
  values (p_line_id, v_current, round(p_amount, 2), btrim(p_reason), auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.decide_correction(p_request_id bigint, p_approve boolean, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_req  public.correction_requests;
  v_corr bigint;
begin
  if not public.is_owner() then
    raise exception 'Only the owner can approve or reject corrections.' using errcode = '42501';
  end if;
  select * into v_req from public.correction_requests where id = p_request_id for update;
  if not found or not public.staff_can_see_line(v_req.residual_line_id) then
    raise exception 'Request not found.';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'This request was already %.', v_req.status using errcode = 'P0001';
  end if;
  if not p_approve and length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Give a reason for rejecting (it is shown to staff and kept in the audit log).' using errcode = 'P0001';
  end if;
  if p_approve then
    insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
    values (v_req.residual_line_id, 0, v_req.proposed_amount, v_req.reason)
    returning id into v_corr;
  end if;
  update public.correction_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         decided_by = auth.uid(), decided_at = now(),
         decision_note = nullif(btrim(coalesce(p_note, '')), ''),
         correction_id = v_corr
   where id = p_request_id;
  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end, 'correction_id', v_corr);
end $$;

create or replace function public.request_merchant_change(
  p_merchant_id uuid, p_change_iso boolean, p_iso_partner_id uuid,
  p_change_split boolean, p_split_pct_override numeric, p_reason text)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  v_m  public.merchants;
  v_id bigint;
begin
  if not public.is_staff() then
    raise exception 'Only staff can propose changes.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'A reason is required (at least 3 characters).' using errcode = 'P0001';
  end if;
  select * into v_m from public.merchants where id = p_merchant_id;
  if not found or not public.staff_can_see_merchant(p_merchant_id) then
    raise exception 'Merchant not found.';
  end if;
  if p_split_pct_override is not null and (p_split_pct_override < 0 or p_split_pct_override > 100) then
    raise exception 'Split must be between 0 and 100.' using errcode = 'P0001';
  end if;
  p_change_iso   := coalesce(p_change_iso, false) and p_iso_partner_id is distinct from v_m.iso_partner_id;
  p_change_split := coalesce(p_change_split, false) and p_split_pct_override is distinct from v_m.split_pct_override;
  if not (p_change_iso or p_change_split) then
    raise exception 'Nothing would change.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.merchant_change_requests where merchant_id = p_merchant_id and status = 'pending') then
    raise exception 'A change for this merchant is already waiting for owner approval.' using errcode = 'P0001';
  end if;
  insert into public.merchant_change_requests (merchant_id, change_iso, old_iso_partner_id, new_iso_partner_id,
    change_split, old_split_pct_override, new_split_pct_override, reason, requested_by)
  values (p_merchant_id, p_change_iso, v_m.iso_partner_id, case when p_change_iso then p_iso_partner_id end,
    p_change_split, v_m.split_pct_override, case when p_change_split then p_split_pct_override end,
    btrim(p_reason), auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.decide_merchant_change(p_request_id bigint, p_approve boolean, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_req public.merchant_change_requests;
begin
  if not public.is_owner() then
    raise exception 'Only the owner can approve or reject merchant changes.' using errcode = '42501';
  end if;
  select * into v_req from public.merchant_change_requests where id = p_request_id for update;
  if not found or not public.staff_can_see_merchant(v_req.merchant_id) then
    raise exception 'Request not found.';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'This request was already %.', v_req.status using errcode = 'P0001';
  end if;
  if not p_approve and length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Give a reason for rejecting (it is shown to staff and kept in the audit log).' using errcode = 'P0001';
  end if;
  if p_approve then
    update public.merchants
       set iso_partner_id     = case when v_req.change_iso   then v_req.new_iso_partner_id     else iso_partner_id end,
           split_pct_override = case when v_req.change_split then v_req.new_split_pct_override else split_pct_override end
     where id = v_req.merchant_id;
  end if;
  update public.merchant_change_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(coalesce(p_note, '')), '')
   where id = p_request_id;
  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end);
end $$;

create or replace function public.void_import(p_import_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_import public.residual_imports;
  v_lines  int;
begin
  if not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner can void an import.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'A reason is required to void an import.' using errcode = 'P0001';
  end if;
  select * into v_import from public.residual_imports where id = p_import_id for update;
  if not found or not (public.is_backend() or public.is_private_owner() or public.processor_is_open(v_import.processor_id)) then
    raise exception 'Import not found.';
  end if;
  if v_import.voided_at is not null then
    raise exception 'This import was already voided.' using errcode = 'P0001';
  end if;
  if public.is_period_locked(v_import.period) then
    raise exception '% is closed. Reopen the month before voiding.', to_char(v_import.period, 'Mon YYYY')
      using errcode = 'P0001';
  end if;
  update public.residual_lines set voided = true where import_id = p_import_id and not voided;
  get diagnostics v_lines = row_count;
  update public.residual_imports
     set voided_at = now(), voided_by = auth.uid(), void_reason = btrim(p_reason)
   where id = p_import_id;
  return jsonb_build_object('status', 'voided', 'import_id', p_import_id, 'lines_voided', v_lines);
end $$;

-- ---------------------------------------------------------------------------
-- Program grants (selective providers): owner releases sanitized work
-- ---------------------------------------------------------------------------
create or replace function public.grant_program_access(p_program_id uuid, p_profile_id uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  v_vis text;
  v_id  bigint;
begin
  if not public.is_private_owner() then
    raise exception 'Only the designated owner (with two-factor) can release program work.' using errcode = '42501';
  end if;
  select p.visibility into v_vis from public.programs g join public.processors p on p.id = g.processor_id where g.id = p_program_id;
  if v_vis is null then raise exception 'Program not found.'; end if;
  if v_vis = 'locked' then
    raise exception 'This provider is locked. Switch it to selective access before releasing work.' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.profiles where id = p_profile_id and role = 'staff' and active) then
    raise exception 'Work can only be released to an active staff editor.' using errcode = 'P0001';
  end if;
  insert into public.program_grants (program_id, profile_id, granted_by) values (p_program_id, p_profile_id, auth.uid())
  on conflict (program_id, profile_id) where revoked_at is null do nothing
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.revoke_program_access(p_program_id uuid, p_profile_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_private_owner() then
    raise exception 'Only the designated owner can revoke program access.' using errcode = '42501';
  end if;
  update public.program_grants set revoked_at = now(), revoked_by = auth.uid()
   where program_id = p_program_id and profile_id = p_profile_id and revoked_at is null;
end $$;

create or replace function public.has_program_grant(p_program_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.program_grants g
                   join public.programs p on p.id = g.program_id
                   join public.processors r on r.id = p.processor_id
                  where g.program_id = p_program_id and g.profile_id = auth.uid() and g.revoked_at is null
                    and r.visibility = 'selective')
     and public.is_staff()
$$;

-- ---------------------------------------------------------------------------
-- Audit triggers, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['processors', 'programs', 'program_grants', 'referral_partners', 'legal_entities',
                           'business_owners', 'merchant_contacts', 'terminals', 'owner_comments'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I
                    for each row execute function public.write_audit()', t);
  end loop;
end $$;
drop trigger if exists touch_referral_partners on public.referral_partners;
create trigger touch_referral_partners before update on public.referral_partners for each row execute function public.touch_updated_at();
drop trigger if exists touch_programs on public.programs;
create trigger touch_programs before update on public.programs for each row execute function public.touch_updated_at();
drop trigger if exists touch_legal_entities on public.legal_entities;
create trigger touch_legal_entities before update on public.legal_entities for each row execute function public.touch_updated_at();

revoke all on public.processors, public.programs, public.processor_name_history, public.program_grants,
  public.referral_partners, public.legal_entities, public.business_owners, public.merchant_contacts,
  public.terminals, public.residual_import_files, public.owner_comments, public.owner_comment_versions
  from anon, authenticated;
grant select, insert, update on public.processors, public.programs, public.referral_partners to authenticated;
grant select on public.processor_name_history, public.program_grants, public.residual_import_files,
  public.owner_comment_versions to authenticated;
grant select, insert, update, delete on public.legal_entities, public.business_owners, public.merchant_contacts,
  public.terminals to authenticated;
grant select, insert, update on public.owner_comments to authenticated;
grant all on public.processors, public.programs, public.processor_name_history, public.program_grants,
  public.referral_partners, public.legal_entities, public.business_owners, public.merchant_contacts,
  public.terminals, public.residual_import_files, public.owner_comments, public.owner_comment_versions to service_role;

revoke execute on function public.guard_profile_changes(), public.resolve_merchant_program(), public.processor_renamed(),
  public.stamp_processor(), public.processor_default_program(), public.version_owner_comment(),
  public.snapshot_owner_comment(), public.audit_row_is_private(text, jsonb)
  from public, anon, authenticated;
revoke execute on function public.is_designated_owner(), public.is_private_owner(), public.my_referral_partner_id(),
  public.processor_is_open(uuid), public.program_is_public(uuid), public.merchant_is_public(uuid),
  public.staff_can_see_merchant(uuid), public.line_is_public(uuid), public.staff_can_see_line(uuid),
  public.grant_program_access(uuid, uuid), public.revoke_program_access(uuid, uuid), public.has_program_grant(uuid)
  from public, anon;
grant execute on function public.is_designated_owner(), public.is_private_owner(), public.my_referral_partner_id(),
  public.processor_is_open(uuid), public.program_is_public(uuid), public.merchant_is_public(uuid),
  public.staff_can_see_merchant(uuid), public.line_is_public(uuid), public.staff_can_see_line(uuid),
  public.grant_program_access(uuid, uuid), public.revoke_program_access(uuid, uuid), public.has_program_grant(uuid)
  to authenticated, service_role;
