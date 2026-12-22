-- =============================================================================
-- V5.3 options and close-out
--   A6 fixed per-item payouts and staff as payees (paid once, reversed once)
--   C1 comparisons, C2 schedule audit, C5 portfolio workspace, C6 portals,
--   C7 replay, C8 cost by location, C9 daily figures, C10 continuity,
--   C4b lookups, C4d calendar, C4e voice notes, PDF extraction records
--   Final audit privacy rules and the extended restore manifest.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Staff as payees + fixed amount per item
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['split_rule_steps', 'line_allocations', 'payee_periods', 'payee_documents', 'payee_bank_accounts', 'payout_items'] loop
    execute format('alter table public.%I drop constraint if exists %I', t, t || '_payee_kind_check');
    execute format('alter table public.%I add constraint %I check (payee_kind in (''iso'', ''referral'', ''staff''))', t, t || '_payee_kind_check');
  end loop;
end $$;
alter table public.statement_exceptions drop constraint if exists statement_exceptions_kind_check;
alter table public.statement_exceptions add constraint statement_exceptions_kind_check check (kind in
  ('unknown_account', 'ambiguous_account', 'missing_assignment', 'zero_split', 'missing_row', 'ambiguous_change', 'missing_expected_mid', 'layout_change', 'partial_month', 'fixed_shortfall'));
alter table public.split_rule_steps drop constraint if exists split_rule_steps_basis_check;
alter table public.split_rule_steps add constraint split_rule_steps_basis_check check (basis in ('remainder', 'original', 'per_item'));
alter table public.split_rule_steps add column if not exists rate numeric(12,4);
alter table public.split_rule_steps drop constraint if exists per_item_needs_rate;
alter table public.split_rule_steps add constraint per_item_needs_rate check ((basis = 'per_item') = (rate is not null));

create or replace function public.rule_steps_json(p_rule_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('seq', seq, 'payee_kind', payee_kind, 'payee_id', payee_id,
                                               'pct', pct, 'basis', basis, 'rate', rate) order by seq), '[]'::jsonb)
    from public.split_rule_steps where rule_id = p_rule_id
$$;

create or replace function public.compute_split(p_amount numeric, p_steps jsonb, p_items integer)
returns jsonb language plpgsql immutable set search_path = public as $$
declare v_left numeric(14,2) := p_amount; v_step jsonb; v_share numeric(14,2); v_out jsonb := '[]'::jsonb;
begin
  for v_step in select s from jsonb_array_elements(coalesce(p_steps, '[]'::jsonb)) s order by (s ->> 'seq')::int loop
    v_share := round(case v_step ->> 'basis' when 'per_item' then coalesce(p_items, 0) * coalesce((v_step ->> 'rate')::numeric, 0)
                                             when 'original' then p_amount * (v_step ->> 'pct')::numeric / 100
                                             else v_left * (v_step ->> 'pct')::numeric / 100 end, 2);
    v_left := v_left - v_share;
    v_out := v_out || jsonb_build_object('seq', (v_step ->> 'seq')::int, 'payee_kind', v_step ->> 'payee_kind', 'payee_id', v_step ->> 'payee_id', 'amount', v_share);
  end loop;
  return jsonb_build_object('amount', p_amount, 'allocations', v_out, 'retained', v_left, 'over_allocated', v_left < 0 and p_amount > 0);
end $$;
create or replace function public.compute_split(p_amount numeric, p_steps jsonb)
returns jsonb language sql immutable set search_path = public as $$ select public.compute_split(p_amount, p_steps, null) $$;

drop function if exists public.preview_split(numeric, uuid, jsonb);
create or replace function public.preview_split(p_amount numeric, p_rule_id uuid default null, p_steps jsonb default null, p_items integer default 0)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_staff() then
    raise exception 'Only staff can preview split rules.' using errcode = '42501';
  end if;
  if p_rule_id is not null and not exists (select 1 from public.split_rules where id = p_rule_id) then
    raise exception 'Rule not found.';
  end if;
  return public.compute_split(p_amount, coalesce(p_steps, public.rule_steps_json(p_rule_id)), p_items);
