-- =============================================================================
-- Contract rules from the V5.3 brief that the earlier migrations did not cover
--   A6  Staff never share a loss; a share can be based on what is left after the
--       fixed payment; steps can end at an exact time; lines can carry the time
--       they were earned, so a mid-month change splits by date instead of holding.
--   A6  Fixed-payout programs: no staff commission. An employee who brought the
--       account in is paid as its referrer, on recorded terms only.
--   A5  Pooled monthly cost by program, owner savings, unconfirmed tier method.
--   A7  Independent contract check (E, S, D). An open gap blocks payout approval.
--   Fix A line held by a rule no longer pays the partner's default split.
-- =============================================================================

alter table public.statement_exceptions drop constraint if exists statement_exceptions_kind_check;
alter table public.statement_exceptions add constraint statement_exceptions_kind_check check (kind in
  ('unknown_account', 'ambiguous_account', 'missing_assignment', 'zero_split', 'missing_row', 'ambiguous_change', 'missing_expected_mid', 'layout_change', 'partial_month', 'fixed_shortfall', 'missing_terms'));

alter table public.programs add column if not exists fixed_payout boolean not null default false;
-- Every account needs its own approved terms: no partner default, no rule inherited from other accounts.
alter table public.programs add column if not exists needs_terms boolean not null default false;
alter table public.merchants add column if not exists originated_by uuid references public.profiles(id);
create index if not exists merchants_originated_by_idx on public.merchants (originated_by);
alter table public.residual_lines add column if not exists earned_at timestamptz;

alter table public.split_rule_steps drop constraint if exists split_rule_steps_basis_check;
alter table public.split_rule_steps add constraint split_rule_steps_basis_check check (basis in ('remainder', 'original', 'after_fixed', 'per_item'));
alter table public.split_rule_steps add column if not exists as_referrer boolean not null default false;
alter table public.split_rule_steps add column if not exists ends_at timestamptz;
alter table public.split_rule_steps drop constraint if exists as_referrer_is_staff;
alter table public.split_rule_steps add constraint as_referrer_is_staff check (not as_referrer or payee_kind = 'staff');

-- Only the owner records who brought an account in.
create or replace function public.guard_originated_by()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.originated_by is distinct from (case when tg_op = 'UPDATE' then old.originated_by end)
     and not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner records who brought an account in.' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists guard_originated_by on public.merchants;
create trigger guard_originated_by before insert or update of originated_by on public.merchants
  for each row execute function public.guard_originated_by();

-- "2026-11-10", "11/10/2026 14:30" (business time) or a full timestamp with an offset.
create or replace function public.parse_earned_at(p text)
returns timestamptz language sql stable set search_path = public as $$
  select case when nullif(btrim(p), '') is null then null
              when btrim(p) ~ ':\d\d.*(Z|[+-]\d\d(:?\d\d)?)$' then btrim(p)::timestamptz
              else btrim(p)::timestamp at time zone 'America/New_York' end
$$;

-- ---------------------------------------------------------------------------
-- The split itself
-- ---------------------------------------------------------------------------
create or replace function public.compute_split(p_amount numeric, p_steps jsonb, p_items integer)
returns jsonb language plpgsql immutable set search_path = public as $$
declare v_left numeric(14,2) := p_amount; v_pool numeric(14,2); v_base numeric(14,2); v_step jsonb; v_share numeric(14,2); v_out jsonb := '[]'::jsonb;
begin
  select p_amount - coalesce(sum(round(coalesce(p_items, 0) * coalesce((s ->> 'rate')::numeric, 0), 2)), 0) into v_pool
    from jsonb_array_elements(coalesce(p_steps, '[]'::jsonb)) s where s ->> 'basis' = 'per_item';
  for v_step in select s from jsonb_array_elements(coalesce(p_steps, '[]'::jsonb)) s order by (s ->> 'seq')::int loop
    v_base := case v_step ->> 'basis' when 'original' then p_amount when 'after_fixed' then v_pool else v_left end;
    v_share := round(case when v_step ->> 'basis' = 'per_item' then coalesce(p_items, 0) * coalesce((v_step ->> 'rate')::numeric, 0)
                          -- A loss is shared with the partner, never taken from a person's pay.
                          when v_step ->> 'payee_kind' = 'staff' and (v_base <= 0 or v_left <= 0) then 0
                          else v_base * (v_step ->> 'pct')::numeric / 100 end, 2);
    v_left := v_left - v_share;
    v_out := v_out || jsonb_build_object('seq', (v_step ->> 'seq')::int, 'payee_kind', v_step ->> 'payee_kind', 'payee_id', v_step ->> 'payee_id', 'amount', v_share);
  end loop;
  return jsonb_build_object('amount', p_amount, 'allocations', v_out, 'retained', v_left, 'over_allocated', v_left < 0 and p_amount > 0);
end $$;

create or replace function public.rule_steps_json(p_rule_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('seq', seq, 'payee_kind', payee_kind, 'payee_id', payee_id, 'pct', pct, 'basis', basis,
                                               'rate', rate, 'as_referrer', as_referrer, 'ends_at', ends_at) order by seq), '[]'::jsonb)
    from public.split_rule_steps where rule_id = p_rule_id
$$;

create or replace function public.check_split_rule()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_rule  uuid := coalesce(new.rule_id, old.rule_id);
  v_r     public.split_rules;
  v_steps jsonb := public.rule_steps_json(v_rule);
