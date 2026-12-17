-- =============================================================================
-- Merchant Bloom CRM — core schema
-- Merchants, ISO partners, residual imports, immutable residual lines,
-- append-only corrections, audit log, and Row Level Security.
--
-- Works on Supabase (hosted or self-hosted) and any PostgreSQL 15+ that has the
-- Supabase `auth` schema (auth.users, auth.uid(), auth.role()).
-- =============================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- Types
-- ---------------------------------------------------------------------------
do $$ begin
  create type public.app_role as enum ('owner', 'staff', 'iso');
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
create table if not exists public.iso_partners (
  id                uuid primary key default gen_random_uuid(),
  name              text not null unique,
  code              text not null unique check (code ~ '^[A-Z0-9_]{2,20}$'),
  contact_name      text,
  contact_email     text,
  -- Share of the gross residual paid to this ISO (0–100 %). Merchants can override.
  default_split_pct numeric(5,2) not null default 50 check (default_split_pct between 0 and 100),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create table if not exists public.profiles (
  id             uuid primary key references auth.users(id) on delete cascade,
  email          text not null,
  full_name      text,
  -- NULL role = no access (e.g. someone who signed up without being invited).
  role           public.app_role,
  iso_partner_id uuid references public.iso_partners(id),
  active         boolean not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint iso_users_need_partner check (role is distinct from 'iso' or iso_partner_id is not null),
  constraint only_iso_users_have_partner check (role = 'iso' or iso_partner_id is null)
);

create table if not exists public.merchants (
  id                 uuid primary key default gen_random_uuid(),
  mid                text not null unique,
  dba_name           text not null,
  legal_name         text,
  iso_partner_id     uuid references public.iso_partners(id),
  processor          text,
  status             text not null default 'active'
                     check (status in ('pending', 'active', 'inactive', 'closed')),
  split_pct_override numeric(5,2) check (split_pct_override between 0 and 100),
  contact_name       text,
  contact_email      text,
  contact_phone      text,
  city               text,
  state              text,
  opened_on          date,
  notes              text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index if not exists merchants_iso_idx on public.merchants (iso_partner_id);

create table if not exists public.residual_imports (
  id              uuid primary key default gen_random_uuid(),
  file_name       text not null,
  -- SHA-256 of the normalised file contents: the same file can never be imported twice.
  file_sha256     text not null unique check (file_sha256 ~ '^[0-9a-f]{64}$'),
  processor       text not null,
  period          date not null check (extract(day from period) = 1),
  total_rows      integer not null default 0,
  inserted_rows   integer not null default 0,
  duplicate_rows  integer not null default 0,
  error_rows      integer not null default 0,
  new_merchants   integer not null default 0,
  inserted_amount numeric(14,2) not null default 0,
  issues          jsonb not null default '[]'::jsonb,
  imported_by     uuid references public.profiles(id),
  created_at      timestamptz not null default now()
);

create table if not exists public.residual_lines (
  id              uuid primary key default gen_random_uuid(),
  import_id       uuid not null references public.residual_imports(id),
  merchant_id     uuid not null references public.merchants(id),
  -- Snapshots taken at import time so history never shifts underneath a report.
  mid             text not null,
  dba_name        text not null,
  iso_partner_id  uuid references public.iso_partners(id),
  split_pct       numeric(5,2) not null default 0 check (split_pct between 0 and 100),
  processor       text not null,
  period          date not null check (extract(day from period) = 1),
  volume          numeric(14,2),
  transactions    integer,
  original_amount numeric(14,2) not null,
  source_row      integer,
  created_at      timestamptz not null default now(),
  -- Row-level duplicate prevention: one residual per merchant / processor / month.
  constraint residual_lines_unique_month unique (merchant_id, processor, period)
);
create index if not exists residual_lines_period_idx on public.residual_lines (period);
create index if not exists residual_lines_iso_idx on public.residual_lines (iso_partner_id, period);
create index if not exists residual_lines_import_idx on public.residual_lines (import_id);

create table if not exists public.residual_corrections (
  id               bigint generated always as identity primary key,
  residual_line_id uuid not null references public.residual_lines(id),
  previous_amount  numeric(14,2) not null,
  corrected_amount numeric(14,2) not null,
  reason           text not null check (length(btrim(reason)) >= 3),
  created_by       uuid references public.profiles(id),
  created_at       timestamptz not null default now()
);
create index if not exists residual_corrections_line_idx on public.residual_corrections (residual_line_id, id desc);

create table if not exists public.audit_log (
  id          bigint generated always as identity primary key,
  actor_id    uuid,
  actor_email text,
  action      text not null,
  table_name  text not null,
  record_id   text,
  old_data    jsonb,
  new_data    jsonb,
  created_at  timestamptz not null default now()
);
create index if not exists audit_log_created_idx on public.audit_log (created_at desc);
create index if not exists audit_log_record_idx on public.audit_log (table_name, record_id);

-- ---------------------------------------------------------------------------
-- Identity helpers (SECURITY DEFINER so they can read profiles under RLS)
-- ---------------------------------------------------------------------------
create or replace function public.my_role()
returns public.app_role language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and active
$$;

create or replace function public.my_iso_partner_id()
returns uuid language sql stable security definer set search_path = public as $$
  select iso_partner_id from public.profiles where id = auth.uid() and active and role = 'iso'
$$;

create or replace function public.is_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('owner', 'staff'), false)
$$;

create or replace function public.is_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'owner', false)
$$;

