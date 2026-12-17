-- =============================================================================
-- Owner approvals, MFA for every role, multiple residual lines per MID/month.
--
--  1. Staff PROPOSE corrections; only the owner approves (or rejects with a
--     reason). Nothing changes a residual or payout until approved.
--  2. Staff PROPOSE ISO / split changes on a merchant; only the owner approves.
--     Staff can't create a merchant with a split override either.
--  3. Owner can require two-factor for EVERY role (ISO partners included),
--     enforced in RLS: an ISO session without aal2 sees nothing.
--  4. Residual lines carry a line type, so one MID can legitimately have
--     several lines in a month (e.g. residual + monthly fee + adjustment)
--     while repeat / re-exported files are still caught as duplicates.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 3. MFA for all roles
-- ---------------------------------------------------------------------------
alter table public.app_settings add column if not exists require_mfa_all boolean not null default false;

create or replace function public.mfa_satisfied()
returns boolean language sql stable security definer set search_path = public as $$
  select not coalesce((select require_staff_mfa or require_mfa_all from public.app_settings where id), false)
      or coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
$$;

create or replace function public.iso_mfa_satisfied()
returns boolean language sql stable security definer set search_path = public as $$
  select not coalesce((select require_mfa_all from public.app_settings where id), false)
      or coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
$$;

create or replace function public.my_iso_partner_id()
returns uuid language sql stable security definer set search_path = public as $$
  select iso_partner_id from public.profiles
   where id = auth.uid() and active and role = 'iso' and public.iso_mfa_satisfied()
$$;

create or replace function public.guard_app_settings()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if ((new.require_staff_mfa and not old.require_staff_mfa) or (new.require_mfa_all and not old.require_mfa_all))
     and not public.is_backend()
     and coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2' then
    raise exception 'Set up two-factor authentication on your own account before requiring it.'
      using errcode = 'P0001';
  end if;
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- 4. Line types
-- ---------------------------------------------------------------------------
alter table public.residual_lines add column if not exists line_type text not null default 'residual';
alter table public.residual_lines drop constraint if exists residual_lines_line_type_check;
alter table public.residual_lines add constraint residual_lines_line_type_check
  check (line_type = lower(btrim(line_type)) and length(line_type) between 1 and 60);

create unique index if not exists residual_lines_unique_line_active
  on public.residual_lines (merchant_id, processor, period, line_type) where not voided;
drop index if exists public.residual_lines_unique_month_active;

create or replace function public.protect_residual_lines()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Residual lines are permanent and cannot be deleted. Record a correction instead.'
      using errcode = 'P0001';
  end if;

  if (new.id, new.import_id, new.merchant_id, new.mid, new.dba_name, new.processor, new.period, new.line_type,
      new.volume, new.transactions, new.original_amount, new.source_row, new.created_at)
     is distinct from
     (old.id, old.import_id, old.merchant_id, old.mid, old.dba_name, old.processor, old.period, old.line_type,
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
  v_type       text;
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
    v_mid  := nullif(btrim(v_row ->> 'mid'), '');
    v_dba  := coalesce(nullif(btrim(v_row ->> 'dba_name'), ''), v_mid);
    v_type := left(lower(coalesce(nullif(btrim(regexp_replace(v_row ->> 'line_type', '\s+', ' ', 'g')), ''), 'residual')), 60);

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
                                       processor, period, line_type, volume, transactions, original_amount, source_row)
    values (v_import.id, v_merchant.id, v_mid, v_dba, v_merchant.iso_partner_id, v_split,
            v_processor, v_period, v_type, v_volume, v_txns, v_amount, (v_row ->> 'row')::int)
    on conflict (merchant_id, processor, period, line_type) where not voided do nothing
    returning id into v_line_id;

    if v_line_id is null then
      v_dupes := v_dupes + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'duplicate',
                     'message', format('Already imported for %s / %s%s — skipped', v_processor, to_char(v_period, 'Mon YYYY'),
                                       case when v_type <> 'residual' then ' / ' || v_type else '' end));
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

-- Report view gains line_type (appended, so dependants keep working).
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
  case when public.is_staff() then
    coalesce(lc.corrected_amount, l.original_amount)
      - round(coalesce(lc.corrected_amount, l.original_amount) * l.split_pct / 100, 2)
  end                                                                                    as house_net,
  l.created_at,
  l.source_row,
  l.line_type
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

-- ---------------------------------------------------------------------------
-- 1. Correction requests: staff propose, owner decides
-- ---------------------------------------------------------------------------
create table if not exists public.correction_requests (
  id               bigint generated always as identity primary key,
  residual_line_id uuid not null references public.residual_lines(id),
  amount_at_request numeric(14,2) not null,
  proposed_amount  numeric(14,2) not null,
  reason           text not null check (length(btrim(reason)) >= 3),
  status           text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_by     uuid references public.profiles(id),
  requested_at     timestamptz not null default now(),
  decided_by       uuid references public.profiles(id),
  decided_at       timestamptz,
  decision_note    text,
  correction_id    bigint references public.residual_corrections(id)
);
create unique index if not exists correction_requests_one_pending
  on public.correction_requests (residual_line_id) where status = 'pending';
create index if not exists correction_requests_status_idx on public.correction_requests (status, requested_at desc);
create index if not exists correction_requests_requested_by_idx on public.correction_requests (requested_by);
create index if not exists correction_requests_decided_by_idx on public.correction_requests (decided_by);
create index if not exists correction_requests_correction_idx on public.correction_requests (correction_id);

alter table public.correction_requests enable row level security;
drop policy if exists correction_requests_staff_select on public.correction_requests;
create policy correction_requests_staff_select on public.correction_requests for select to authenticated
  using (public.is_staff());