end $$;
revoke execute on function public.preview_split(numeric, uuid, jsonb, integer) from public, anon;
grant execute on function public.preview_split(numeric, uuid, jsonb, integer) to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.allocate_period(p_processor_id uuid, p_period date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_line   record;
  v_rule   record;
  v_amount numeric(14,2);
  v_calc   jsonb;
  v_alloc  jsonb;
  v_posted int := 0;
  v_held   int := 0;
  v_steps  jsonb;
begin
  if not public.is_owner() or not (public.is_private_owner() or public.processor_is_open(p_processor_id)) then
    raise exception 'Only the owner posts allocations.' using errcode = '42501';
  end if;
  for v_line in
    select l.* from public.residual_lines l
     where l.processor_id = p_processor_id and l.period = date_trunc('month', p_period)::date
       and not l.voided and not l.held and l.published_at is not null
       and not exists (select 1 from public.line_allocations a where a.residual_line_id = l.id)
  loop
    select * into v_rule from public.rule_for_line(v_line.id);
    continue when v_rule.rule_id is null;
    if v_rule.partial and v_rule.partial_month = 'hold' then
      if not exists (select 1 from public.statement_exceptions where residual_line_id = v_line.id and kind = 'partial_month' and status = 'open') then
        insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
        values (v_line.processor_id, v_line.period, v_line.import_id, v_line.id, v_line.merchant_id, v_line.mid, 'partial_month',
                v_line.original_amount, jsonb_build_object('rule_id', v_rule.rule_id));
      end if;
      v_held := v_held + 1;
      continue;
    end if;
    select coalesce((select corrected_amount from public.residual_corrections where residual_line_id = v_line.id
                      order by id desc limit 1), v_line.original_amount) into v_amount;
    v_steps := public.rule_steps_json(v_rule.rule_id);
    v_calc := public.compute_split(v_amount, v_steps, v_line.transactions);
    -- A fixed per-item payout with no item count, or bigger than the income, waits for the owner.
    if v_steps @> '[{"basis":"per_item"}]'
       and (v_line.transactions is null or ((v_calc ->> 'retained')::numeric < 0 and v_amount >= 0)) then
      if not exists (select 1 from public.statement_exceptions where residual_line_id = v_line.id and kind = 'fixed_shortfall' and status = 'open') then
        insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
        values (v_line.processor_id, v_line.period, v_line.import_id, v_line.id, v_line.merchant_id, v_line.mid, 'fixed_shortfall', v_line.original_amount,
                jsonb_build_object('rule_id', v_rule.rule_id, 'items', v_line.transactions, 'gap', -(v_calc ->> 'retained')::numeric));
      end if;
      v_held := v_held + 1;
      continue;
    end if;
    for v_alloc in select * from jsonb_array_elements(v_calc -> 'allocations') loop
      insert into public.line_allocations (residual_line_id, rule_id, seq, payee_kind, payee_id, period, base_amount, amount)
      values (v_line.id, v_rule.rule_id, (v_alloc ->> 'seq')::int, v_alloc ->> 'payee_kind', (v_alloc ->> 'payee_id')::uuid,
              v_line.period, v_amount, (v_alloc ->> 'amount')::numeric);
    end loop;
    v_posted := v_posted + 1;
  end loop;
  return jsonb_build_object('lines_allocated', v_posted, 'partial_month_held', v_held);
end $function$;

-- Item-level fixed payouts: a success pays once, a confirmed reversal takes it back once.
create table if not exists public.item_rates (
  id              uuid primary key default gen_random_uuid(),
  program_id      uuid not null references public.programs(id),
  merchant_id     uuid references public.merchants(id),
  payee_kind      text not null check (payee_kind in ('iso', 'referral', 'staff')),
  payee_id        uuid not null,
  rate            numeric(12,4) not null check (rate > 0),
  effective_from  date not null,
  effective_to    date,
  created_by      uuid references public.profiles(id) default auth.uid(),
  created_at      timestamptz not null default now(),
  check (effective_to is null or effective_to >= effective_from)
);
create index if not exists item_rates_program_idx on public.item_rates (program_id);
create index if not exists item_rates_merchant_idx on public.item_rates (merchant_id);
create index if not exists item_rates_created_by_idx on public.item_rates (created_by);

create table if not exists public.item_events (
  id            bigint generated always as identity primary key,
  processor_id  uuid not null references public.processors(id),
  item_ref      text not null,
  mid           text not null,
  merchant_id   uuid references public.merchants(id),
  status        text not null check (status in ('success', 'failed', 'declined', 'pending', 'reversed', 'partial_refund')),
  amount        numeric(14,2),
  occurred_on   date not null,
  source        text not null default 'file' check (source in ('file', 'api')),
  result        text not null check (result in ('paid', 'recorded', 'reversed', 'held')),
  note          text,
  created_by    uuid references public.profiles(id),
  created_at    timestamptz not null default now(),
  unique (processor_id, item_ref, status)
);
create index if not exists item_events_merchant_idx on public.item_events (merchant_id);
create index if not exists item_events_created_by_idx on public.item_events (created_by);

create table if not exists public.item_payouts (
  id           bigint generated always as identity primary key,
  event_id     bigint not null references public.item_events(id),
  rate_id      uuid not null references public.item_rates(id),
  merchant_id  uuid references public.merchants(id),
  payee_kind   text not null,
  payee_id     uuid not null,
  period       date not null,
  amount       numeric(14,2) not null,
  reverses     bigint unique references public.item_payouts(id),
  created_at   timestamptz not null default now(),
  unique (event_id, rate_id)
);
create index if not exists item_payouts_payee_idx on public.item_payouts (payee_kind, payee_id, period);
create index if not exists item_payouts_rate_idx on public.item_payouts (rate_id);
create index if not exists item_payouts_merchant_idx on public.item_payouts (merchant_id);
drop trigger if exists item_payouts_append_only on public.item_payouts;
create trigger item_payouts_append_only before update or delete on public.item_payouts for each row execute function public.append_only();

create or replace function public.import_items(p_processor_id uuid, p_rows jsonb, p_source text default 'file')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_m public.merchants; v_n int; v_event bigint; v_status text; v_on date; v_period date; x record; v_paid int; v_result text; v_note text;
  c_new int := 0; c_dup int := 0; c_held int := 0; c_paid numeric := 0; c_err int := 0;
begin
  if not (public.is_backend() or public.is_private_owner() or (public.is_staff() and public.processor_is_open(p_processor_id))) then
    raise exception 'Processor not found.'; end if;
  if jsonb_array_length(p_rows) > 20000 then raise exception 'Too many rows (max 20,000).' using errcode = 'P0001'; end if;
  perform pg_advisory_xact_lock(hashtext('mb-items:' || p_processor_id));
  for r in select * from jsonb_array_elements(p_rows) loop
    v_status := lower(btrim(r ->> 'status'));
    begin v_on := (r ->> 'date')::date; exception when others then v_on := null; end;
    if coalesce(btrim(r ->> 'item'), '') = '' or v_on is null or v_status is null
       or v_status not in ('success', 'failed', 'declined', 'pending', 'reversed', 'partial_refund') then c_err := c_err + 1; continue; end if;
    if exists (select 1 from public.item_events where processor_id = p_processor_id and item_ref = btrim(r ->> 'item') and status = v_status) then c_dup := c_dup + 1; continue; end if;
    select count(*) into v_n from public.merchants where processor_id = p_processor_id and mid = btrim(r ->> 'mid') and merged_into is null;
    v_m := null;
    if v_n = 1 then select * into v_m from public.merchants where processor_id = p_processor_id and mid = btrim(r ->> 'mid') and merged_into is null; end if;
    v_result := 'recorded'; v_note := null;
    if v_status = 'success' and v_m.id is null then v_result := 'held'; v_note := 'Unknown account';
    elsif v_status = 'partial_refund' then v_result := 'held'; v_note := 'Partial refund: the fixed payout stays until a full reversal is confirmed';
    elsif v_status = 'reversed' and not exists (select 1 from public.item_payouts p join public.item_events e on e.id = p.event_id
            where e.processor_id = p_processor_id and e.item_ref = btrim(r ->> 'item') and e.status = 'success') then
      v_result := 'held'; v_note := 'No paid item to reverse'; end if;
    insert into public.item_events (processor_id, item_ref, mid, merchant_id, status, amount, occurred_on, source, result, note, created_by)
    values (p_processor_id, btrim(r ->> 'item'), btrim(r ->> 'mid'), v_m.id, v_status, nullif(r ->> 'amount', '')::numeric, v_on, p_source, v_result, v_note, auth.uid())
    returning id into v_event;
    c_new := c_new + 1;
    v_period := date_trunc('month', v_on)::date;
    if public.is_period_locked(v_period) then v_period := public.next_open_period(v_period); end if;
    if v_status = 'success' and v_result = 'recorded' then
      v_paid := 0;
      for x in select distinct on (payee_kind, payee_id) * from public.item_rates i
                where i.program_id = v_m.program_id and (i.merchant_id is null or i.merchant_id = v_m.id) and v_on between i.effective_from and coalesce(i.effective_to, 'infinity')
                order by payee_kind, payee_id, (merchant_id is not null) desc, effective_from desc loop
        insert into public.item_payouts (event_id, rate_id, merchant_id, payee_kind, payee_id, period, amount) values (v_event, x.id, v_m.id, x.payee_kind, x.payee_id, v_period, round(x.rate, 2));
        c_paid := c_paid + round(x.rate, 2); v_paid := v_paid + 1;
      end loop;
      if v_paid = 0 then v_result := 'held'; v_note := 'No approved rate for this account'; else v_result := 'paid'; end if;
      update public.item_events set result = v_result, note = v_note where id = v_event;
    elsif v_status = 'reversed' and v_result = 'recorded' then
      for x in select p.* from public.item_payouts p join public.item_events e on e.id = p.event_id
                where e.processor_id = p_processor_id and e.item_ref = btrim(r ->> 'item') and e.status = 'success' loop
        insert into public.item_payouts (event_id, rate_id, merchant_id, payee_kind, payee_id, period, amount, reverses)
        values (v_event, x.rate_id, x.merchant_id, x.payee_kind, x.payee_id, v_period, -x.amount, x.id) on conflict (reverses) do nothing;
        c_paid := c_paid - x.amount;
      end loop;
      update public.item_events set result = 'reversed' where id = v_event;
    end if;
    if v_result = 'held' then c_held := c_held + 1; end if;
  end loop;
  return jsonb_build_object('new', c_new, 'duplicates', c_dup, 'held', c_held, 'errors', c_err, 'net_payout', c_paid);
end $$;

CREATE OR REPLACE FUNCTION public.payee_earnings(p_kind text, p_payee_id uuid, p_period date)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when public.is_owner() or public.is_backend() or (public.is_staff() and p_kind <> 'staff')
                   or (p_kind = 'staff' and p_payee_id = auth.uid())
                   or (p_kind = 'iso' and p_payee_id = public.my_iso_partner_id())
                   or (p_kind = 'referral' and p_payee_id = public.my_referral_partner_id()) then
         coalesce((select sum(v.iso_payout) from public.residuals_view v
                    join public.residual_lines l on l.id = v.id
                   where p_kind = 'iso' and v.iso_partner_id = p_payee_id and v.period = date_trunc('month', p_period)::date
                     and not l.held and l.published_at is not null
                     and not exists (select 1 from public.line_allocations a where a.residual_line_id = l.id)), 0)
       + coalesce((select sum(a.amount) from public.line_allocations a
                    join public.residual_lines l on l.id = a.residual_line_id
                   where a.payee_kind = p_kind and a.payee_id = p_payee_id and a.period = date_trunc('month', p_period)::date
                     and not l.voided), 0)
       + coalesce((select sum(j.partner_delta) from public.line_adjustments j
                   where p_kind = 'iso' and j.iso_partner_id = p_payee_id and j.status = 'approved'
                     and j.to_period = date_trunc('month', p_period)::date), 0)
       + coalesce((select sum(i.amount) from public.item_payouts i
                   where i.payee_kind = p_kind and i.payee_id = p_payee_id and i.period = date_trunc('month', p_period)::date), 0)
  end
$function$;

drop policy if exists line_allocations_select on public.line_allocations;
create policy line_allocations_select on public.line_allocations for select to authenticated
  using ((public.is_staff() and public.staff_can_see_line(residual_line_id) and (payee_kind <> 'staff' or payee_id = (select auth.uid()) or public.is_owner()))
         or (payee_kind = 'iso' and payee_id = public.my_iso_partner_id() and public.line_is_public(residual_line_id)));
drop policy if exists payee_periods_select on public.payee_periods;
create policy payee_periods_select on public.payee_periods for select to authenticated
  using ((public.is_staff() and (payee_kind <> 'staff' or payee_id = (select auth.uid()) or public.is_owner()))
         or (payee_kind = 'iso' and payee_id = public.my_iso_partner_id()) or (payee_kind = 'referral' and payee_id = public.my_referral_partner_id()));

-- A person sees only a neutral reference and the approved amount of their own commission.
create or replace function public.my_commissions()
returns table (period date, earned numeric, paid numeric, references_ text[])
language sql stable security definer set search_path = public as $$
  select p.period, p.payable, coalesce(sum(t.amount) filter (where t.outcome = 'confirmed'), 0), array_remove(array_agg(t.reference), null)
    from public.payee_periods p
    left join public.payout_items i on i.payee_kind = 'staff' and i.payee_id = p.payee_id and i.period = p.period
    left join public.payout_transfers t on t.item_id = i.id
   where p.payee_kind = 'staff' and p.payee_id = auth.uid() and public.is_staff()
   group by p.period, p.payable order by p.period desc
$$;

-- ---------------------------------------------------------------------------
-- C1 comparisons (calculated in the browser; only the owner who made one sees it)
-- ---------------------------------------------------------------------------
create table if not exists public.comparisons (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(btrim(name)) > 1),
  inputs      jsonb not null,
  results     jsonb not null,
  complete    boolean not null default false,
  created_by  uuid not null references public.profiles(id) default auth.uid(),
  created_at  timestamptz not null default now()
);
create index if not exists comparisons_created_by_idx on public.comparisons (created_by);