begin
  select * into v_r from public.split_rules where id = v_rule;
  if (public.compute_split(100, v_steps) ->> 'over_allocated')::boolean
     and length(btrim(coalesce(v_r.over_allocation_reason, ''))) < 3 then
    raise exception 'These steps pay out more than 100%% of the amount. The owner must record a reason to allow it.' using errcode = 'P0001';
  end if;
  if exists (select 1 from jsonb_array_elements(v_steps) s where (s ->> 'as_referrer')::boolean)
     and exists (select 1 from jsonb_array_elements(v_steps) s where s ->> 'payee_kind' = 'referral') then
    raise exception 'One account has one referrer. Choose the outside partner or the employee, not both.' using errcode = 'P0001';
  end if;
  if exists (select 1 from jsonb_array_elements(v_steps) s where s ->> 'payee_kind' = 'staff' and not (s ->> 'as_referrer')::boolean)
     and exists (select 1 from public.merchants m join public.programs g on g.id = m.program_id where m.id = v_r.merchant_id and g.fixed_payout) then
    raise exception 'This program pays a fixed amount per item. It has no staff commission.' using errcode = 'P0001';
  end if;
  return null;
end $$;

create or replace function public.guard_item_rate()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.payee_kind = 'staff' and exists (select 1 from public.programs where id = new.program_id and fixed_payout) then
    raise exception 'This program pays a fixed amount per item. It has no staff commission.' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists guard_item_rate on public.item_rates;
create trigger guard_item_rate before insert on public.item_rates for each row execute function public.guard_item_rate();

-- With an earning time the rule of that day applies. Without one, a mid-month change is partial.
create or replace function public.rule_for_line(p_line_id uuid)
returns table (rule_id uuid, partial boolean, partial_month text)
language sql stable security definer set search_path = public as $$
  select r.id,
         d.day is null and (r.effective_from > l.period or coalesce(r.effective_to, 'infinity') < (l.period + interval '1 month - 1 day')::date),
         r.partial_month
    from public.residual_lines l
    cross join lateral (select (l.earned_at at time zone 'America/New_York')::date as day) d
    join public.split_rules r
      on r.active
     and (r.merchant_id = l.merchant_id or (r.merchant_id is null and r.iso_partner_id = l.iso_partner_id))
     and r.effective_from <= coalesce(d.day, (l.period + interval '1 month - 1 day')::date)
     and coalesce(r.effective_to, 'infinity') >= coalesce(d.day, l.period)
   where l.id = p_line_id
   order by (r.merchant_id is not null) desc, r.effective_from desc
   limit 1
$$;

create or replace function public.hold_line(p_line public.residual_lines, p_kind text, p_details jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
  values (p_line.processor_id, p_line.period, p_line.import_id, p_line.id, p_line.merchant_id, p_line.mid, p_kind, p_line.original_amount, p_details);
  update public.residual_lines set held = true where id = p_line.id;
end $$;
revoke execute on function public.hold_line(public.residual_lines, text, jsonb) from public, anon, authenticated;

create or replace function public.line_lacks_terms(p_line_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select (g.fixed_payout and r.id is null) or (g.needs_terms and r.merchant_id is null)
                     from public.residual_lines l join public.merchants m on m.id = l.merchant_id join public.programs g on g.id = coalesce(l.program_id, m.program_id)
                     left join lateral public.rule_for_line(l.id) x on true left join public.split_rules r on r.id = x.rule_id
                    where l.id = p_line_id and m.iso_partner_id is not null), false)
$$;
revoke execute on function public.line_lacks_terms(uuid) from public, anon, authenticated;

