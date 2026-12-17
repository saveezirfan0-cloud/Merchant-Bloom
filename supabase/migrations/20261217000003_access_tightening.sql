-- =============================================================================
-- Access tightening + period close + import void + audit events.
--
--  1. Internal merchant notes move to a staff-only table (ISO users could read
--     merchants.notes through the API).
--  2. House net is hidden from ISO users at the database level.
--  3. Only the owner may move a merchant between ISOs or change its split.
--  4. Optional MFA requirement for owner/staff, enforced in the database:
--     when app_settings.require_staff_mfa is on, staff powers need an aal2 JWT.
--  5. Period close: a locked month refuses imports, corrections and voids.
--  6. Void an import: lines are flagged, never deleted; totals exclude them;
--     the same file can be re-imported after a void.
--  7. Audit events (sign-in, export, password/MFA changes) + DB rate limiter.
--  8. Least-privilege grants and the performance-advisor fixes.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 4. Settings + MFA-aware role helpers
-- ---------------------------------------------------------------------------
create table if not exists public.app_settings (
  id                boolean primary key default true check (id),
  require_staff_mfa boolean not null default false,
  updated_at        timestamptz not null default now(),
  updated_by        uuid
);
insert into public.app_settings (id) values (true) on conflict do nothing;

create or replace function public.mfa_satisfied()
returns boolean language sql stable security definer set search_path = public as $$
  select not coalesce((select require_staff_mfa from public.app_settings where id), false)
      or coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
$$;

create or replace function public.is_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('owner', 'staff'), false) and public.mfa_satisfied()
$$;

create or replace function public.is_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'owner', false) and public.mfa_satisfied()
$$;

create or replace function public.guard_app_settings()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.require_staff_mfa and not old.require_staff_mfa
     and not public.is_backend()
     and coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2' then
    raise exception 'Set up two-factor authentication on your own account before requiring it for staff.'
      using errcode = 'P0001';
  end if;
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;
drop trigger if exists guard_app_settings on public.app_settings;
create trigger guard_app_settings before update on public.app_settings
  for each row execute function public.guard_app_settings();

alter table public.app_settings enable row level security;
drop policy if exists app_settings_select on public.app_settings;
create policy app_settings_select on public.app_settings for select to authenticated using (true);
drop policy if exists app_settings_owner_update on public.app_settings;
create policy app_settings_owner_update on public.app_settings for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- ---------------------------------------------------------------------------
-- 1. Internal notes: staff only
-- ---------------------------------------------------------------------------
create table if not exists public.merchant_notes (
  merchant_id uuid primary key references public.merchants(id) on delete cascade,
  notes       text not null default '',
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);

do $$ begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'merchants' and column_name = 'notes') then
    insert into public.merchant_notes (merchant_id, notes)
    select id, notes from public.merchants where coalesce(btrim(notes), '') <> ''
    on conflict (merchant_id) do nothing;
    alter table public.merchants drop column notes;
  end if;
end $$;

create or replace function public.stamp_merchant_note()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;
drop trigger if exists stamp_merchant_note on public.merchant_notes;
create trigger stamp_merchant_note before insert or update on public.merchant_notes
  for each row execute function public.stamp_merchant_note();

alter table public.merchant_notes enable row level security;
drop policy if exists merchant_notes_staff_select on public.merchant_notes;
create policy merchant_notes_staff_select on public.merchant_notes for select to authenticated using (public.is_staff());
drop policy if exists merchant_notes_staff_insert on public.merchant_notes;
create policy merchant_notes_staff_insert on public.merchant_notes for insert to authenticated with check (public.is_staff());
drop policy if exists merchant_notes_staff_update on public.merchant_notes;
create policy merchant_notes_staff_update on public.merchant_notes for update to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- ---------------------------------------------------------------------------
-- 3. Only the owner moves money between ISOs
-- ---------------------------------------------------------------------------
create or replace function public.guard_merchant_assignment()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (new.iso_partner_id, new.split_pct_override) is distinct from (old.iso_partner_id, old.split_pct_override)
     and not public.is_owner() and not public.is_backend() then
    raise exception 'Only the owner can change which ISO a merchant belongs to or its split.'
      using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists guard_merchant_assignment on public.merchants;
create trigger guard_merchant_assignment before update on public.merchants
  for each row execute function public.guard_merchant_assignment();

-- ---------------------------------------------------------------------------
-- 5. Period close
-- ---------------------------------------------------------------------------
create table if not exists public.period_locks (
  period    date primary key check (extract(day from period) = 1),
  note      text,
  locked_by uuid,
  locked_at timestamptz not null default now()
);

create or replace function public.stamp_period_lock()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.locked_by := auth.uid();
  new.locked_at := now();
  return new;
end $$;
drop trigger if exists stamp_period_lock on public.period_locks;
create trigger stamp_period_lock before insert on public.period_locks
  for each row execute function public.stamp_period_lock();