-- C2 contract audit: what was billed against what was agreed
create table if not exists public.schedule_audits (
  id              uuid primary key default gen_random_uuid(),
  processor_id    uuid not null references public.processors(id),
  item            text not null check (length(btrim(item)) > 1),
  period          date not null,
  units           numeric(16,4) not null check (units >= 0),
  billed_rate     numeric(14,6) not null,
  contract_rate   numeric(14,6) not null,
  share_pct       numeric(6,3) not null default 100 check (share_pct between 0 and 100),
  difference      numeric(14,2) generated always as (round(units * (billed_rate - contract_rate), 2)) stored,
  exposure        numeric(14,2) generated always as (round(units * (billed_rate - contract_rate) * share_pct / 100, 2)) stored,
  source_ref      text not null check (length(btrim(source_ref)) > 1),
  status          text not null default 'open' check (status in ('open', 'disputed', 'settled', 'dismissed')),
  note            text,
  created_by      uuid references public.profiles(id) default auth.uid(),
  created_at      timestamptz not null default now()
);
create index if not exists schedule_audits_processor_idx on public.schedule_audits (processor_id);
create index if not exists schedule_audits_created_by_idx on public.schedule_audits (created_by);
create table if not exists public.audit_recoveries (
  id           bigint generated always as identity primary key,
  audit_id     uuid not null references public.schedule_audits(id),
  amount       numeric(14,2) not null check (amount > 0),
  received_on  date not null,
  reference    text not null check (length(btrim(reference)) > 1),
  created_by   uuid references public.profiles(id) default auth.uid(),
  created_at   timestamptz not null default now(),
  unique (audit_id, reference)
);
create index if not exists audit_recoveries_created_by_idx on public.audit_recoveries (created_by);
create or replace function public.check_recovery()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_left numeric;
begin
  select a.exposure - coalesce((select sum(amount) from public.audit_recoveries where audit_id = a.id), 0) into v_left from public.schedule_audits a where a.id = new.audit_id for update;
  if new.amount > v_left then raise exception 'Only % is still open on this item.', v_left using errcode = 'P0001'; end if;
  return new;