-- Corrections themselves: only the owner writes them (directly, or by approving a request).
drop policy if exists corrections_staff_insert on public.residual_corrections;
drop policy if exists corrections_owner_insert on public.residual_corrections;
create policy corrections_owner_insert on public.residual_corrections for insert to authenticated
  with check (public.is_owner());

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
  if not found then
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
  if not found then
    raise exception 'Request not found.';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'This request was already %.', v_req.status using errcode = 'P0001';
  end if;
  if not p_approve and length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Give a reason for rejecting (it is shown to staff and kept in the audit log).' using errcode = 'P0001';
  end if;

  if p_approve then
    -- The correction is written as the owner; prepare_correction enforces locks/voids and sets previous_amount.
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

create or replace function public.cancel_correction_request(p_request_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.correction_requests set status = 'cancelled', decided_by = auth.uid(), decided_at = now()
   where id = p_request_id and status = 'pending'
     and (requested_by = auth.uid() or public.is_owner())
     and public.is_staff();
  if not found then
    raise exception 'Only the person who proposed it (or the owner) can withdraw a pending request.' using errcode = '42501';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 2. Merchant ISO / split change requests
-- ---------------------------------------------------------------------------
create table if not exists public.merchant_change_requests (
  id                     bigint generated always as identity primary key,
  merchant_id            uuid not null references public.merchants(id) on delete cascade,
  change_iso             boolean not null default false,
  old_iso_partner_id     uuid references public.iso_partners(id),
  new_iso_partner_id     uuid references public.iso_partners(id),
  change_split           boolean not null default false,
  old_split_pct_override numeric(5,2),
  new_split_pct_override numeric(5,2) check (new_split_pct_override between 0 and 100),
  reason                 text not null check (length(btrim(reason)) >= 3),
  status                 text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_by           uuid references public.profiles(id),
  requested_at           timestamptz not null default now(),
  decided_by             uuid references public.profiles(id),
  decided_at             timestamptz,
  decision_note          text,
  check (change_iso or change_split)
);
create unique index if not exists merchant_change_requests_one_pending
  on public.merchant_change_requests (merchant_id) where status = 'pending';
create index if not exists merchant_change_requests_status_idx on public.merchant_change_requests (status, requested_at desc);
create index if not exists merchant_change_requests_requested_by_idx on public.merchant_change_requests (requested_by);
create index if not exists merchant_change_requests_decided_by_idx on public.merchant_change_requests (decided_by);
create index if not exists merchant_change_requests_old_iso_idx on public.merchant_change_requests (old_iso_partner_id);
create index if not exists merchant_change_requests_new_iso_idx on public.merchant_change_requests (new_iso_partner_id);

alter table public.merchant_change_requests enable row level security;
drop policy if exists merchant_change_requests_staff_select on public.merchant_change_requests;
create policy merchant_change_requests_staff_select on public.merchant_change_requests for select to authenticated
  using (public.is_staff());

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
  if not found then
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
  if not found then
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

create or replace function public.cancel_merchant_change(p_request_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.merchant_change_requests set status = 'cancelled', decided_by = auth.uid(), decided_at = now()
   where id = p_request_id and status = 'pending'
     and (requested_by = auth.uid() or public.is_owner())
     and public.is_staff();
  if not found then
    raise exception 'Only the person who proposed it (or the owner) can withdraw a pending request.' using errcode = '42501';
  end if;
end $$;

-- Staff can't create a merchant with a split override, and only the owner changes ISO / split later.
create or replace function public.guard_merchant_assignment()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.is_owner() or public.is_backend() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.split_pct_override is not null then
      raise exception 'Only the owner can set a split override. Create the merchant, then propose the split.'
        using errcode = '42501';
    end if;
  elsif (new.iso_partner_id, new.split_pct_override) is distinct from (old.iso_partner_id, old.split_pct_override) then
    raise exception 'Only the owner can change which ISO a merchant belongs to or its split. Propose the change instead.'
      using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists guard_merchant_assignment on public.merchants;
create trigger guard_merchant_assignment before insert or update on public.merchants
  for each row execute function public.guard_merchant_assignment();

-- ---------------------------------------------------------------------------
-- Audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['correction_requests', 'merchant_change_requests'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I
                    for each row execute function public.write_audit()', t);
  end loop;
end $$;

revoke all on public.correction_requests, public.merchant_change_requests from anon, authenticated;
grant select on public.correction_requests, public.merchant_change_requests to authenticated;
grant all on public.correction_requests, public.merchant_change_requests to service_role;
grant select on public.residuals_view, public.period_summary to authenticated, service_role;

revoke execute on function public.guard_merchant_assignment(), public.protect_residual_lines(), public.guard_app_settings()
  from public, anon, authenticated;

revoke execute on function public.iso_mfa_satisfied(), public.mfa_satisfied(), public.my_iso_partner_id(),
  public.request_correction(uuid, numeric, text), public.decide_correction(bigint, boolean, text),
  public.cancel_correction_request(bigint),
  public.request_merchant_change(uuid, boolean, uuid, boolean, numeric, text),
  public.decide_merchant_change(bigint, boolean, text), public.cancel_merchant_change(bigint),
  public.import_residuals(text, text, text, date, jsonb)
from public, anon;
grant execute on function public.iso_mfa_satisfied(), public.mfa_satisfied(), public.my_iso_partner_id(),
  public.request_correction(uuid, numeric, text), public.decide_correction(bigint, boolean, text),
  public.cancel_correction_request(bigint),
  public.request_merchant_change(uuid, boolean, uuid, boolean, numeric, text),
  public.decide_merchant_change(bigint, boolean, text), public.cancel_merchant_change(bigint),
  public.import_residuals(text, text, text, date, jsonb)
to authenticated, service_role;