create or replace function public.allocate_period(p_processor_id uuid, p_period date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_line   public.residual_lines;
  v_rule   record;
  v_fixed  boolean;
  v_origin uuid;
  v_amount numeric(14,2);
  v_calc   jsonb;
  v_alloc  jsonb;
  v_steps  jsonb;
  v_month_end timestamptz;
  v_posted int := 0;
  v_held   int := 0;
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
    select g.fixed_payout, m.originated_by into v_fixed, v_origin
      from public.merchants m left join public.programs g on g.id = m.program_id where m.id = v_line.merchant_id;
    v_steps := public.rule_steps_json(v_rule.rule_id);
    if coalesce(v_fixed, false) and (
         exists (select 1 from jsonb_array_elements(v_steps) s where s ->> 'payee_kind' = 'staff' and not (s ->> 'as_referrer')::boolean)
         or (v_origin is not null and not exists (select 1 from jsonb_array_elements(v_steps) s where (s ->> 'as_referrer')::boolean and (s ->> 'payee_id')::uuid = v_origin))) then
      perform public.hold_line(v_line, 'missing_terms', jsonb_build_object('rule_id', v_rule.rule_id, 'reason', 'Fixed-payout program: record the referral terms, staff commission does not apply'));
      v_held := v_held + 1;
      continue;
    end if;
    if public.line_lacks_terms(v_line.id) then
      perform public.hold_line(v_line, 'missing_terms', jsonb_build_object('reason', 'This program needs terms approved for the account itself'));
      v_held := v_held + 1;
      continue;
    end if;
    continue when v_rule.rule_id is null;
    if v_rule.partial and v_rule.partial_month = 'hold' then
      perform public.hold_line(v_line, 'partial_month', jsonb_build_object('rule_id', v_rule.rule_id));
      v_held := v_held + 1;
      continue;
    end if;
    -- A step that ended: before the cutoff it pays, after it does not, undated in between waits.
    v_month_end := (v_line.period + interval '1 month')::timestamp at time zone 'America/New_York';
    if exists (select 1 from jsonb_array_elements(v_steps) s where (s ->> 'ends_at') is not null
                and case when v_line.earned_at is null then (s ->> 'ends_at')::timestamptz > v_line.period::timestamp at time zone 'America/New_York' and (s ->> 'ends_at')::timestamptz < v_month_end
                         -- Only a day is known, and the step ended during that day.
                         else (v_line.earned_at at time zone 'America/New_York')::time = '00:00'
                              and ((s ->> 'ends_at')::timestamptz at time zone 'America/New_York')::date = (v_line.earned_at at time zone 'America/New_York')::date
                              and (s ->> 'ends_at')::timestamptz > v_line.earned_at end) then
      perform public.hold_line(v_line, 'partial_month', jsonb_build_object('rule_id', v_rule.rule_id, 'reason', 'A payee ended during this period and the line has no exact earning time'));
      v_held := v_held + 1;
      continue;
    end if;
    select coalesce(jsonb_agg(s), '[]') into v_steps from jsonb_array_elements(v_steps) s
     where (s ->> 'ends_at') is null or coalesce(v_line.earned_at, v_month_end - interval '1 second') < (s ->> 'ends_at')::timestamptz;
    select coalesce((select corrected_amount from public.residual_corrections where residual_line_id = v_line.id
                      order by id desc limit 1), v_line.original_amount) into v_amount;
    v_calc := public.compute_split(v_amount, v_steps, v_line.transactions);
    -- A fixed per-item payout with no item count, or bigger than the income, waits for the owner.
    if v_steps @> '[{"basis":"per_item"}]'
       and (v_line.transactions is null or ((v_calc ->> 'retained')::numeric < 0 and v_amount >= 0)) then
      perform public.hold_line(v_line, 'fixed_shortfall', jsonb_build_object('rule_id', v_rule.rule_id, 'items', v_line.transactions, 'gap', -(v_calc ->> 'retained')::numeric));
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
end $$;

-- Lines an earlier version flagged but kept paying at the default split.
update public.residual_lines l set held = true
 where not l.held and not l.voided and exists (select 1 from public.statement_exceptions e where e.residual_line_id = l.id
   and e.kind in ('partial_month', 'fixed_shortfall') and e.status in ('open', 'rejected'))
   and not exists (select 1 from public.line_allocations a where a.residual_line_id = l.id);

-- ---------------------------------------------------------------------------
-- A5 Pricing: unconfirmed method, monthly pool, owner savings
-- ---------------------------------------------------------------------------
alter table public.pricing_schedules drop constraint if exists pricing_schedules_mode_check;
alter table public.pricing_schedules add constraint pricing_schedules_mode_check check (mode in ('marginal', 'all_volume', 'flat', 'pct_fixed', 'unconfirmed'));

-- A schedule with a reference rate is the owner's real cost: staff do not see that it exists.
drop policy if exists pricing_schedules_select on public.pricing_schedules;
create policy pricing_schedules_select on public.pricing_schedules for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id) and public.program_is_public(program_id)
                                       and (reference_rate is null or public.is_owner())));
create or replace view public.pricing_schedules_view as
  select id, name, processor_id, program_id, mode, bands, flat_rate, pct, fixed_fee, min_fee,
         case when public.is_owner() then reference_rate else null::numeric end as reference_rate, effective_from, effective_to, created_at
    from public.pricing_schedules
   where public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id) and public.program_is_public(program_id)
                                       and (reference_rate is null or public.is_owner()));

create or replace function public.pool_counts(p_schedule_id uuid, p_period date)
returns table (merchant_id uuid, units numeric, missing boolean) language sql stable security definer set search_path = public as $$
  select l.merchant_id, coalesce(sum(l.transactions) filter (where l.line_type = 'residual'), sum(l.transactions), 0)::numeric, bool_and(l.transactions is null)
    from public.residual_lines l join public.pricing_schedules s on s.id = p_schedule_id
   where l.period = date_trunc('month', p_period)::date and not l.voided and l.merchant_id is not null
     and l.processor_id = s.processor_id and (s.program_id is null or l.program_id = s.program_id)
   group by l.merchant_id
$$;
revoke execute on function public.pool_counts(uuid, date) from public, anon, authenticated;