end $$;
drop trigger if exists check_recovery on public.audit_recoveries;
create trigger check_recovery before insert on public.audit_recoveries for each row execute function public.check_recovery();

-- C5 portfolio acquisition: a separate workspace that never touches live accounts
create table if not exists public.portfolios (
  id            uuid primary key default gen_random_uuid(),
  name          text not null check (length(btrim(name)) > 1),
  asking_price  numeric(14,2) not null check (asking_price > 0),
  attrition_pct numeric(6,3) not null default 1.5 check (attrition_pct between 0 and 100),
  monthly_cost  numeric(14,2) not null default 0,
  notes         text,
  created_by    uuid not null references public.profiles(id) default auth.uid(),
  created_at    timestamptz not null default now()
);
create index if not exists portfolios_created_by_idx on public.portfolios (created_by);
create table if not exists public.portfolio_accounts (
  id                bigint generated always as identity primary key,
  portfolio_id      uuid not null references public.portfolios(id) on delete cascade,
  mid               text not null,
  dba_name          text not null,
  monthly_residual  numeric(14,2) not null,
  verified          boolean not null default false,
  transfer_right    boolean not null default false,
  evidence          text,
  unique (portfolio_id, mid)
);

-- C6 merchant self-service, partner lead form, partner branding
alter table public.profiles add column if not exists merchant_id uuid references public.merchants(id);
create index if not exists profiles_merchant_idx on public.profiles (merchant_id);
alter table public.profiles drop constraint if exists merchant_users_need_merchant;
alter table public.profiles add constraint merchant_users_need_merchant check ((coalesce(role::text, '') = 'merchant') = (merchant_id is not null));
alter table public.iso_partners add column if not exists brand_name text;
alter table public.iso_partners add column if not exists brand_color text check (brand_color ~ '^#[0-9a-fA-F]{6}$');
alter table public.leads add column if not exists review_status text not null default 'none' check (review_status in ('none', 'waiting', 'accepted'));

create or replace function public.my_merchant_id()
returns uuid language sql stable security definer set search_path = public as $$
  select p.merchant_id from public.profiles p where p.id = auth.uid() and p.active and p.role::text = 'merchant' and public.merchant_is_public(p.merchant_id)
$$;

-- What a merchant may see about itself. No residuals, splits, cost or partner names.
create or replace function public.my_merchant_portal()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v uuid := public.my_merchant_id(); m public.merchants;
begin
  if v is null then return null; end if;
  select * into m from public.merchants where id = v;
  return jsonb_build_object('dba_name', m.dba_name, 'mid', m.mid, 'status', m.status, 'city', m.city, 'state', m.state,
    'brand', (select jsonb_build_object('name', i.brand_name, 'color', i.brand_color) from public.iso_partners i where i.id = m.iso_partner_id and i.brand_name is not null),
    'activity', (select coalesce(jsonb_agg(jsonb_build_object('period', x.period, 'volume', x.v, 'transactions', x.t) order by x.period desc), '[]')
                   from (select l.period, sum(l.volume) v, sum(l.transactions) t from public.residual_lines l
                          where l.merchant_id = v and not l.voided and not l.held and l.published_at is not null group by l.period order by l.period desc limit 12) x),
    'terminals', (select coalesce(jsonb_agg(jsonb_build_object('serial', t.serial, 'model', t.model, 'status', t.status)), '[]') from public.terminals t where t.merchant_id = v),
    'requests', (select coalesce(jsonb_agg(jsonb_build_object('ref', c.ref, 'subject', c.subject, 'status', c.status, 'created_at', c.created_at) order by c.created_at desc), '[]')
                   from public.cases c where c.merchant_id = v and c.created_by = auth.uid()));