-- Server-side jobs (service role key, or a DBA in psql / SQL editor).
-- A request that carries a signed-in user identity is NEVER treated as backend.
create or replace function public.is_backend()
returns boolean language sql stable as $$
  select auth.uid() is null
     and (coalesce(auth.role() = 'service_role', false)
          or session_user in ('postgres', 'supabase_admin'))
$$;

-- ---------------------------------------------------------------------------
-- New auth user -> profile. Role comes from app_metadata, which only the
-- service role can set (user_metadata is user-editable and is NOT trusted).
-- ---------------------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_role    public.app_role;
  v_partner uuid;
begin
  begin
    v_role := nullif(new.raw_app_meta_data ->> 'role', '')::public.app_role;
  exception when invalid_text_representation then
    v_role := null;
  end;

  if v_role = 'iso' then
    select id into v_partner from public.iso_partners
     where code = upper(new.raw_app_meta_data ->> 'iso_partner_code');
    if v_partner is null then
      v_role := null; -- unknown partner: create the profile with no access
    end if;
  end if;

  insert into public.profiles (id, email, full_name, role, iso_partner_id)
  values (new.id, coalesce(new.email, ''),
          coalesce(new.raw_app_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'full_name'),
          v_role, v_partner)
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- updated_at
-- ---------------------------------------------------------------------------
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;

drop trigger if exists touch_iso_partners on public.iso_partners;
create trigger touch_iso_partners before update on public.iso_partners
  for each row execute function public.touch_updated_at();
drop trigger if exists touch_profiles on public.profiles;
create trigger touch_profiles before update on public.profiles
  for each row execute function public.touch_updated_at();
drop trigger if exists touch_merchants on public.merchants;
create trigger touch_merchants before update on public.merchants
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Immutability: residual lines keep their original amount forever.
-- The only permitted change is attributing a previously UNASSIGNED line to an
-- ISO (done automatically when an unassigned merchant is assigned).
-- ---------------------------------------------------------------------------
create or replace function public.protect_residual_lines()
returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Residual lines are permanent and cannot be deleted. Record a correction instead.'
      using errcode = 'P0001';
  end if;

  if (new.id, new.import_id, new.merchant_id, new.mid, new.dba_name, new.processor, new.period,
      new.volume, new.transactions, new.original_amount, new.source_row, new.created_at)
     is distinct from
     (old.id, old.import_id, old.merchant_id, old.mid, old.dba_name, old.processor, old.period,
      old.volume, old.transactions, old.original_amount, old.source_row, old.created_at) then
    raise exception 'Original residual amounts cannot be overwritten. Record a correction instead.'
      using errcode = 'P0001';
  end if;

  if (new.iso_partner_id, new.split_pct) is distinct from (old.iso_partner_id, old.split_pct)
     and old.iso_partner_id is not null then
    raise exception 'This residual is already attributed to an ISO partner and cannot be re-attributed.'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists protect_residual_lines on public.residual_lines;
create trigger protect_residual_lines before update or delete on public.residual_lines
  for each row execute function public.protect_residual_lines();