create or replace function public.is_period_locked(p_period date)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.period_locks where period = date_trunc('month', p_period)::date)
$$;

alter table public.period_locks enable row level security;
drop policy if exists period_locks_select on public.period_locks;
create policy period_locks_select on public.period_locks for select to authenticated using (public.is_staff());
drop policy if exists period_locks_owner_insert on public.period_locks;
create policy period_locks_owner_insert on public.period_locks for insert to authenticated with check (public.is_owner());
drop policy if exists period_locks_owner_delete on public.period_locks;
create policy period_locks_owner_delete on public.period_locks for delete to authenticated using (public.is_owner());

-- ---------------------------------------------------------------------------
-- 6. Void support on imports and lines
-- ---------------------------------------------------------------------------
alter table public.residual_imports add column if not exists voided_at   timestamptz;
alter table public.residual_imports add column if not exists voided_by   uuid;
alter table public.residual_imports add column if not exists void_reason text;
alter table public.residual_lines   add column if not exists voided      boolean not null default false;

-- Uniqueness only among live (non-voided) rows, so a voided file/month can be re-imported.
alter table public.residual_imports drop constraint if exists residual_imports_file_sha256_key;
create unique index if not exists residual_imports_sha_active on public.residual_imports (file_sha256) where voided_at is null;
alter table public.residual_lines drop constraint if exists residual_lines_unique_month;
create unique index if not exists residual_lines_unique_month_active
  on public.residual_lines (merchant_id, processor, period) where not voided;

-- Lines stay immutable; the only new permitted change is voided false -> true.
create or replace function public.protect_residual_lines()
returns trigger language plpgsql set search_path = public as $$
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

  if old.voided and not new.voided then
    raise exception 'A voided residual line cannot be restored. Re-import the file instead.' using errcode = 'P0001';
  end if;

  if (new.iso_partner_id, new.split_pct) is distinct from (old.iso_partner_id, old.split_pct)
     and old.iso_partner_id is not null then
    raise exception 'This residual is already attributed to an ISO partner and cannot be re-attributed.'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

-- Corrections: refused on voided lines and in closed months.
create or replace function public.prepare_correction()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_original numeric(14,2);
  v_latest   numeric(14,2);
  v_period   date;
  v_voided   boolean;
begin
  select original_amount, period, voided into v_original, v_period, v_voided
    from public.residual_lines where id = new.residual_line_id for update;
  if not found then
    raise exception 'Residual line % not found', new.residual_line_id;
  end if;
  if v_voided then
    raise exception 'This residual belongs to a voided import and cannot be corrected.' using errcode = 'P0001';
  end if;
  if public.is_period_locked(v_period) then
    raise exception '% is closed. Ask the owner to reopen the month before correcting it.', to_char(v_period, 'Mon YYYY')
      using errcode = 'P0001';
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
  if not found then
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

-- Import: refuse closed months; duplicate checks only against live data.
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
  if jsonb_array_length(p_rows) > 20000 then
    raise exception 'Too many rows in one file (max 20,000). Split the file.' using errcode = 'P0001';
  end if;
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

  insert into public.residual_imports (file_name, file_sha256, processor, period, imported_by)
  values (p_file_name, lower(p_file_sha256), v_processor, v_period, auth.uid())
  returning * into v_import;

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
    on conflict (merchant_id, processor, period) where not voided do nothing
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
-- 2 + 6. Report views: no voided lines; house net hidden from ISO users
-- ---------------------------------------------------------------------------
drop view if exists public.period_summary;
drop view if exists public.residuals_view;

create view public.residuals_view with (security_invoker = true) as
select
  l.id, l.import_id, l.merchant_id, l.mid, l.dba_name,
  l.iso_partner_id, p.name as iso_partner_name, p.code as iso_partner_code,
  l.processor, l.period, l.volume, l.transactions, l.split_pct,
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
) lc on true
where not l.voided;

create view public.period_summary with (security_invoker = true) as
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
-- 7. Audit events + rate limiting + forced password change
-- ---------------------------------------------------------------------------
alter table public.profiles add column if not exists must_change_password boolean not null default false;

create or replace function public.log_event(p_action text, p_details jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Not signed in.' using errcode = '42501';
  end if;
  if p_action not in ('sign_in', 'sign_out', 'export', 'password_changed', 'mfa_enrolled', 'mfa_removed') then
    raise exception 'Unknown audit event %', p_action;
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()),
          p_action, 'app', auth.uid()::text, coalesce(p_details, '{}'::jsonb));
end $$;

create or replace function public.password_changed()
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'Not signed in.' using errcode = '42501';
  end if;
  update public.profiles set must_change_password = false where id = auth.uid() and must_change_password;
  perform public.log_event('password_changed', '{}'::jsonb);
end $$;