end $$;

create or replace function public.merchant_request(p_kind text, p_subject text, p_body text)
returns text language plpgsql security definer set search_path = public as $$
declare v uuid := public.my_merchant_id(); v_ref text; v_owner uuid;
begin
  if v is null then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_kind not in ('support', 'dispute', 'equipment') then raise exception 'Choose a type.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_subject, ''))) < 3 then raise exception 'Add a short subject.' using errcode = 'P0001'; end if;
  if not public.rate_limit('merchant_request', 10, 3600) then raise exception 'Too many requests in a short time. Try again later.' using errcode = 'P0001'; end if;
  select coalesce(case_owner, (select id from public.profiles where role = 'owner' and active order by is_designated_owner desc limit 1)) into v_owner from public.ops_settings where id;
  insert into public.cases (kind, subject, description, merchant_id, assigned_to, due_at, source) values (p_kind, left(btrim(p_subject), 200), left(btrim(p_body), 4000), v, v_owner, null, 'partner') returning ref into v_ref;
  return v_ref;
end $$;

-- A partner proposes a lead. Pricing, split and credit are decided by staff afterwards.
create or replace function public.submit_partner_lead(p_dba text, p_contact text, p_email text, p_phone text, p_notes text)
returns text language plpgsql security definer set search_path = public as $$
declare v_iso uuid := public.my_iso_partner_id(); v_ref uuid := public.my_referral_partner_id(); v_lead uuid;
begin
  if v_iso is null and v_ref is null then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_dba, ''))) < 2 then raise exception 'Enter the business name.' using errcode = 'P0001'; end if;
  if not public.rate_limit('partner_lead', 20, 3600) then raise exception 'Too many leads in a short time. Try again later.' using errcode = 'P0001'; end if;
  insert into public.leads (dba_name, contact_name, contact_email, contact_phone, notes, source, review_status, iso_partner_id)
  values (left(btrim(p_dba), 200), left(p_contact, 200), left(lower(p_email), 200), left(p_phone, 50), left(p_notes, 2000), case when v_iso is not null then 'ISO partner form' else 'Referral partner form' end, 'waiting', v_iso)
  returning id into v_lead;
  if v_ref is not null then
    insert into public.referral_claims (lead_id, referral_partner_id, note, created_by) values (v_lead, v_ref, 'Submitted through the partner portal', auth.uid());
  end if;
  perform public.raise_alert('lead-review:' || v_lead, 'lead_review', 'info', 'staff', null, 'New partner lead to review: ' || left(btrim(p_dba), 100), null, '/leads/' || v_lead);
  return 'R-' || upper(substr(md5(v_lead::text), 1, 8));
end $$;