-- Corrections and the audit log are append-only.
create or replace function public.append_only()
returns trigger language plpgsql as $$
begin
  raise exception '% is append-only: rows cannot be changed or deleted.', tg_table_name
    using errcode = 'P0001';
end $$;

drop trigger if exists corrections_append_only on public.residual_corrections;
create trigger corrections_append_only before update or delete on public.residual_corrections
  for each row execute function public.append_only();
drop trigger if exists audit_append_only on public.audit_log;
create trigger audit_append_only before update or delete on public.audit_log
  for each row execute function public.append_only();

-- Imports are a permanent record too.
drop trigger if exists imports_append_only on public.residual_imports;
create trigger imports_append_only before delete on public.residual_imports
  for each row execute function public.append_only();

-- Corrections: the server decides previous_amount / author / time, never the client.
create or replace function public.prepare_correction()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_original numeric(14,2);
  v_latest   numeric(14,2);
begin
  -- Lock the line so two simultaneous corrections are applied in order.
  select original_amount into v_original
    from public.residual_lines where id = new.residual_line_id for update;
  if not found then
    raise exception 'Residual line % not found', new.residual_line_id;
  end if;

  select corrected_amount into v_latest
    from public.residual_corrections
   where residual_line_id = new.residual_line_id
   order by id desc limit 1;

  new.previous_amount := coalesce(v_latest, v_original);
  new.created_by      := auth.uid();
  new.created_at      := now();
  new.reason          := btrim(new.reason);

  if new.corrected_amount = new.previous_amount then
    raise exception 'The corrected amount is the same as the current amount.' using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists prepare_correction on public.residual_corrections;
create trigger prepare_correction before insert on public.residual_corrections
  for each row execute function public.prepare_correction();

-- Assigning an unassigned merchant to an ISO attributes its unassigned history.
create or replace function public.attribute_unassigned_lines()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.iso_partner_id is null and new.iso_partner_id is not null then
    update public.residual_lines l
       set iso_partner_id = new.iso_partner_id,
           split_pct = coalesce(new.split_pct_override,
                                (select default_split_pct from public.iso_partners where id = new.iso_partner_id), 0)
     where l.merchant_id = new.id and l.iso_partner_id is null;
  end if;
  return new;
end $$;

drop trigger if exists attribute_unassigned_lines on public.merchants;
create trigger attribute_unassigned_lines after update of iso_partner_id on public.merchants
  for each row execute function public.attribute_unassigned_lines();