create or replace function public.pooled_costs(p_from date, p_to date)
returns table (schedule_id uuid, schedule text, period date, units numeric, merchants bigint, missing bigint, cost numeric, reference numeric, savings numeric, note text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can see pooled costs.' using errcode = '42501'; end if;
  return query
  select s.id, s.name, q.p, q.u, q.n, q.miss, c.cost, case when c.cost is not null then round(q.u * s.reference_rate, 2) end,
         case when c.cost is not null then round(q.u * s.reference_rate, 2) - c.cost end,
         case when s.mode = 'unconfirmed' then 'On hold: the tier method is not confirmed'
              when s.mode = 'pct_fixed' then 'Needs each transaction amount: use the calculator'
              when q.miss > 0 then 'On hold: ' || q.miss || ' account(s) without a count' end
    from public.pricing_schedules s
    cross join lateral (select g::date p, (select coalesce(sum(x.units), 0) from public.pool_counts(s.id, g::date) x) u,
                               (select count(*) from public.pool_counts(s.id, g::date) x) n, (select count(*) from public.pool_counts(s.id, g::date) x where x.missing) miss
                          from generate_series(date_trunc('month', p_from), p_to, '1 month') g) q
    cross join lateral (select case when q.miss > 0 then null when s.mode = 'marginal' then public.tier_cost(q.u, s.bands)
                                    when s.mode = 'all_volume' then public.tier_cost_all_volume(q.u, s.bands) when s.mode = 'flat' then round(q.u * s.flat_rate, 2) end cost) c
   where s.processor_id is not null and q.n > 0 and s.effective_from <= q.p and coalesce(s.effective_to, 'infinity') >= q.p
     and (public.is_private_owner() or (public.processor_is_open(s.processor_id) and public.program_is_public(s.program_id)))
   order by q.p desc, s.name;
end $$;

-- The pool's cost shared by item count. The parts always add up to the pool.
create or replace function public.pool_by_merchant(p_schedule_id uuid, p_period date)
returns table (merchant_id uuid, mid text, dba_name text, units numeric, cost numeric) language plpgsql stable security definer set search_path = public as $$
declare v_cost numeric;
begin
  select c.cost into v_cost from public.pooled_costs(p_period, p_period) c where c.schedule_id = p_schedule_id;
  if v_cost is null then raise exception 'This month has no pooled cost to share.' using errcode = 'P0001'; end if;
  return query
  with x as (select c.merchant_id, c.units, row_number() over (order by c.merchant_id) n from public.pool_counts(p_schedule_id, p_period) c where c.units > 0),
       y as (select public.allocate_weighted(v_cost, array_agg(x.units order by x.n)) parts from x)
  select x.merchant_id, m.mid, m.dba_name, x.units, y.parts[x.n::int] from x cross join y join public.merchants m on m.id = x.merchant_id order by x.units desc, m.dba_name;
end $$;

-- Partner share on the agreed reference cost; the saving stays with the owner and is added once.
create or replace function public.reference_split(p_schedule_id uuid, p_units numeric, p_fees numeric, p_partner_pct numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb := public.schedule_savings(p_schedule_id, p_units); v_basis numeric; v_partner numeric;
begin
  v_basis := round(p_fees, 2) - (v ->> 'reference')::numeric;
  v_partner := round(v_basis * p_partner_pct / 100, 2);
  return v || jsonb_build_object('basis', v_basis, 'partner', v_partner, 'actual_net', round(p_fees, 2) - (v ->> 'actual')::numeric,
                                 'company', v_basis - v_partner + (v ->> 'savings')::numeric);
end $$;

-- ---------------------------------------------------------------------------
-- A7 Contract check: what we are owed, worked out without the payer's statement
-- ---------------------------------------------------------------------------
create table if not exists public.contract_expectations (
  id             uuid primary key default gen_random_uuid(),
  processor_id   uuid not null references public.processors(id),
  period         date not null check (extract(day from period) = 1),
  fees           numeric(14,2) not null,
  costs          numeric(14,2) not null default 0,
  parent_pct     numeric(6,3) check (parent_pct between 0 and 100),
  company_pct    numeric(6,3) not null check (company_pct between 0 and 100),
  evidence       text not null check (length(btrim(evidence)) >= 3),
  settled_note   text,
  settled_by     uuid references public.profiles(id),
  settled_at     timestamptz,
  superseded_at  timestamptz,
  created_by     uuid references public.profiles(id) default auth.uid(),
  created_at     timestamptz not null default now()
);
create unique index if not exists contract_expectations_current on public.contract_expectations (processor_id, period) where superseded_at is null;
create index if not exists contract_expectations_settled_by_idx on public.contract_expectations (settled_by);
create index if not exists contract_expectations_created_by_idx on public.contract_expectations (created_by);
alter table public.contract_expectations enable row level security;
revoke all on public.contract_expectations from anon, authenticated;
grant select on public.contract_expectations to authenticated;
create policy contract_expectations_select on public.contract_expectations for select to authenticated
  using (public.is_owner() and (public.is_private_owner() or public.processor_is_open(processor_id)));

create or replace function public.save_expectation(p_processor_id uuid, p_period date, p_fees numeric, p_costs numeric, p_company_pct numeric, p_parent_pct numeric, p_evidence text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid; v_period date := date_trunc('month', p_period)::date;
begin
  if not public.is_owner() or not (public.is_private_owner() or public.processor_is_open(p_processor_id)) then raise exception 'Processor not found.'; end if;
  if length(btrim(coalesce(p_evidence, ''))) < 3 then raise exception 'Name the source of these figures.' using errcode = 'P0001'; end if;
  if p_parent_pct is not null and p_parent_pct < p_company_pct then raise exception 'The parent share includes ours, so it cannot be smaller.' using errcode = 'P0001'; end if;
  update public.contract_expectations set superseded_at = now() where processor_id = p_processor_id and period = v_period and superseded_at is null;
  insert into public.contract_expectations (processor_id, period, fees, costs, company_pct, parent_pct, evidence, created_by)
  values (p_processor_id, v_period, p_fees, coalesce(p_costs, 0), p_company_pct, p_parent_pct, btrim(p_evidence), auth.uid()) returning id into v;
  return v;
end $$;

-- What the payer stated: the latest file of each program, added up (one processor can send one file per program).
create or replace function public.statement_total(p_processor_id uuid, p_period date)
returns numeric language sql stable security definer set search_path = public as $$
  select sum(control_total) from (
    select distinct on (y.program_id) i.control_total
      from public.residual_imports i left join public.import_layouts y on y.id = i.layout_id
     where i.processor_id = p_processor_id and i.period = date_trunc('month', p_period)::date and i.voided_at is null and i.control_total is not null
     order by y.program_id, i.created_at desc) x
$$;
revoke execute on function public.statement_total(uuid, date) from public, anon, authenticated;

create or replace function public.contract_rows(p_period date)
returns table (processor_id uuid, processor text, visibility text, expectation_id uuid, shared_base numeric, parent_share numeric, override numeric,
               expected numeric, statement numeric, deposited numeric, calculation_gap numeric, cash_gap numeric, total_gap numeric, status text, evidence text, settled_note text)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.visibility::text, e.id, b.base, round(b.base * e.parent_pct / 100, 2), round(b.base * e.parent_pct / 100, 2) - x.exp,
         x.exp, st.amount, d.amount, x.exp - st.amount, st.amount - d.amount, x.exp - d.amount,
         case when e.id is null then 'unverified'
              when e.settled_at is not null then 'settled'
              when st.amount is null or d.amount is null then case when st.amount is not null and x.exp <> st.amount then 'gap' else 'waiting' end
              when x.exp - st.amount <> 0 or st.amount - d.amount <> 0 then 'gap' else 'matched' end,
         e.evidence, e.settled_note
    from public.processors p
    left join public.contract_expectations e on e.processor_id = p.id and e.period = date_trunc('month', p_period)::date and e.superseded_at is null
    cross join lateral (select e.fees - e.costs as base) b
    cross join lateral (select round(b.base * e.company_pct / 100, 2) as exp) x
    cross join lateral (select public.statement_total(p.id, p_period) as amount) st
    cross join lateral (select sum(z.amount) as amount from public.deposits z where z.processor_id = p.id and z.period = date_trunc('month', p_period)::date) d
   where e.id is not null or st.amount is not null or d.amount is not null
$$;
revoke execute on function public.contract_rows(date) from public, anon, authenticated;

create or replace function public.contract_check(p_period date)
returns table (processor_id uuid, processor text, expectation_id uuid, shared_base numeric, parent_share numeric, override numeric, expected numeric, statement numeric,
               deposited numeric, calculation_gap numeric, cash_gap numeric, total_gap numeric, status text, evidence text, settled_note text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can see the contract check.' using errcode = '42501'; end if;
  return query select c.processor_id, c.processor, c.expectation_id, c.shared_base, c.parent_share, c.override, c.expected, c.statement, c.deposited,
                      c.calculation_gap, c.cash_gap, c.total_gap, c.status, c.evidence, c.settled_note
                 from public.contract_rows(p_period) c where public.is_private_owner() or c.visibility = 'open' order by c.processor;
end $$;

create or replace function public.open_contract_gaps(p_period date)
returns integer language sql stable security definer set search_path = public as $$
  -- A second administrator is not told that a private provider exists, not even by a refusal.
  select count(*)::int from public.contract_rows(p_period) where status = 'gap' and (visibility = 'open' or public.is_private_owner())
$$;
revoke execute on function public.open_contract_gaps(date) from public, anon, authenticated;

create or replace function public.settle_contract_gap(p_expectation_id uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare e public.contract_expectations;
begin
  if not public.is_owner() then raise exception 'Only the owner settles a gap.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Record how the gap was settled.' using errcode = 'P0001'; end if;
  select * into e from public.contract_expectations where id = p_expectation_id and superseded_at is null for update;
  if not found or not (public.is_private_owner() or public.processor_is_open(e.processor_id)) then raise exception 'Not found.'; end if;
  update public.contract_expectations set settled_note = btrim(p_note), settled_by = auth.uid(), settled_at = now() where id = e.id;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'settle_gap', 'contract_expectations', e.id::text, '{}'::jsonb);
end $$;

-- Commissions may also be paid every two weeks.
alter table public.payout_batches drop constraint if exists payout_batches_cadence_check;
alter table public.payout_batches add constraint payout_batches_cadence_check check (cadence in ('weekly', 'biweekly', 'monthly'));

-- C1: the accepted schedule against the first bills that follow it
create table if not exists public.bill_checks (
  id              bigint generated always as identity primary key,
  comparison_id   uuid not null references public.comparisons(id) on delete cascade,
  schedule_name   text not null check (length(btrim(schedule_name)) > 0),
  period          date not null check (extract(day from period) = 1),
  volumes         jsonb not null,
  expected        numeric(14,2) not null,
  billed          numeric(14,2) not null,
  difference      numeric(14,2) generated always as (billed - expected) stored,
  bill_ref        text not null check (length(btrim(bill_ref)) > 1),
  created_by      uuid references public.profiles(id) default auth.uid(),
  created_at      timestamptz not null default now(),
  unique (comparison_id, schedule_name, period)
);
create index if not exists bill_checks_created_by_idx on public.bill_checks (created_by);
alter table public.bill_checks enable row level security;
revoke all on public.bill_checks from anon, authenticated;
grant select, insert on public.bill_checks to authenticated;
-- Follows the comparison: whoever cannot see it cannot see its bills.
create policy bill_checks_select on public.bill_checks for select to authenticated using (exists (select 1 from public.comparisons c where c.id = comparison_id));
create policy bill_checks_insert on public.bill_checks for insert to authenticated with check (public.is_owner() and created_by = auth.uid() and exists (select 1 from public.comparisons c where c.id = comparison_id));

do $$
declare f text;
begin
  foreach f in array array['pooled_costs(date, date)', 'pool_by_merchant(uuid, date)', 'reference_split(uuid, numeric, numeric, numeric)',
    'save_expectation(uuid, date, numeric, numeric, numeric, numeric, text)', 'contract_check(date)', 'settle_contract_gap(uuid, text)', 'parse_earned_at(text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
revoke execute on function public.guard_originated_by(), public.guard_item_rate() from public, anon, authenticated;

-- Imports keep the earning time of a row when the file has one.
drop function if exists public.post_statement_line(public.residual_imports, uuid, text, text, text, numeric, numeric, integer, text, integer, text);
CREATE OR REPLACE FUNCTION public.post_statement_line(p_import residual_imports, p_merchant_id uuid, p_mid text, p_dba text, p_line_type text, p_amount numeric, p_volume numeric, p_txns integer, p_source_id text, p_row integer, p_unknown_kind text DEFAULT 'unknown_account'::text, p_earned_at timestamptz DEFAULT null)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
                                     original_amount, source_row, source_line_id, held, earned_at, published_at)
  values (p_import.id, p_merchant_id, p_mid, coalesce(v_m.dba_name, p_dba, p_mid), v_m.iso_partner_id, v_split,
          p_import.processor, p_import.processor_id, v_m.program_id, p_import.period, p_line_type, p_volume, p_txns,
          p_amount, p_row, p_source_id, v_hold is not null, p_earned_at,
          case when v_hold is null and public.is_backend() then now() end)
  returning id into v_id;

  if v_hold is not null then
    insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
    values (p_import.processor_id, p_import.period, p_import.id, v_id, p_merchant_id, p_mid, v_hold, p_amount,
            jsonb_build_object('row', p_row, 'source_line_id', p_source_id, 'dba_name', coalesce(v_m.dba_name, p_dba)));
  end if;
  return v_id;
end $function$;
revoke execute on function public.post_statement_line(public.residual_imports, uuid, text, text, text, numeric, numeric, integer, text, integer, text, timestamptz) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.import_statement(p_file_name text, p_file_sha256 text, p_processor text, p_period date, p_rows jsonb, p_meta jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_proc      public.processors;
  v_import    public.residual_imports;
  v_existing  public.residual_imports;
  v_layout    public.import_layouts;
  v_program   uuid;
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
  v_earned    timestamptz;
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

  -- One layout per program: a file for a named program is checked against that
  -- program's own layout; without a name, against the processor's.
  if nullif(btrim(p_meta ->> 'program_id'), '') is not null then
    select g.id into v_program from public.programs g
     where g.id = (p_meta ->> 'program_id')::uuid and g.processor_id = v_proc.id
       and (public.is_private_owner() or public.is_backend() or not g.owner_only);
    if v_program is null then
      raise exception 'Unknown program for this processor.' using errcode = 'P0001';
    end if;
  end if;

  -- Layout: a changed header never posts silently.
  if jsonb_typeof(p_meta -> 'headers') = 'array' then
    select array_agg(h order by h) into v_headers
      from (select distinct lower(btrim(x)) h from jsonb_array_elements_text(p_meta -> 'headers') x) s;
    select * into v_layout from public.import_layouts where processor_id = v_proc.id and program_id is not distinct from v_program and active;
    if found and v_layout.headers is distinct from v_headers then
      insert into public.statement_exceptions (processor_id, period, kind, details)
      values (v_proc.id, v_period, 'layout_change',
              jsonb_build_object('file_name', p_file_name, 'headers', to_jsonb(v_headers),
                                 'expected', to_jsonb(v_layout.headers), 'layout_version', v_layout.version,
                                 'mapping', p_meta -> 'mapping', 'amount_unit', p_meta ->> 'amount_unit', 'program_id', v_program));
      return jsonb_build_object(
        'status', 'layout_changed',
        'layout_version', v_layout.version,
        'expected_headers', to_jsonb(v_layout.headers),
        'found_headers', to_jsonb(v_headers),
        'message', 'The file layout changed since mapping version ' || v_layout.version ||
                   '. Nothing was imported. The owner must approve the new layout first.');
    elsif not found then
      insert into public.import_layouts (processor_id, program_id, version, headers, mapping, amount_unit, created_by, note)
      values (v_proc.id, v_program, (select coalesce(max(version), 0) + 1 from public.import_layouts where processor_id = v_proc.id), v_headers, coalesce(p_meta -> 'mapping', '{}'::jsonb),
              coalesce(nullif(p_meta ->> 'amount_unit', ''), 'dollars'), auth.uid(), case when v_program is null then 'First file for this processor' else 'First file for this program' end)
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
    source_id text, merchant_id uuid, match_count int, bucket text, earned_at timestamptz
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
    begin
      v_earned := public.parse_earned_at(v_row ->> 'earned_at');
      if v_earned is not null and date_trunc('month', v_earned at time zone 'America/New_York')::date <> v_period then
        raise exception 'outside';
      end if;
    exception when others then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'error',
                     'message', format('The earning date "%s" is not a date in %s', v_row ->> 'earned_at', to_char(v_period, 'Mon YYYY')));
      continue;
    end;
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
      coalesce(case when v_mcount = 1 then v_merchant::text end, 'mid:' || v_mid) || '|' || v_type, v_earned);
  end loop;

  -- 2) Rows with a stable source ID: matched by ID, never by amount or order.
  for r in select * from pg_temp.mb_rows where source_id is not null order by row_no loop
    select l.id, l.mid, l.original_amount into v_line
      from public.residual_lines l
     where l.processor_id = v_proc.id and l.period = v_period and l.source_line_id = r.source_id and not l.voided;
    if not found then
      perform public.post_statement_line(v_import, r.merchant_id, r.mid, r.dba, r.line_type, r.amount, r.volume, r.txns,
                                         r.source_id, r.row_no,
                                         case when r.match_count > 1 then 'ambiguous_account' else 'unknown_account' end, r.earned_at);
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
                                           case when b.match_count > 1 then 'ambiguous_account' else 'unknown_account' end,
                                           (v_row ->> 'earned_at')::timestamptz);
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
       and (v_program is null or m.program_id = v_program)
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
end $function$;

CREATE OR REPLACE FUNCTION public.protect_residual_lines()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'DELETE' then
    raise exception 'Residual lines are permanent and cannot be deleted. Record a correction instead.'
      using errcode = 'P0001';
  end if;

  if (new.id, new.import_id, new.mid, new.dba_name, new.processor, new.processor_id, new.period, new.line_type,
      new.source_line_id, new.volume, new.transactions, new.original_amount, new.source_row, new.created_at, new.earned_at)
     is distinct from
     (old.id, old.import_id, old.mid, old.dba_name, old.processor, old.processor_id, old.period, old.line_type,
      old.source_line_id, old.volume, old.transactions, old.original_amount, old.source_row, old.created_at, old.earned_at) then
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
end $function$;

-- Rule holds can now be rechecked; the buttons used to be refused.
CREATE OR REPLACE FUNCTION public.resolve_exception(p_exception_id bigint, p_action text, p_note text, p_merchant_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    if v_ex.kind not in ('missing_assignment', 'zero_split', 'partial_month', 'fixed_shortfall', 'missing_terms') then
      raise exception 'Recheck applies to assignment, split and rule holds.' using errcode = 'P0001';
    end if;
    -- A rule hold is released here and tested again when the owner applies the split rules.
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
end $function$;

CREATE OR REPLACE FUNCTION public.close_payee_period(p_kind text, p_payee_id uuid, p_period date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_period date := date_trunc('month', p_period)::date;
  v_prev   public.payee_periods;
  v_earn   numeric(14,2);
  v_in     numeric(14,2);
  v_apply  numeric(14,2) := 0;
  v_row    public.payee_periods;
begin
  if not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner closes partner statements.' using errcode = '42501';
  end if;
  if exists (select 1 from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id and period >= v_period) then
    raise exception 'This statement (or a later one) is already closed.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.residual_lines l left join lateral public.rule_for_line(l.id) r on true
              where l.period = v_period and not l.voided and not l.held and l.published_at is not null
                and not exists (select 1 from public.line_allocations a where a.residual_line_id = l.id)
                and (r.rule_id is not null or public.line_lacks_terms(l.id))
                and ((p_kind = 'iso' and l.iso_partner_id = p_payee_id)
                     or exists (select 1 from public.split_rule_steps s where s.rule_id = r.rule_id and s.payee_kind = p_kind and s.payee_id = p_payee_id))) then
    raise exception 'Apply the split rules for % first: some lines for this payee are not split yet.', to_char(v_period, 'Mon YYYY') using errcode = 'P0001';
  end if;
  select * into v_prev from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id
   order by period desc limit 1;
  v_in := coalesce(v_prev.carried_out, 0);
  v_earn := public.payee_earnings(p_kind, p_payee_id, v_period);
  if v_earn > 0 then
    v_apply := least(v_in, v_earn);
  end if;
  insert into public.payee_periods (payee_kind, payee_id, period, earnings, carried_in, recovered, carried_out, payable, closed_by)
  values (p_kind, p_payee_id, v_period, v_earn, v_in, v_apply,
          v_in - v_apply + greatest(-v_earn, 0), greatest(v_earn - v_apply, 0), auth.uid())
  returning * into v_row;
  return to_jsonb(v_row);
end $function$;

CREATE OR REPLACE FUNCTION public.approve_payout_batch(p_batch_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_hash text;
begin
  if not public.is_owner() then
    raise exception 'Only the owner approves payouts.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.payout_batches where id = p_batch_id and status = 'draft') then
    raise exception 'Only a draft batch can be approved.' using errcode = 'P0001';
  end if;
  if public.open_contract_gaps((select period from public.payout_batches where id = p_batch_id)) > 0 then
    raise exception 'The contract check for this month has an open gap. Settle it on Deposits & statements first.' using errcode = 'P0001';
  end if;
  v_hash := public.batch_hash(p_batch_id);
  update public.payout_batches set status = 'approved', approved_by = auth.uid(), approved_at = now(), approval_hash = v_hash
   where id = p_batch_id;
  return v_hash;
end $function$;

CREATE OR REPLACE FUNCTION public.offboard_user(p_profile_id uuid, p_backup uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.profiles; v_work jsonb := '{}'; v_grants int; v_mail int; v_sessions int := 0;
begin
  if not public.is_owner() then raise exception 'Only the owner can remove access.' using errcode = '42501'; end if;
  select * into v from public.profiles where id = p_profile_id for update;
  if not found then raise exception 'User not found.'; end if;
  if v.id = auth.uid() or v.is_designated_owner then raise exception 'This account cannot be removed here.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  if v.role in ('owner', 'staff') then
    if p_backup is null then raise exception 'Choose who takes over the open work.' using errcode = 'P0001'; end if;
    v_work := public.reassign_work(p_profile_id, p_backup, 'Offboarding: ' || btrim(p_reason));
  end if;
  -- Commission stops now; what was earned before stays. A signed referral share is not a staff commission and continues.
  update public.split_rule_steps set ends_at = now() where payee_kind = 'staff' and payee_id = p_profile_id and not as_referrer and ends_at is null;
  update public.item_rates set effective_to = greatest(effective_from, (now() at time zone 'America/New_York')::date)
   where payee_kind = 'staff' and payee_id = p_profile_id and effective_to is null;
  update public.profiles set active = false where id = p_profile_id;
  update public.program_grants set revoked_at = now(), revoked_by = auth.uid() where profile_id = p_profile_id and revoked_at is null;
  get diagnostics v_grants = row_count;
  update public.mailbox_accounts set enabled = false, revoked_at = now() where lower(address) = lower(v.email) and revoked_at is null;
  get diagnostics v_mail = row_count;
  update public.mailbox_accounts set assigned_to = p_backup where assigned_to = p_profile_id;
  update public.mailbox_accounts set backup_to = null where backup_to = p_profile_id;
  update public.ops_settings set case_owner = case when case_owner = p_profile_id then p_backup else case_owner end,
                                 backup_person = case when backup_person = p_profile_id then p_backup else backup_person end where id;
  delete from public.vault_reviewers where profile_id = p_profile_id;
  delete from public.calendar_links where profile_id = p_profile_id;
  delete from public.reminder_prefs where profile_id = p_profile_id;
  begin
    execute 'delete from auth.sessions where user_id = $1' using p_profile_id;
    get diagnostics v_sessions = row_count;
  exception when undefined_table or insufficient_privilege then v_sessions := -1;   -- access is already off: every policy checks the active flag
  end;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'offboard', 'profiles', p_profile_id::text,
          jsonb_build_object('reason', btrim(p_reason), 'work', v_work, 'program_grants', v_grants, 'mailboxes', v_mail, 'sessions', v_sessions));
  return jsonb_build_object('work', v_work, 'program_grants', v_grants, 'mailboxes', v_mail, 'sessions', v_sessions);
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
    'pricing_schedules', 'contract_expectations', 'bill_checks',
    'cases', 'case_events', 'staff_absences', 'meetings', 'agreements', 'connection_routes', 'mailbox_accounts', 'mailbox_messages', 'ai_drafts', 'agreement_templates', 'signing_envelopes', 'signing_events', 'vault_documents', 'vault_blobs', 'business_expenses', 'line_questions', 'migration_batches', 'migration_items', 'legacy_totals', 'parallel_closes', 'rehearsals', 'item_rates', 'item_events', 'item_payouts', 'comparisons', 'schedule_audits', 'audit_recoveries', 'portfolios', 'portfolio_accounts', 'continuity_contacts', 'pdf_extractions',
    'audit_log']
  loop
    return query execute format(
      'select %L::text, count(*), coalesce(md5(string_agg(md5(x::text), '''' order by md5(x::text))), md5(''''))
         from public.%I x', t, t);
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION public.reconciliation(p_processor_id uuid, p_period date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_period date := date_trunc('month', p_period)::date;
  e numeric(14,2);
  s numeric(14,2);
  d numeric(14,2);
begin
  if not (public.is_private_owner() or (public.is_staff() and public.processor_is_open(p_processor_id))) then
    raise exception 'Processor not found.';
  end if;
  select coalesce(sum(v.current_amount), 0) into e from public.residuals_view v
   where v.processor_id = p_processor_id and v.period = v_period;
  s := public.statement_total(p_processor_id, v_period);
  select coalesce(sum(amount), 0) into d from public.deposits where processor_id = p_processor_id and period = v_period;
  return jsonb_build_object('expected', e, 'statement', s, 'deposited', d,
                            'statement_gap', coalesce(s, e) - e, 'deposit_gap', e - d,
                            'deposits', (select coalesce(jsonb_agg(jsonb_build_object('reference', reference, 'amount', amount) order by id), '[]')
                                           from public.deposits where processor_id = p_processor_id and period = v_period));
end $function$;

CREATE OR REPLACE FUNCTION public.schedule_cost(p_schedule_id uuid, p_units numeric, p_txn_amounts numeric[] DEFAULT NULL::numeric[])
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s public.pricing_schedules;
begin
  select * into s from public.pricing_schedules where id = p_schedule_id;
  if not found or not (public.is_private_owner()
                       or (public.is_staff() and public.processor_is_open(s.processor_id) and public.program_is_public(s.program_id))) then
    raise exception 'Schedule not found.';
  end if;
  -- A schedule with a reference rate holds the owner's real cost.
  if s.reference_rate is not null and not public.is_owner() then raise exception 'Schedule not found.'; end if;
  if s.mode = 'unconfirmed' then raise exception 'The tier method is not confirmed in the agreement. This result is on hold.' using errcode = 'P0001'; end if;
  return case s.mode
    when 'marginal'   then public.tier_cost(p_units, s.bands)
    when 'all_volume' then public.tier_cost_all_volume(p_units, s.bands)
    when 'flat'       then round(p_units * s.flat_rate, 2)
    when 'pct_fixed'  then (select coalesce(sum(public.txn_fee(a, s.pct, s.fixed_fee, s.min_fee)), 0) from unnest(p_txn_amounts) a)
  end;
end $function$;