create or replace function public.accept_partner_lead(p_lead_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() or not (public.is_private_owner() or public.lead_is_public(p_lead_id)) then raise exception 'Lead not found.'; end if;
  update public.leads set review_status = 'accepted', assigned_to = coalesce(assigned_to, auth.uid()) where id = p_lead_id and review_status = 'waiting';
  update public.alerts set resolved_at = now() where dedupe_key = 'lead-review:' || p_lead_id and resolved_at is null;
end $$;

create or replace function public.my_submitted_leads()
returns table (ref text, dba_name text, stage text, review_status text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select 'R-' || upper(substr(md5(l.id::text), 1, 8)), l.dba_name, l.stage, l.review_status, l.created_at
    from public.leads l where l.created_by = auth.uid() and (public.my_iso_partner_id() is not null or public.my_referral_partner_id() is not null) order by l.created_at desc limit 100
$$;

-- ---------------------------------------------------------------------------
-- C7 replay: other terms on closed months. Reads only.
-- ---------------------------------------------------------------------------
create or replace function public.replay_terms(p_periods date[], p_steps jsonb, p_iso_partner_id uuid default null)
returns table (period date, merchant_id uuid, mid text, dba_name text, partner text, base numeric, actual_shares numeric, replay_shares numeric, actual_retained numeric, replay_retained numeric, difference numeric)
language plpgsql stable security definer set search_path = public as $$
declare v date;
begin
  if not public.is_owner() then raise exception 'Only the owner can replay terms.' using errcode = '42501'; end if;
  if cardinality(p_periods) = 0 or cardinality(p_periods) > 12 then raise exception 'Choose 1 to 12 months.' using errcode = 'P0001'; end if;
  foreach v in array p_periods loop
    if not public.is_period_locked(v) then raise exception '% is not closed. Replay uses closed months only.', to_char(v, 'Mon YYYY') using errcode = 'P0001'; end if;
  end loop;
  return query
  select r.period, r.merchant_id, l.mid, l.dba_name, i.name, r.gross, r.shares, r.gross - c.kept, r.retained, c.kept, c.kept - r.retained
    from unnest(p_periods) q(p) cross join lateral public.retained_lines(q.p, (q.p + interval '1 month - 1 day')::date) r
    join public.residual_lines l on l.id = r.line_id left join public.iso_partners i on i.id = l.iso_partner_id
    cross join lateral (select (public.compute_split(r.gross, p_steps, l.transactions) ->> 'retained')::numeric kept) c
   where p_iso_partner_id is null or l.iso_partner_id = p_iso_partner_id
   order by r.period, l.dba_name;
end $$;

-- C8 what each location leaves after serving it
create or replace function public.location_contribution(p_from date, p_to date)
returns table (merchant_id uuid, mid text, dba_name text, location_name text, retained numeric, service_cost numeric, contribution numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return query
  select m.id, m.mid, m.dba_name, m.location_name, coalesce(r.k, 0), coalesce(e.c, 0), coalesce(r.k, 0) - coalesce(e.c, 0)
    from public.merchants m
    left join (select l.merchant_id id, sum(l.retained) k from public.retained_lines(p_from, p_to) l group by 1) r on r.id = m.id
    left join (select b.merchant_id id, sum(b.amount) c from public.business_expenses b where b.voided_at is null and b.kind = 'service' and b.incurred_on between p_from and p_to group by 1) e on e.id = m.id
   where (r.id is not null or e.id is not null) and (public.is_private_owner() or public.merchant_is_public(m.id))
   order by 7, m.dba_name;
end $$;

-- C9 expected / accepted / received, side by side and never summed
create or replace function public.daily_figures(p_period date)
returns table (processor_id uuid, processor text, expected numeric, accepted numeric, received numeric, gap numeric, task_open boolean)
language plpgsql stable security definer set search_path = public as $$
declare v date := date_trunc('month', p_period)::date;
begin
  if not public.is_owner() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return query
  select p.id, p.name,
         (select r.control_total from public.residual_imports r where r.processor_id = p.id and r.period = v and r.voided_at is null and r.control_total is not null order by r.created_at limit 1),
         (select coalesce(sum(x.current_amount), 0) from public.residuals_view x where x.processor_id = p.id and x.period = v and not x.held and x.published_at is not null),
         (select sum(d.amount) from public.deposits d where d.processor_id = p.id and d.period = v),
         (select coalesce(sum(x.current_amount), 0) from public.residuals_view x where x.processor_id = p.id and x.period = v and not x.held and x.published_at is not null)
           - (select sum(d.amount) from public.deposits d where d.processor_id = p.id and d.period = v),
         exists (select 1 from public.tasks t where t.status = 'open' and t.title like 'Deposit gap: ' || p.name || ' ' || to_char(v, 'Mon YYYY') || '%')
    from public.processors p
   where (public.is_private_owner() or p.visibility = 'open') and exists (select 1 from public.residual_imports r where r.processor_id = p.id and r.period = v and r.voided_at is null)
   order by p.name;
end $$;

-- C10 continuity
create table if not exists public.continuity_contacts (
  id            bigint generated always as identity primary key,
  area          text not null check (length(btrim(area)) > 1),
  primary_name  text not null,
  standby_name  text not null,
  how_to_reach  text not null,
  instructions  text,
  created_by    uuid references public.profiles(id) default auth.uid(),
  created_at    timestamptz not null default now()
);
create index if not exists continuity_contacts_by_idx on public.continuity_contacts (created_by);
create or replace function public.continuity_impact(p_processor_id uuid, p_absent uuid)
returns table (merchant_id uuid, mid text, dba_name text, assignee text, alternate text, open_cases bigint, fallback text)
language sql stable security definer set search_path = public as $$
  select m.id, m.mid, m.dba_name, public.person_name(m.assigned_to),
         case when m.assigned_to is null or m.assigned_to = p_absent then
           public.person_name(coalesce((select a.backup_to from public.staff_absences a where a.profile_id = p_absent order by a.id desc limit 1), (select backup_person from public.ops_settings where id),
                                       (select id from public.profiles where role = 'owner' and active order by is_designated_owner desc limit 1))) end,
         (select count(*) from public.cases c where c.merchant_id = m.id and c.status in ('open', 'waiting')), r.fallback
    from public.merchants m left join public.connection_routes r on r.program_id = m.program_id
   where m.status = 'active' and m.merged_into is null and (p_processor_id is null or m.processor_id = p_processor_id) and (p_processor_id is not null or m.assigned_to = p_absent)
     and public.staff_can_see_merchant(m.id)
   order by m.dba_name
$$;

-- C4b processor lookups (only for programs with confirmed read-only access)
create table if not exists public.processor_lookups (
  id          bigint generated always as identity primary key,
  case_id     uuid not null references public.cases(id) on delete cascade,
  program_id  uuid not null references public.programs(id),
  result      jsonb not null,
  as_of       timestamptz not null default now(),
  created_by  uuid references public.profiles(id)
);
create index if not exists processor_lookups_case_idx on public.processor_lookups (case_id);
create index if not exists processor_lookups_program_idx on public.processor_lookups (program_id);
create index if not exists processor_lookups_by_idx on public.processor_lookups (created_by);

-- C4e voice notes: transcript in, proposed task out, a person confirms
create table if not exists public.voice_notes (
  id          bigint generated always as identity primary key,
  profile_id  uuid not null references public.profiles(id) default auth.uid(),
  transcript  text not null check (length(btrim(transcript)) > 2),
  proposed    jsonb not null default '{}'::jsonb,
  status      text not null default 'proposed' check (status in ('proposed', 'accepted', 'discarded')),
  task_id     uuid references public.tasks(id),
  created_at  timestamptz not null default now()
);
create index if not exists voice_notes_profile_idx on public.voice_notes (profile_id);
create index if not exists voice_notes_task_idx on public.voice_notes (task_id);

-- PDF: values read locally in the browser, each with its page, each checked by the owner
create table if not exists public.pdf_extractions (
  id           uuid primary key default gen_random_uuid(),
  file_name    text not null,
  file_sha256  text not null check (file_sha256 ~ '^[0-9a-f]{64}$'),
  pages        int not null check (pages > 0),
  used_ocr     boolean not null default false,
  fields       jsonb not null,
  missing      text[] not null default '{}',
  supersedes   uuid references public.pdf_extractions(id),
  status       text not null default 'draft' check (status in ('draft', 'verified')),
  created_by   uuid not null references public.profiles(id) default auth.uid(),
  created_at   timestamptz not null default now(),
  verified_at  timestamptz
);
create index if not exists pdf_extractions_by_idx on public.pdf_extractions (created_by);
create index if not exists pdf_extractions_supersedes_idx on public.pdf_extractions (supersedes);
create or replace function public.guard_pdf_extraction()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'UPDATE' and old.status = 'verified' then raise exception 'A verified schedule cannot change. Upload the amendment as a new one.' using errcode = 'P0001'; end if;
  if new.status = 'verified' then
    if exists (select 1 from jsonb_array_elements(new.fields) f where not coalesce((f ->> 'verified')::boolean, false)) or cardinality(new.missing) > 0 then
      raise exception 'Check every value and settle the missing ones first.' using errcode = 'P0001'; end if;
    new.verified_at := now();
  end if;
  return new;
end $$;
drop trigger if exists guard_pdf_extraction on public.pdf_extractions;
create trigger guard_pdf_extraction before insert or update on public.pdf_extractions for each row execute function public.guard_pdf_extraction();

-- ADMIN: who can see what, and what left the system
create or replace function public.access_overview()
returns table (profile_id uuid, full_name text, email text, role text, active boolean, designated boolean, scope text, program_grants bigint, vault_reviewer boolean, last_sign_in timestamptz, exports_90d bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return query
  select p.id, p.full_name, p.email, p.role::text, p.active, p.is_designated_owner,
         coalesce((select name from public.iso_partners where id = p.iso_partner_id), (select name from public.referral_partners where id = p.referral_partner_id),
                  case when p.merchant_id is not null then (select dba_name from public.merchants where id = p.merchant_id and public.staff_can_see_merchant(id)) end, 'Company'),
         case when public.is_private_owner() then (select count(*) from public.program_grants g where g.profile_id = p.id and g.revoked_at is null) end,
         exists (select 1 from public.vault_reviewers r where r.profile_id = p.id),
         (select max(a.created_at) from public.audit_log a where a.actor_id = p.id and a.action = 'sign_in'),
         (select count(*) from public.audit_log a where a.actor_id = p.id and a.action = 'export' and a.created_at > now() - interval '90 days')
    from public.profiles p order by p.active desc, p.role, p.email;
end $$;

-- New logins: accountant and merchant roles come from the owner's invitation only.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_role public.app_role; v_partner uuid; v_referral uuid; v_merchant uuid;
begin
  begin
    v_role := nullif(new.raw_app_meta_data ->> 'role', '')::public.app_role;
  exception when invalid_text_representation then
    v_role := null;
  end;
  if v_role = 'iso' then
    select id into v_partner from public.iso_partners where code = upper(new.raw_app_meta_data ->> 'iso_partner_code');
    if v_partner is null then v_role := null; end if;
  elsif v_role::text = 'referral' then
    select id into v_referral from public.referral_partners where code = upper(new.raw_app_meta_data ->> 'referral_partner_code');
    if v_referral is null then v_role := null; end if;
  elsif v_role::text = 'merchant' then
    select id into v_merchant from public.merchants where id::text = new.raw_app_meta_data ->> 'merchant_id';
    if v_merchant is null then v_role := null; end if;
  end if;
  insert into public.profiles (id, email, full_name, role, iso_partner_id, referral_partner_id, merchant_id)
  values (new.id, coalesce(new.email, ''), coalesce(new.raw_app_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'full_name'), v_role, v_partner, v_referral, v_merchant)
  on conflict (id) do nothing;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- Final audit rules + restore manifest
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.audit_row_is_private(p_table text, p_row jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    when 'cases' then
      return coalesce((p_row ->> 'private')::boolean, false) or not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid);
    when 'ai_drafts' then
      return coalesce((select c.private or not public.merchant_is_public(c.merchant_id) from public.cases c where c.id = (p_row ->> 'case_id')::uuid), true);
    when 'meetings', 'item_rates' then
      return not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid)
          or (p_row ->> 'lead_id' is not null and not public.lead_is_public((p_row ->> 'lead_id')::uuid))
          or (p_row ->> 'program_id' is not null and not public.program_is_public((p_row ->> 'program_id')::uuid));
    when 'agreements', 'migration_items', 'legacy_totals' then
      return not public.merchant_is_public(nullif(p_row ->> 'merchant_id', '')::uuid)
          or (p_row ->> 'processor_id' is not null and not public.processor_is_open((p_row ->> 'processor_id')::uuid));
    when 'connection_routes' then
      return not public.program_is_public((p_row ->> 'program_id')::uuid);
    when 'vault_documents' then
      return coalesce((p_row ->> 'private')::boolean, true);
    when 'line_questions' then
      return not public.line_is_public(nullif(p_row ->> 'residual_line_id', '')::uuid);
    -- Owner-only money, analysis and private configuration.
    when 'business_expenses', 'comparisons', 'schedule_audits', 'audit_recoveries', 'portfolios', 'portfolio_accounts', 'pdf_extractions',
         'processor_lookups', 'ops_settings' then
      return true;
    else
      return false;
  end case;
end $function$;

CREATE OR REPLACE FUNCTION public.write_audit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  -- File names in the vault can identify people; signatures and codes are never in audited tables.
  if tg_table_name = 'vault_documents' then
    v_old := v_old - 'file_name';
    v_new := v_new - 'file_name';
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
end $function$;

CREATE OR REPLACE FUNCTION public.data_manifest()
 RETURNS TABLE(table_name text, row_count bigint, content_hash text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t text;
begin
  if not (public.is_private_owner() or public.is_backend()) then
    raise exception 'Only the designated owner can run the restore check.' using errcode = '42501';
  end if;
  foreach t in array array[
    'iso_partners', 'referral_partners', 'processors', 'programs', 'processor_name_history', 'program_grants',
    'legal_entities', 'business_owners', 'merchants', 'merchant_contacts', 'terminals', 'merchant_notes',
    'residual_imports', 'residual_import_files', 'import_layouts', 'residual_lines', 'residual_corrections',
    'correction_requests', 'merchant_change_requests', 'statement_exceptions', 'period_locks',
    'leads', 'lead_stage_events', 'referral_claims', 'tasks', 'owner_comments', 'owner_comment_versions',
    'split_rules', 'split_rule_steps', 'line_allocations', 'line_adjustments', 'payee_periods', 'deposits',
    'payee_documents', 'payee_bank_accounts', 'payout_batches', 'payout_items', 'payout_transfers',
    'pricing_schedules',
    'cases', 'case_events', 'staff_absences', 'meetings', 'agreements', 'connection_routes', 'mailbox_accounts', 'mailbox_messages', 'ai_drafts', 'agreement_templates', 'signing_envelopes', 'signing_events', 'vault_documents', 'vault_blobs', 'business_expenses', 'line_questions', 'migration_batches', 'migration_items', 'legacy_totals', 'parallel_closes', 'rehearsals', 'item_rates', 'item_events', 'item_payouts', 'comparisons', 'schedule_audits', 'audit_recoveries', 'portfolios', 'portfolio_accounts', 'continuity_contacts', 'pdf_extractions',
    'audit_log']
  loop
    return query execute format(
      'select %L::text, count(*), coalesce(md5(string_agg(md5(x::text), '''' order by md5(x::text))), md5(''''))
         from public.%I x', t, t);
  end loop;
end $function$;

-- ---------------------------------------------------------------------------
-- RLS, audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['item_rates', 'item_events', 'item_payouts', 'comparisons', 'schedule_audits', 'audit_recoveries', 'portfolios', 'portfolio_accounts', 'continuity_contacts',
                           'processor_lookups', 'voice_notes', 'pdf_extractions'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  foreach t in array array['item_rates', 'comparisons', 'schedule_audits', 'audit_recoveries', 'portfolios', 'portfolio_accounts', 'continuity_contacts', 'processor_lookups', 'pdf_extractions'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function public.write_audit()', t);
  end loop;
end $$;
create policy item_rates_select on public.item_rates for select to authenticated using (public.is_owner() and (public.is_private_owner() or public.program_is_public(program_id)));
create policy item_rates_insert on public.item_rates for insert to authenticated with check (public.is_owner() and (public.is_private_owner() or public.program_is_public(program_id)));
create policy item_rates_update on public.item_rates for update to authenticated using (public.is_owner() and (public.is_private_owner() or public.program_is_public(program_id)));
grant select, insert, update (effective_to) on public.item_rates to authenticated;
create policy item_events_select on public.item_events for select to authenticated using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id) and public.merchant_is_public(merchant_id)));
grant select on public.item_events to authenticated;
create policy item_payouts_select on public.item_payouts for select to authenticated using (public.is_owner() and (public.is_private_owner() or public.merchant_is_public(merchant_id)));
grant select on public.item_payouts to authenticated;

create policy comparisons_own on public.comparisons for all to authenticated using (public.is_owner() and created_by = (select auth.uid())) with check (public.is_owner() and created_by = (select auth.uid()));
grant select, insert, delete on public.comparisons to authenticated;
create policy schedule_audits_owner on public.schedule_audits for all to authenticated
  using (public.is_owner() and (public.is_private_owner() or public.processor_is_open(processor_id))) with check (public.is_owner() and (public.is_private_owner() or public.processor_is_open(processor_id)));
grant select, insert, update (status, note) on public.schedule_audits to authenticated;
create policy audit_recoveries_owner on public.audit_recoveries for all to authenticated
  using (exists (select 1 from public.schedule_audits a where a.id = audit_id)) with check (exists (select 1 from public.schedule_audits a where a.id = audit_id));
grant select, insert on public.audit_recoveries to authenticated;
create policy portfolios_own on public.portfolios for all to authenticated using (public.is_owner() and created_by = (select auth.uid())) with check (public.is_owner() and created_by = (select auth.uid()));
grant select, insert, update, delete on public.portfolios to authenticated;
create policy portfolio_accounts_own on public.portfolio_accounts for all to authenticated
  using (exists (select 1 from public.portfolios p where p.id = portfolio_id)) with check (exists (select 1 from public.portfolios p where p.id = portfolio_id));
grant select, insert, update, delete on public.portfolio_accounts to authenticated;
create policy continuity_contacts_select on public.continuity_contacts for select to authenticated using (public.is_staff());
create policy continuity_contacts_owner on public.continuity_contacts for insert to authenticated with check (public.is_owner());
create policy continuity_contacts_owner_delete on public.continuity_contacts for delete to authenticated using (public.is_owner());
grant select, insert, delete on public.continuity_contacts to authenticated;
create policy processor_lookups_select on public.processor_lookups for select to authenticated using (public.case_visible(case_id) and (public.is_private_owner() or public.program_is_public(program_id)));
grant select on public.processor_lookups to authenticated;
create policy voice_notes_own on public.voice_notes for all to authenticated using (profile_id = (select auth.uid()) and public.is_staff()) with check (profile_id = (select auth.uid()) and public.is_staff());
grant select, insert, update on public.voice_notes to authenticated;
create policy pdf_extractions_own on public.pdf_extractions for all to authenticated using (public.is_owner() and created_by = (select auth.uid())) with check (public.is_owner() and created_by = (select auth.uid()));
grant select, insert, update on public.pdf_extractions to authenticated;
grant usage on all sequences in schema public to service_role;

revoke execute on function public.check_recovery(), public.guard_pdf_extraction(), public.rule_steps_json(uuid) from public, anon, authenticated;
do $$
declare f text;
begin
  foreach f in array array['compute_split(numeric, jsonb, integer)', 'import_items(uuid, jsonb, text)', 'my_commissions()', 'my_merchant_id()', 'my_merchant_portal()', 'merchant_request(text, text, text)',
     'submit_partner_lead(text, text, text, text, text)', 'accept_partner_lead(uuid)', 'my_submitted_leads()', 'replay_terms(date[], jsonb, uuid)', 'location_contribution(date, date)', 'daily_figures(date)',
     'continuity_impact(uuid, uuid)', 'access_overview()'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;

-- Nothing in the application is callable by a signed-out visitor.
revoke execute on function public.payee_earnings(text, uuid, date), public.compute_split(numeric, jsonb), public.allocate_weighted(numeric, numeric[]),
  public.tier_cost(numeric, jsonb), public.tier_cost_all_volume(numeric, jsonb), public.txn_fee(numeric, numeric, numeric, numeric) from public, anon;
grant execute on function public.payee_earnings(text, uuid, date), public.compute_split(numeric, jsonb), public.allocate_weighted(numeric, numeric[]),
  public.tier_cost(numeric, jsonb), public.tier_cost_all_volume(numeric, jsonb), public.txn_fee(numeric, numeric, numeric, numeric) to authenticated, service_role;