-- ---------------------------------------------------------------------------
-- Audit log
-- ---------------------------------------------------------------------------
create or replace function public.write_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
begin
  -- Skip no-op updates
  if tg_op = 'UPDATE' and (v_old - 'updated_at') = (v_new - 'updated_at') then
    return null;
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, old_data, new_data)
  values (auth.uid(),
          (select email from public.profiles where id = auth.uid()),
          lower(tg_op), tg_table_name,
          coalesce(v_new ->> 'id', v_old ->> 'id'),
          v_old, v_new);
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['iso_partners', 'profiles', 'merchants', 'residual_imports', 'residual_corrections'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I
                    for each row execute function public.write_audit()', t);
  end loop;
end $$;
-- residual_lines: audit only updates (inserts are covered by the import record).
drop trigger if exists audit_residual_lines on public.residual_lines;
create trigger audit_residual_lines after update on public.residual_lines
  for each row execute function public.write_audit();

-- ---------------------------------------------------------------------------
-- Views (security_invoker => the caller's RLS applies)
-- ---------------------------------------------------------------------------
create or replace view public.residuals_view with (security_invoker = true) as
select
  l.id, l.import_id, l.merchant_id, l.mid, l.dba_name,
  l.iso_partner_id, p.name as iso_partner_name, p.code as iso_partner_code,
  l.processor, l.period, l.volume, l.transactions, l.split_pct,
  l.original_amount,
  coalesce(lc.corrected_amount, l.original_amount)                                       as current_amount,
  coalesce(lc.correction_count, 0)::int                                                  as correction_count,
  lc.last_corrected_at,
  round(coalesce(lc.corrected_amount, l.original_amount) * l.split_pct / 100, 2)         as iso_payout,
  coalesce(lc.corrected_amount, l.original_amount)
    - round(coalesce(lc.corrected_amount, l.original_amount) * l.split_pct / 100, 2)     as house_net,
  l.created_at,
  l.source_row
from public.residual_lines l
left join public.iso_partners p on p.id = l.iso_partner_id
left join lateral (
  select c.corrected_amount, c.created_at as last_corrected_at,
         (select count(*) from public.residual_corrections c2 where c2.residual_line_id = l.id) as correction_count
    from public.residual_corrections c
   where c.residual_line_id = l.id
   order by c.id desc
   limit 1
) lc on true;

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
 group by period, iso_partner_id, iso_partner_name;

-- ---------------------------------------------------------------------------
-- CSV import (atomic). Returns a JSON summary.
-- p_rows: [{ "row": 2, "mid": "...", "dba_name": "...", "volume": 1.0,
--            "transactions": 1, "amount": 1.0 }, ...]
-- ---------------------------------------------------------------------------
create or replace function public.import_residuals(
  p_file_name   text,
  p_file_sha256 text,
  p_processor   text,
  p_period      date,
  p_rows        jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_import     public.residual_imports;
  v_existing   public.residual_imports;
  v_row        jsonb;
  v_mid        text;
  v_dba        text;
  v_amount     numeric(14,2);
  v_volume     numeric(14,2);
  v_txns       integer;
  v_merchant   public.merchants;
  v_split      numeric(5,2);
  v_line_id    uuid;
  v_inserted   int := 0;
  v_dupes      int := 0;
  v_errors     int := 0;
  v_new_merch  int := 0;
  v_total      int := 0;
  v_sum        numeric(14,2) := 0;
  v_issues     jsonb := '[]'::jsonb;
  v_period     date := date_trunc('month', p_period)::date;
  v_processor  text := nullif(btrim(p_processor), '');
begin
  if not (public.is_staff() or public.is_backend()) then
    raise exception 'Only staff can import residuals.' using errcode = '42501';
  end if;
  if v_processor is null then
    raise exception 'Processor is required.';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception 'Rows must be a JSON array.';
  end if;

  -- 1) Whole-file duplicate check
  select * into v_existing from public.residual_imports where file_sha256 = lower(p_file_sha256);
  if found then
    return jsonb_build_object(
      'status', 'duplicate_file',
      'import_id', v_existing.id,
      'file_name', v_existing.file_name,
      'imported_at', v_existing.created_at,
      'message', 'This exact file was already imported. Nothing was changed.');
  end if;

  insert into public.residual_imports (file_name, file_sha256, processor, period, imported_by)
  values (p_file_name, lower(p_file_sha256), v_processor, v_period, auth.uid())
  returning * into v_import;

  -- 2) Rows
  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_total := v_total + 1;
    v_mid := nullif(btrim(v_row ->> 'mid'), '');
    v_dba := coalesce(nullif(btrim(v_row ->> 'dba_name'), ''), v_mid);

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

    select * into v_merchant from public.merchants where mid = v_mid;
    if not found then
      insert into public.merchants (mid, dba_name, processor, status)
      values (v_mid, v_dba, v_processor, 'active')
      returning * into v_merchant;
      v_new_merch := v_new_merch + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'new_merchant',
                     'message', 'New MID created as an unassigned merchant');
    end if;

    select coalesce(v_merchant.split_pct_override, p.default_split_pct, 0) into v_split
      from (select 1) x left join public.iso_partners p on p.id = v_merchant.iso_partner_id;

    insert into public.residual_lines (import_id, merchant_id, mid, dba_name, iso_partner_id, split_pct,
                                       processor, period, volume, transactions, original_amount, source_row)
    values (v_import.id, v_merchant.id, v_mid, v_dba, v_merchant.iso_partner_id, v_split,
            v_processor, v_period, v_volume, v_txns, v_amount, (v_row ->> 'row')::int)
    on conflict on constraint residual_lines_unique_month do nothing
    returning id into v_line_id;

    if v_line_id is null then
      v_dupes := v_dupes + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'duplicate',
                     'message', format('Already imported for %s / %s — skipped', v_processor, to_char(v_period, 'Mon YYYY')));
    else
      v_inserted := v_inserted + 1;
      v_sum := v_sum + v_amount;
    end if;
    v_line_id := null;
  end loop;

  update public.residual_imports
     set total_rows = v_total, inserted_rows = v_inserted, duplicate_rows = v_dupes,
         error_rows = v_errors, new_merchants = v_new_merch, inserted_amount = v_sum,
         issues = v_issues
   where id = v_import.id;

  return jsonb_build_object(
    'status', 'ok',
    'import_id', v_import.id,
    'total_rows', v_total,
    'inserted', v_inserted,
    'duplicates', v_dupes,
    'errors', v_errors,
    'new_merchants', v_new_merch,
    'inserted_amount', v_sum);