create table if not exists public.rate_limit_hits (
  id     bigint generated always as identity primary key,
  bucket text not null,
  hit_at timestamptz not null default now()
);
create index if not exists rate_limit_hits_bucket_idx on public.rate_limit_hits (bucket, hit_at desc);
alter table public.rate_limit_hits enable row level security; -- no policies: only the function below touches it

-- Returns true if the call is allowed (and records it); false when the caller is over the limit.
create or replace function public.rate_limit(p_action text, p_max int, p_window_seconds int)
returns boolean language plpgsql security definer set search_path = public as $$
declare
  v_bucket text := coalesce(auth.uid()::text, 'anon') || ':' || p_action;
  v_count  int;
begin
  delete from public.rate_limit_hits where hit_at < now() - interval '1 day';
  select count(*) into v_count from public.rate_limit_hits
   where bucket = v_bucket and hit_at > now() - make_interval(secs => p_window_seconds);
  if v_count >= p_max then
    return false;
  end if;
  insert into public.rate_limit_hits (bucket) values (v_bucket);
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- Audit triggers for the new tables
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['merchant_notes', 'period_locks', 'app_settings'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I
                    for each row execute function public.write_audit()', t);
  end loop;
end $$;

-- write_audit keys on the "id" column; merchant_notes / period_locks use other keys.
create or replace function public.write_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
begin
  if tg_op = 'UPDATE' and (v_old - 'updated_at') = (v_new - 'updated_at') then
    return null;
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, old_data, new_data)
  values (auth.uid(),
          (select email from public.profiles where id = auth.uid()),
          lower(tg_op), tg_table_name,
          coalesce(v_new ->> 'id', v_old ->> 'id', v_new ->> 'merchant_id', v_old ->> 'merchant_id',
                   v_new ->> 'period', v_old ->> 'period'),
          v_old, v_new);
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 8a. Performance advisor fixes
-- ---------------------------------------------------------------------------
create index if not exists profiles_iso_partner_idx       on public.profiles (iso_partner_id);
create index if not exists corrections_created_by_idx     on public.residual_corrections (created_by);
create index if not exists imports_imported_by_idx        on public.residual_imports (imported_by);

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = (select auth.uid()) or public.is_staff());

drop policy if exists iso_partners_owner_write on public.iso_partners;
drop policy if exists iso_partners_owner_insert on public.iso_partners;
drop policy if exists iso_partners_owner_update on public.iso_partners;
create policy iso_partners_owner_insert on public.iso_partners for insert to authenticated with check (public.is_owner());
create policy iso_partners_owner_update on public.iso_partners for update to authenticated
  using (public.is_owner()) with check (public.is_owner());
-- No delete policy: partners with history are never deleted.

-- ---------------------------------------------------------------------------
-- 8b. Least-privilege grants (RLS already blocks these; remove them anyway)
-- ---------------------------------------------------------------------------
revoke all on all tables in schema public from anon;
revoke all on all functions in schema public from anon;

revoke insert, update, delete on public.residual_lines, public.residual_imports, public.audit_log,
                                  public.rate_limit_hits from authenticated;
revoke update, delete on public.residual_corrections from authenticated;
revoke insert, delete on public.profiles from authenticated;
revoke delete on public.iso_partners, public.merchant_notes, public.app_settings from authenticated;
revoke insert on public.app_settings from authenticated;
revoke update on public.period_locks from authenticated;
revoke all on public.rate_limit_hits from authenticated;

grant select on public.app_settings, public.merchant_notes, public.period_locks to authenticated;
grant insert, update on public.merchant_notes to authenticated;
grant update on public.app_settings to authenticated;
grant insert, delete on public.period_locks to authenticated;
grant select, insert, update, delete on public.app_settings, public.merchant_notes, public.period_locks,
                                         public.rate_limit_hits to service_role;
grant select on public.residuals_view, public.period_summary to authenticated, service_role;

-- Functions: trigger functions are never called directly.
revoke execute on function
  public.guard_app_settings(), public.stamp_merchant_note(), public.guard_merchant_assignment(),
  public.stamp_period_lock(), public.protect_residual_lines(), public.prepare_correction(), public.write_audit()
from public, anon, authenticated;

revoke execute on function public.mfa_satisfied(), public.is_period_locked(date),
  public.void_import(uuid, text), public.log_event(text, jsonb), public.password_changed(),
  public.rate_limit(text, int, int), public.is_staff(), public.is_owner(),
  public.import_residuals(text, text, text, date, jsonb)
from public, anon;
grant execute on function public.mfa_satisfied(), public.is_period_locked(date),
  public.void_import(uuid, text), public.log_event(text, jsonb), public.password_changed(),
  public.rate_limit(text, int, int), public.is_staff(), public.is_owner(),
  public.import_residuals(text, text, text, date, jsonb)
to authenticated, service_role;