end $$;

-- ---------------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------------
alter table public.iso_partners         enable row level security;
alter table public.profiles             enable row level security;
alter table public.merchants            enable row level security;
alter table public.residual_imports     enable row level security;
alter table public.residual_lines       enable row level security;
alter table public.residual_corrections enable row level security;
alter table public.audit_log            enable row level security;

-- iso_partners
drop policy if exists iso_partners_select on public.iso_partners;
create policy iso_partners_select on public.iso_partners for select
  using (public.is_staff() or id = public.my_iso_partner_id());
drop policy if exists iso_partners_owner_write on public.iso_partners;
create policy iso_partners_owner_write on public.iso_partners for all
  using (public.is_owner()) with check (public.is_owner());

-- profiles: everyone sees themselves; staff see all; only owners change them.
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select
  using (id = auth.uid() or public.is_staff());
drop policy if exists profiles_owner_update on public.profiles;
create policy profiles_owner_update on public.profiles for update
  using (public.is_owner()) with check (public.is_owner());

-- merchants: ISO users see ONLY their own merchants (read-only).
drop policy if exists merchants_select on public.merchants;
create policy merchants_select on public.merchants for select
  using (public.is_staff() or (iso_partner_id is not null and iso_partner_id = public.my_iso_partner_id()));
drop policy if exists merchants_staff_insert on public.merchants;
create policy merchants_staff_insert on public.merchants for insert
  with check (public.is_staff());
drop policy if exists merchants_staff_update on public.merchants;
create policy merchants_staff_update on public.merchants for update
  using (public.is_staff()) with check (public.is_staff());
drop policy if exists merchants_owner_delete on public.merchants;
create policy merchants_owner_delete on public.merchants for delete
  using (public.is_owner());

-- residual_imports: staff only (writes happen through import_residuals()).
drop policy if exists imports_select on public.residual_imports;
create policy imports_select on public.residual_imports for select
  using (public.is_staff());

-- residual_lines: ISO users see only lines attributed to them. No direct writes.
drop policy if exists lines_select on public.residual_lines;
create policy lines_select on public.residual_lines for select
  using (public.is_staff() or (iso_partner_id is not null and iso_partner_id = public.my_iso_partner_id()));

-- corrections: visible with their line; staff may add (append-only).
drop policy if exists corrections_select on public.residual_corrections;
create policy corrections_select on public.residual_corrections for select
  using (public.is_staff() or exists (
    select 1 from public.residual_lines l
     where l.id = residual_line_id
       and l.iso_partner_id is not null
       and l.iso_partner_id = public.my_iso_partner_id()));
drop policy if exists corrections_staff_insert on public.residual_corrections;
create policy corrections_staff_insert on public.residual_corrections for insert
  with check (public.is_staff());

-- audit_log: staff read; writes only via trigger.
drop policy if exists audit_select on public.audit_log;
create policy audit_select on public.audit_log for select
  using (public.is_staff());

-- ---------------------------------------------------------------------------
-- Grants (explicit, so a self-hosted install behaves exactly like Supabase)
-- ---------------------------------------------------------------------------
grant usage on schema public to anon, authenticated, service_role;
revoke all on all tables in schema public from anon;
revoke all on all functions in schema public from anon;
grant select, insert, update, delete on all tables in schema public to authenticated, service_role;
grant usage, select on all sequences in schema public to authenticated, service_role;
revoke execute on function public.import_residuals(text, text, text, date, jsonb) from public;
grant execute on function public.import_residuals(text, text, text, date, jsonb) to authenticated, service_role;
grant execute on function public.my_role(), public.my_iso_partner_id(), public.is_staff(), public.is_owner(), public.is_backend()
  to authenticated, service_role;
