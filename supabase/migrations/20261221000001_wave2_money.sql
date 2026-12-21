-- =============================================================================
-- V5.3 Wave 2 — A5 exceptions (partial month), A6 split rules + closed-period
-- adjustments + partner loss carry-forward, A7 deposits / payee holds /
-- simulated payouts, TIER pricing, A8 restore manifest.
--
-- Money never moves for real: a "release" creates a simulated transfer record.
-- =============================================================================

alter table public.statement_exceptions drop constraint if exists statement_exceptions_kind_check;
alter table public.statement_exceptions add constraint statement_exceptions_kind_check check (kind in (
  'unknown_account', 'ambiguous_account', 'missing_assignment', 'zero_split', 'missing_row', 'ambiguous_change',
  'missing_expected_mid', 'layout_change', 'partial_month'));

-- ---------------------------------------------------------------------------
-- A6 Split rules: dated, ordered steps stored as data
-- ---------------------------------------------------------------------------
create table if not exists public.split_rules (
  id                     uuid primary key default gen_random_uuid(),
  name                   text not null check (length(btrim(name)) > 0),
  merchant_id            uuid references public.merchants(id),
  iso_partner_id         uuid references public.iso_partners(id),
  effective_from         date not null,
  effective_to           date,
  -- A rule that starts or ends inside a month: hold the line for review, or
  -- apply the rule to the whole month. Never prorate silently.
  partial_month          text not null default 'hold' check (partial_month in ('hold', 'whole_month')),
  over_allocation_reason text,
  active                 boolean not null default true,
  created_by             uuid references public.profiles(id),
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  constraint split_rule_scope check ((merchant_id is not null) <> (iso_partner_id is not null)),
  constraint split_rule_dates check (effective_to is null or effective_to >= effective_from)
);
create index if not exists split_rules_merchant_idx on public.split_rules (merchant_id);
create index if not exists split_rules_partner_idx on public.split_rules (iso_partner_id);
create index if not exists split_rules_created_by_idx on public.split_rules (created_by);

create table if not exists public.split_rule_steps (
  id          bigint generated always as identity primary key,
  rule_id     uuid not null references public.split_rules(id),
  seq         integer not null check (seq > 0),
  payee_kind  text not null check (payee_kind in ('iso', 'referral')),
  payee_id    uuid not null,
  pct         numeric(7,4) not null check (pct >= 0 and pct <= 100),
  basis       text not null default 'remainder' check (basis in ('remainder', 'original')),
  unique (rule_id, seq)
);

-- Pure calculation: steps run in order; each takes a percentage of what is
-- left (remainder) or of the original amount. The house keeps the rest.
create or replace function public.compute_split(p_amount numeric, p_steps jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare
  v_left  numeric(14,2) := p_amount;
  v_step  jsonb;
  v_share numeric(14,2);
  v_out   jsonb := '[]'::jsonb;
begin
  for v_step in select s from jsonb_array_elements(coalesce(p_steps, '[]'::jsonb)) s order by (s ->> 'seq')::int loop
    v_share := round(case when v_step ->> 'basis' = 'original' then p_amount else v_left end
                     * (v_step ->> 'pct')::numeric / 100, 2);
    v_left := v_left - v_share;
    v_out := v_out || jsonb_build_object('seq', (v_step ->> 'seq')::int, 'payee_kind', v_step ->> 'payee_kind',
                                         'payee_id', v_step ->> 'payee_id', 'amount', v_share);
  end loop;
  return jsonb_build_object('amount', p_amount, 'allocations', v_out, 'retained', v_left,
                            'over_allocated', v_left < 0 and p_amount > 0);
end $$;

create or replace function public.rule_steps_json(p_rule_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('seq', seq, 'payee_kind', payee_kind, 'payee_id', payee_id,
                                               'pct', pct, 'basis', basis) order by seq), '[]'::jsonb)
    from public.split_rule_steps where rule_id = p_rule_id
$$;

-- Preview: what a rule (or a draft of steps) would pay on an amount. Posts nothing.
create or replace function public.preview_split(p_amount numeric, p_rule_id uuid default null, p_steps jsonb default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_staff() then
    raise exception 'Only staff can preview split rules.' using errcode = '42501';
  end if;
  if p_rule_id is not null and not exists (select 1 from public.split_rules where id = p_rule_id) then
    raise exception 'Rule not found.';
  end if;
  return public.compute_split(p_amount, coalesce(p_steps, public.rule_steps_json(p_rule_id)));
end $$;

-- Over-allocation is refused unless the owner records why.
create or replace function public.check_split_rule()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_rule uuid := coalesce(new.rule_id, old.rule_id);
  v_r    public.split_rules;
begin
  select * into v_r from public.split_rules where id = v_rule;
  if (public.compute_split(100, public.rule_steps_json(v_rule)) ->> 'over_allocated')::boolean
     and length(btrim(coalesce(v_r.over_allocation_reason, ''))) < 3 then
    raise exception 'These steps pay out more than 100%% of the amount. The owner must record a reason to allow it.'
      using errcode = 'P0001';
  end if;
  return null;
end $$;
drop trigger if exists check_split_rule on public.split_rule_steps;
create constraint trigger check_split_rule after insert or update on public.split_rule_steps
  deferrable initially deferred for each row execute function public.check_split_rule();

create or replace function public.guard_split_rule()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.created_at := now();
  end if;
  if (new.over_allocation_reason is distinct from (case when tg_op = 'UPDATE' then old.over_allocation_reason end))
     and not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner can allow over-allocation.' using errcode = '42501';
  end if;
  -- Rules already used for posted allocations are closed, not rewritten.
  if tg_op = 'UPDATE' and exists (select 1 from public.line_allocations a where a.rule_id = old.id)
     and (new.effective_from, new.merchant_id, new.iso_partner_id, new.partial_month)
         is distinct from (old.effective_from, old.merchant_id, old.iso_partner_id, old.partial_month) then
    raise exception 'This rule has posted allocations. End it with an end date and add a new rule.' using errcode = 'P0001';
  end if;
  new.updated_at := now();
  return new;
end $$;

-- Posted allocations per line (created when a period is allocated).
create table if not exists public.line_allocations (
  id               bigint generated always as identity primary key,
  residual_line_id uuid not null references public.residual_lines(id),
  rule_id          uuid not null references public.split_rules(id),
  seq              integer not null,
  payee_kind       text not null check (payee_kind in ('iso', 'referral')),
  payee_id         uuid not null,
  period           date not null,
  base_amount      numeric(14,2) not null,
  amount           numeric(14,2) not null,
  created_at       timestamptz not null default now(),
  unique (residual_line_id, seq)
);
create index if not exists line_allocations_payee_idx on public.line_allocations (payee_kind, payee_id, period);
create index if not exists line_allocations_rule_idx on public.line_allocations (rule_id);

drop trigger if exists guard_split_rule on public.split_rules;
create trigger guard_split_rule before insert or update on public.split_rules
  for each row execute function public.guard_split_rule();
drop trigger if exists line_allocations_append_only on public.line_allocations;
create trigger line_allocations_append_only before update or delete on public.line_allocations
  for each row execute function public.append_only();

-- Which rule applies to a line, and whether the month is only partly covered.
create or replace function public.rule_for_line(p_line_id uuid)
returns table (rule_id uuid, partial boolean, partial_month text)
language sql stable security definer set search_path = public as $$
  select r.id,
         r.effective_from > l.period or coalesce(r.effective_to, 'infinity') < (l.period + interval '1 month - 1 day')::date,
         r.partial_month
    from public.residual_lines l
    join public.split_rules r
      on r.active
     and (r.merchant_id = l.merchant_id or (r.merchant_id is null and r.iso_partner_id = l.iso_partner_id))
     and r.effective_from <= (l.period + interval '1 month - 1 day')::date
     and coalesce(r.effective_to, 'infinity') >= l.period
   where l.id = p_line_id
   order by (r.merchant_id is not null) desc, r.effective_from desc
   limit 1
$$;

-- Posts allocations for every published line of a processor-month that has a
-- rule. Idempotent. Partial-month lines are held, never prorated.
create or replace function public.allocate_period(p_processor_id uuid, p_period date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_line   record;
  v_rule   record;
  v_amount numeric(14,2);
  v_calc   jsonb;
  v_alloc  jsonb;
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
    v_calc := public.compute_split(v_amount, public.rule_steps_json(v_rule.rule_id));
    for v_alloc in select * from jsonb_array_elements(v_calc -> 'allocations') loop
      insert into public.line_allocations (residual_line_id, rule_id, seq, payee_kind, payee_id, period, base_amount, amount)
      values (v_line.id, v_rule.rule_id, (v_alloc ->> 'seq')::int, v_alloc ->> 'payee_kind', (v_alloc ->> 'payee_id')::uuid,
              v_line.period, v_amount, (v_alloc ->> 'amount')::numeric);
    end loop;
    v_posted := v_posted + 1;
  end loop;
  return jsonb_build_object('lines_allocated', v_posted, 'partial_month_held', v_held);
end $$;

-- ---------------------------------------------------------------------------
-- A6 Closed periods: a revision becomes a linked adjustment in the next open month
-- ---------------------------------------------------------------------------
create table if not exists public.line_adjustments (
  id                    bigint generated always as identity primary key,
  residual_line_id      uuid not null references public.residual_lines(id),
  correction_request_id bigint references public.correction_requests(id),
  from_period           date not null,
  to_period             date not null,
  previous_amount       numeric(14,2) not null,
  revised_amount        numeric(14,2) not null,
  amount_delta          numeric(14,2) not null,
  iso_partner_id        uuid references public.iso_partners(id),
  partner_delta         numeric(14,2) not null default 0,
  reason                text not null,
  status                text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_by            uuid references public.profiles(id),
  created_at            timestamptz not null default now(),
  decided_by            uuid references public.profiles(id),
  decided_at            timestamptz,
  decision_note         text
);
create index if not exists line_adjustments_line_idx on public.line_adjustments (residual_line_id);
create index if not exists line_adjustments_partner_idx on public.line_adjustments (iso_partner_id, to_period);
create index if not exists line_adjustments_request_idx on public.line_adjustments (correction_request_id);
create index if not exists line_adjustments_created_by_idx on public.line_adjustments (created_by);
create index if not exists line_adjustments_decided_by_idx on public.line_adjustments (decided_by);

create or replace function public.next_open_period(p_after date)
returns date language plpgsql stable security definer set search_path = public as $$
declare v date := (date_trunc('month', p_after) + interval '1 month')::date;
begin
  while public.is_period_locked(v) loop
    v := (v + interval '1 month')::date;
  end loop;
  return v;
end $$;

-- Staff may now propose a revision to a closed month; it never edits that month.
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
  v_line public.residual_lines;
  v_corr bigint;
  v_adj  bigint;
  v_cur  numeric(14,2);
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
  select * into v_line from public.residual_lines where id = v_req.residual_line_id;
  if p_approve and public.is_period_locked(v_line.period) then
    -- The closed month stays exactly as it was paid. The difference goes to the
    -- next open month as a linked adjustment that the owner reviews again.
    select coalesce((select corrected_amount from public.residual_corrections where residual_line_id = v_line.id
                      order by id desc limit 1), v_line.original_amount) into v_cur;
    insert into public.line_adjustments (residual_line_id, correction_request_id, from_period, to_period, previous_amount,
                                         revised_amount, amount_delta, iso_partner_id, partner_delta, reason, created_by)
    values (v_line.id, v_req.id, v_line.period, public.next_open_period(v_line.period), v_cur, v_req.proposed_amount,
            v_req.proposed_amount - v_cur, v_line.iso_partner_id,
            round(v_req.proposed_amount * v_line.split_pct / 100, 2) - round(v_cur * v_line.split_pct / 100, 2),
            v_req.reason, auth.uid())
    returning id into v_adj;
  elsif p_approve then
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
  return jsonb_build_object('status', case when p_approve then 'approved' else 'rejected' end,
                            'correction_id', v_corr, 'adjustment_id', v_adj);
end $$;

create or replace function public.decide_adjustment(p_adjustment_id bigint, p_approve boolean, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.line_adjustments;
begin
  if not public.is_owner() then
    raise exception 'Only the owner reviews adjustments.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Record a reason for the decision.' using errcode = 'P0001';
  end if;
  select * into v from public.line_adjustments where id = p_adjustment_id for update;
  if not found or not public.staff_can_see_line(v.residual_line_id) then
    raise exception 'Adjustment not found.';
  end if;
  if v.status <> 'pending' then
    raise exception 'This adjustment was already %.', v.status using errcode = 'P0001';
  end if;
  if public.is_period_locked(v.to_period) then
    raise exception '% is closed; the adjustment cannot land there.', to_char(v.to_period, 'Mon YYYY') using errcode = 'P0001';
  end if;
  update public.line_adjustments set status = case when p_approve then 'approved' else 'rejected' end,
         decided_by = auth.uid(), decided_at = now(), decision_note = btrim(p_note)
   where id = p_adjustment_id;
end $$;

-- ---------------------------------------------------------------------------
-- A6 Partner statements with loss carry-forward
--   applied = min(outstanding loss, earnings); the rest of the loss carries on.
-- ---------------------------------------------------------------------------
create table if not exists public.payee_periods (
  id           bigint generated always as identity primary key,
  payee_kind   text not null check (payee_kind in ('iso', 'referral')),
  payee_id     uuid not null,
  period       date not null,
  earnings     numeric(14,2) not null,
  carried_in   numeric(14,2) not null default 0,
  recovered    numeric(14,2) not null default 0,
  carried_out  numeric(14,2) not null default 0,
  payable      numeric(14,2) not null default 0,
  closed_by    uuid references public.profiles(id),
  closed_at    timestamptz not null default now(),
  unique (payee_kind, payee_id, period)
);
create index if not exists payee_periods_closed_by_idx on public.payee_periods (closed_by);
drop trigger if exists payee_periods_append_only on public.payee_periods;
create trigger payee_periods_append_only before update or delete on public.payee_periods
  for each row execute function public.append_only();

-- Earnings of one payee for one month: published lines (rule allocations where
-- posted, otherwise the partner split) plus approved adjustments landing there.
create or replace function public.payee_earnings(p_kind text, p_payee_id uuid, p_period date)
returns numeric language sql stable security definer set search_path = public as $$
  select case when public.is_staff() or public.is_backend()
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
  end
$$;

create or replace function public.close_payee_period(p_kind text, p_payee_id uuid, p_period date)
returns jsonb language plpgsql security definer set search_path = public as $$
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
end $$;

-- ---------------------------------------------------------------------------
-- A7 Deposits and reconciliation (E expected / S statement / D deposited)
-- ---------------------------------------------------------------------------
create table if not exists public.deposits (
  id           bigint generated always as identity primary key,
  processor_id uuid not null references public.processors(id),
  period       date not null,
  reference    text not null check (length(btrim(reference)) > 0),
  amount       numeric(14,2) not null,
  received_on  date,
  file_name    text,
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now(),
  unique (processor_id, reference)
);
create index if not exists deposits_period_idx on public.deposits (processor_id, period);
create index if not exists deposits_created_by_idx on public.deposits (created_by);
drop trigger if exists deposits_append_only on public.deposits;
create trigger deposits_append_only before update or delete on public.deposits
  for each row execute function public.append_only();

create or replace function public.import_deposits(p_processor text, p_rows jsonb, p_file_name text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_proc  public.processors;
  v_row   jsonb;
  v_new   int := 0;
  v_dupes int := 0;
begin
  if not public.is_staff() then
    raise exception 'Only staff can record deposits.' using errcode = '42501';
  end if;
  select * into v_proc from public.processors where lower(btrim(name)) = lower(btrim(p_processor));
  if not found or not (public.is_private_owner() or v_proc.visibility = 'open') then
    raise exception 'Unknown processor "%".', btrim(p_processor) using errcode = 'P0001';
  end if;
  for v_row in select * from jsonb_array_elements(p_rows) loop
    insert into public.deposits (processor_id, period, reference, amount, received_on, file_name, created_by)
    values (v_proc.id, date_trunc('month', (v_row ->> 'period')::date)::date, btrim(v_row ->> 'reference'),
            (v_row ->> 'amount')::numeric, nullif(v_row ->> 'received_on', '')::date, p_file_name, auth.uid())
    on conflict (processor_id, reference) do nothing;
    if found then v_new := v_new + 1; else v_dupes := v_dupes + 1; end if;
  end loop;
  return jsonb_build_object('inserted', v_new, 'duplicates', v_dupes);
end $$;

create or replace function public.reconciliation(p_processor_id uuid, p_period date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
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
  select control_total into s from public.residual_imports
   where processor_id = p_processor_id and period = v_period and voided_at is null and control_total is not null
   order by created_at desc limit 1;
  select coalesce(sum(amount), 0) into d from public.deposits where processor_id = p_processor_id and period = v_period;
  return jsonb_build_object('expected', e, 'statement', s, 'deposited', d,
                            'statement_gap', coalesce(s, e) - e, 'deposit_gap', e - d,
                            'deposits', (select coalesce(jsonb_agg(jsonb_build_object('reference', reference, 'amount', amount) order by id), '[]')
                                           from public.deposits where processor_id = p_processor_id and period = v_period));
end $$;

-- ---------------------------------------------------------------------------
-- A7 Payee documents and independently verified bank details
-- ---------------------------------------------------------------------------
create table if not exists public.payee_documents (
  id           bigint generated always as identity primary key,
  payee_kind   text not null check (payee_kind in ('iso', 'referral')),
  payee_id     uuid not null,
  doc_type     text not null check (doc_type in ('id', 'agreement', 'w9', 'bank_proof')),
  file_name    text,
  status       text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  note         text,
  uploaded_by  uuid references public.profiles(id),
  uploaded_at  timestamptz not null default now(),
  verified_by  uuid references public.profiles(id),
  verified_at  timestamptz
);
create index if not exists payee_documents_payee_idx on public.payee_documents (payee_kind, payee_id, doc_type);
create index if not exists payee_documents_uploaded_by_idx on public.payee_documents (uploaded_by);
create index if not exists payee_documents_verified_by_idx on public.payee_documents (verified_by);

create table if not exists public.payee_bank_accounts (
  id                  bigint generated always as identity primary key,
  payee_kind          text not null check (payee_kind in ('iso', 'referral')),
  payee_id            uuid not null,
  bank_name           text not null,
  account_last4       text not null check (account_last4 ~ '^[0-9]{4}$'),
  status              text not null default 'pending' check (status in ('pending', 'verified', 'rejected', 'retired')),
  verification_method text,
  entered_by          uuid references public.profiles(id),
  entered_at          timestamptz not null default now(),
  verified_by         uuid references public.profiles(id),
  verified_at         timestamptz
);
create index if not exists payee_bank_payee_idx on public.payee_bank_accounts (payee_kind, payee_id);
create index if not exists payee_bank_entered_by_idx on public.payee_bank_accounts (entered_by);
create index if not exists payee_bank_verified_by_idx on public.payee_bank_accounts (verified_by);

create or replace function public.stamp_payee_record()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'payee_documents' then
    new.uploaded_by := auth.uid(); new.uploaded_at := now(); new.status := 'pending';
    new.verified_by := null; new.verified_at := null;
  else
    new.entered_by := auth.uid(); new.entered_at := now(); new.status := 'pending';
    new.verified_by := null; new.verified_at := null;
  end if;
  return new;
end $$;
drop trigger if exists stamp_payee_documents on public.payee_documents;
create trigger stamp_payee_documents before insert on public.payee_documents
  for each row execute function public.stamp_payee_record();
drop trigger if exists stamp_payee_bank on public.payee_bank_accounts;
create trigger stamp_payee_bank before insert on public.payee_bank_accounts
  for each row execute function public.stamp_payee_record();

create or replace function public.verify_payee_document(p_id bigint, p_verified boolean, p_note text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.payee_documents;
begin
  if not public.is_owner() then
    raise exception 'Only the owner verifies payee documents.' using errcode = '42501';
  end if;
  select * into v from public.payee_documents where id = p_id for update;
  if not found then raise exception 'Document not found.'; end if;
  if v.status <> 'pending' then
    raise exception 'This document was already %.', v.status using errcode = 'P0001';
  end if;
  if not p_verified and length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Give a reason for rejecting the document.' using errcode = 'P0001';
  end if;
  update public.payee_documents set status = case when p_verified then 'verified' else 'rejected' end,
         note = nullif(btrim(coalesce(p_note, '')), ''), verified_by = auth.uid(), verified_at = now()
   where id = p_id;
end $$;

-- A bank change is verified by someone other than the person who entered it,
-- through a channel recorded here (e.g. call-back to the number on file).
create or replace function public.verify_bank_account(p_id bigint, p_verified boolean, p_method text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.payee_bank_accounts;
begin
  if not public.is_owner() then
    raise exception 'Only the owner verifies bank details.' using errcode = '42501';
  end if;
  if length(btrim(coalesce(p_method, ''))) < 5 then
    raise exception 'Record how the bank details were verified independently.' using errcode = 'P0001';
  end if;
  select * into v from public.payee_bank_accounts where id = p_id for update;
  if not found then raise exception 'Bank account not found.'; end if;
  if v.status <> 'pending' then
    raise exception 'These bank details were already %.', v.status using errcode = 'P0001';
  end if;
  if v.entered_by = auth.uid() then
    raise exception 'Bank details must be verified by someone other than the person who entered them.' using errcode = 'P0001';
  end if;
  if p_verified then
    update public.payee_bank_accounts set status = 'retired'
     where payee_kind = v.payee_kind and payee_id = v.payee_id and status = 'verified';
  end if;
  update public.payee_bank_accounts set status = case when p_verified then 'verified' else 'rejected' end,
         verification_method = btrim(p_method), verified_by = auth.uid(), verified_at = now()
   where id = p_id;
end $$;

create or replace function public.payee_hold_reasons(p_kind text, p_payee_id uuid)
returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(r order by r), '{}') from (
    select 'missing ' || t as r
      from unnest(array['id', 'agreement', 'w9', 'bank_proof']) t
     where not exists (select 1 from public.payee_documents d where d.payee_kind = p_kind and d.payee_id = p_payee_id
                         and d.doc_type = t and d.status = 'verified')
    union all
    select 'bank details not verified'
     where not exists (select 1 from public.payee_bank_accounts b where b.payee_kind = p_kind and b.payee_id = p_payee_id
                         and b.status = 'verified')
    union all
    select 'bank change waiting for verification'
     where exists (select 1 from public.payee_bank_accounts b where b.payee_kind = p_kind and b.payee_id = p_payee_id
                     and b.status = 'pending')
  ) x
$$;

-- ---------------------------------------------------------------------------
-- A7 Payout batches (simulated): owner approval, invalidated by any change;
-- one reference per payee-month however often a run is retried or overlaps.
-- ---------------------------------------------------------------------------
create table if not exists public.payout_batches (
  id            uuid primary key default gen_random_uuid(),
  period        date not null,
  cadence       text not null default 'monthly' check (cadence in ('weekly', 'monthly')),
  status        text not null default 'draft' check (status in ('draft', 'approved', 'cancelled')),
  approved_by   uuid references public.profiles(id),
  approved_at   timestamptz,
  approval_hash text,
  created_by    uuid references public.profiles(id),
  created_at    timestamptz not null default now()
);
create index if not exists payout_batches_approved_by_idx on public.payout_batches (approved_by);
create index if not exists payout_batches_created_by_idx on public.payout_batches (created_by);

create table if not exists public.payout_items (
  id          bigint generated always as identity primary key,
  batch_id    uuid not null references public.payout_batches(id),
  payee_kind  text not null check (payee_kind in ('iso', 'referral')),
  payee_id    uuid not null,
  period      date not null,
  amount      numeric(14,2) not null check (amount > 0),
  status      text not null default 'pending' check (status in ('pending', 'released', 'removed')),
  created_at  timestamptz not null default now()
);
-- A payee-month can be paid by only one item, whichever run (weekly or monthly) created it.
create unique index if not exists payout_items_one_per_payee_month
  on public.payout_items (payee_kind, payee_id, period) where status <> 'removed';
create index if not exists payout_items_batch_idx on public.payout_items (batch_id);

create table if not exists public.payout_transfers (
  id          bigint generated always as identity primary key,
  item_id     bigint not null unique references public.payout_items(id),
  reference   text not null unique,
  amount      numeric(14,2) not null,
  simulated   boolean not null default true check (simulated),
  outcome     text not null default 'pending' check (outcome in ('pending', 'confirmed', 'failed', 'unknown')),
  released_by uuid references public.profiles(id),
  released_at timestamptz not null default now(),
  outcome_at  timestamptz,
  outcome_note text
);
create index if not exists payout_transfers_released_by_idx on public.payout_transfers (released_by);

create or replace function public.batch_hash(p_batch_id uuid)
returns text language sql stable security definer set search_path = public as $$
  select md5(coalesce(string_agg(payee_kind || ':' || payee_id || ':' || period || ':' || amount, '|' order by id), ''))
    from public.payout_items where batch_id = p_batch_id and status <> 'removed'
$$;

-- Any change to a batch's items voids its approval.
create or replace function public.invalidate_batch_approval()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_batch uuid := coalesce(new.batch_id, old.batch_id);
begin
  if tg_op = 'UPDATE' and new.status = 'released' and old.status = 'pending'
     and (new.amount, new.payee_id, new.period) is not distinct from (old.amount, old.payee_id, old.period) then
    return null;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'Payout items are removed, not deleted.' using errcode = 'P0001';
  end if;
  if tg_op = 'UPDATE' and old.status = 'released' then
    raise exception 'A released payout cannot change.' using errcode = 'P0001';
  end if;
  update public.payout_batches set status = 'draft', approved_by = null, approved_at = null, approval_hash = null
   where id = v_batch and status = 'approved';
  return null;
end $$;
drop trigger if exists invalidate_batch_approval on public.payout_items;
create trigger invalidate_batch_approval after insert or update or delete on public.payout_items
  for each row execute function public.invalidate_batch_approval();

-- Builds a batch from closed statements with something payable; payees already
-- in another run for the same month are skipped, never paid twice.
create or replace function public.build_payout_batch(p_period date, p_cadence text default 'monthly')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_batch uuid;
  v_added int := 0;
  v_skip  int := 0;
  r       record;
begin
  if not public.is_owner() then
    raise exception 'Only the owner builds payout runs.' using errcode = '42501';
  end if;
  insert into public.payout_batches (period, cadence, created_by)
  values (date_trunc('month', p_period)::date, p_cadence, auth.uid()) returning id into v_batch;
  for r in select * from public.payee_periods where period = date_trunc('month', p_period)::date and payable > 0 loop
    begin
      insert into public.payout_items (batch_id, payee_kind, payee_id, period, amount)
      values (v_batch, r.payee_kind, r.payee_id, r.period, r.payable);
      v_added := v_added + 1;
    exception when unique_violation then
      v_skip := v_skip + 1;
    end;
  end loop;
  return jsonb_build_object('batch_id', v_batch, 'items', v_added, 'already_in_another_run', v_skip);
end $$;

create or replace function public.approve_payout_batch(p_batch_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_hash text;
begin
  if not public.is_owner() then
    raise exception 'Only the owner approves payouts.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.payout_batches where id = p_batch_id and status = 'draft') then
    raise exception 'Only a draft batch can be approved.' using errcode = 'P0001';
  end if;
  v_hash := public.batch_hash(p_batch_id);
  update public.payout_batches set status = 'approved', approved_by = auth.uid(), approved_at = now(), approval_hash = v_hash
   where id = p_batch_id;
  return v_hash;
end $$;

-- Simulated release of one item. Calling it again returns the same reference.
create or replace function public.release_payout_item(p_item_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_item  public.payout_items;
  v_batch public.payout_batches;
  v_tr    public.payout_transfers;
  v_holds text[];
begin
  if not public.is_owner() then
    raise exception 'Only the owner releases payouts.' using errcode = '42501';
  end if;
  select * into v_item from public.payout_items where id = p_item_id for update;
  if not found or v_item.status = 'removed' then
    raise exception 'Payout item not found.';
  end if;
  select * into v_tr from public.payout_transfers where item_id = p_item_id;
  if found then
    return jsonb_build_object('reference', v_tr.reference, 'outcome', v_tr.outcome, 'repeat', true);
  end if;
  select * into v_batch from public.payout_batches where id = v_item.batch_id;
  if v_batch.status <> 'approved' or v_batch.approval_hash is distinct from public.batch_hash(v_batch.id) then
    raise exception 'The batch changed after approval (or was never approved). Approve it again.' using errcode = 'P0001';
  end if;
  v_holds := public.payee_hold_reasons(v_item.payee_kind, v_item.payee_id);
  if cardinality(v_holds) > 0 then
    raise exception 'Payee on document hold: %.', array_to_string(v_holds, ', ') using errcode = 'P0001';
  end if;
  insert into public.payout_transfers (item_id, reference, amount, released_by)
  values (p_item_id, 'SIM-' || to_char(v_item.period, 'YYYYMM') || '-' || upper(substr(md5(v_item.payee_kind || v_item.payee_id::text), 1, 8)),
          v_item.amount, auth.uid())
  returning * into v_tr;
  update public.payout_items set status = 'released' where id = p_item_id;
  return jsonb_build_object('reference', v_tr.reference, 'outcome', v_tr.outcome, 'repeat', false, 'simulated', true);
end $$;

-- Outcome from the (simulated) bank. "unknown" stays pending until confirmed.
create or replace function public.record_transfer_outcome(p_reference text, p_outcome text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v public.payout_transfers;
begin
  if not public.is_owner() then
    raise exception 'Only the owner records transfer outcomes.' using errcode = '42501';
  end if;
  select * into v from public.payout_transfers where reference = p_reference for update;
  if not found then raise exception 'Transfer not found.'; end if;
  if v.outcome in ('confirmed', 'failed') then
    raise exception 'This transfer is already %.', v.outcome using errcode = 'P0001';
  end if;
  if p_outcome not in ('confirmed', 'failed', 'unknown') then
    raise exception 'Outcome must be confirmed, failed or unknown.' using errcode = 'P0001';
  end if;
  update public.payout_transfers
     set outcome = case when p_outcome = 'unknown' then 'pending' else p_outcome end,
         outcome_at = now(), outcome_note = coalesce(nullif(btrim(coalesce(p_note, '')), ''), outcome_note)
   where id = v.id;
end $$;

-- ---------------------------------------------------------------------------
-- TIER pricing
-- ---------------------------------------------------------------------------
create table if not exists public.pricing_schedules (
  id             uuid primary key default gen_random_uuid(),
  name           text not null,
  processor_id   uuid references public.processors(id),
  program_id     uuid references public.programs(id),
  mode           text not null check (mode in ('marginal', 'all_volume', 'flat', 'pct_fixed')),
  bands          jsonb not null default '[]'::jsonb,   -- [{"upto":1000,"rate":1.20},{"upto":2000,"rate":1.10},{"upto":null,"rate":1.00}]
  flat_rate      numeric(12,4),
  pct            numeric(9,4),
  fixed_fee      numeric(12,4),
  min_fee        numeric(12,4),
  reference_rate numeric(12,4),                         -- owner-only: what it would cost without this deal
  effective_from date not null default current_date,
  effective_to   date,
  created_by     uuid references public.profiles(id),
  created_at     timestamptz not null default now()
);
create index if not exists pricing_schedules_processor_idx on public.pricing_schedules (processor_id);
create index if not exists pricing_schedules_program_idx on public.pricing_schedules (program_id);
create index if not exists pricing_schedules_created_by_idx on public.pricing_schedules (created_by);

-- Marginal bands: each unit is priced at the rate of the band it falls in.
create or replace function public.tier_cost(p_units numeric, p_bands jsonb)
returns numeric language plpgsql immutable set search_path = public as $$
declare
  v_band  jsonb;
  v_lower numeric := 0;
  v_upper numeric;
  v_cost  numeric := 0;
begin
  for v_band in select b from jsonb_array_elements(p_bands) b loop
    v_upper := nullif(v_band ->> 'upto', '')::numeric;
    if p_units > v_lower then
      v_cost := v_cost + (least(p_units, coalesce(v_upper, p_units)) - v_lower) * (v_band ->> 'rate')::numeric;
    end if;
    exit when v_upper is null;
    v_lower := v_upper;
  end loop;
  return round(v_cost, 2);
end $$;

-- All-volume: every unit at the rate of the band the total reaches.
create or replace function public.tier_cost_all_volume(p_units numeric, p_bands jsonb)
returns numeric language sql immutable set search_path = public as $$
  select round(p_units * (select (b ->> 'rate')::numeric from jsonb_array_elements(p_bands) with ordinality x(b, n)
                           where nullif(b ->> 'upto', '') is null or p_units <= (b ->> 'upto')::numeric
                           order by n limit 1), 2)
$$;

-- Percentage + fixed per transaction, with a per-transaction minimum.
create or replace function public.txn_fee(p_amount numeric, p_pct numeric, p_fixed numeric, p_min numeric default 0)
returns numeric language sql immutable set search_path = public as $$
  select round(greatest(p_amount * p_pct / 100 + coalesce(p_fixed, 0), coalesce(p_min, 0)), 2)
$$;

-- Splits a total by weights to the cent; leftover cents go to the largest remainders.
create or replace function public.allocate_weighted(p_total numeric, p_weights numeric[])
returns numeric[] language plpgsql immutable set search_path = public as $$
declare
  v_cents  bigint := round(p_total * 100);
  v_sum    numeric := (select sum(w) from unnest(p_weights) w);
  v_out    bigint[] := '{}';
  v_left   bigint;
  v_i      int;
  r        record;
begin
  if v_sum is null or v_sum = 0 then
    raise exception 'Weights must add up to more than zero.';
  end if;
  for v_i in 1 .. cardinality(p_weights) loop
    v_out := v_out || floor(v_cents * p_weights[v_i] / v_sum)::bigint;
  end loop;
  v_left := v_cents - (select sum(x) from unnest(v_out) x);
  for r in select i, (v_cents * p_weights[i] / v_sum) - floor(v_cents * p_weights[i] / v_sum) as rem
             from generate_series(1, cardinality(p_weights)) i
            order by rem desc, i
            limit v_left loop
    v_out[r.i] := v_out[r.i] + 1;
  end loop;
  return (select array_agg(x::numeric / 100 order by n) from unnest(v_out) with ordinality u(x, n));
end $$;

create or replace function public.schedule_cost(p_schedule_id uuid, p_units numeric, p_txn_amounts numeric[] default null)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare s public.pricing_schedules;
begin
  select * into s from public.pricing_schedules where id = p_schedule_id;
  if not found or not (public.is_private_owner()
                       or (public.is_staff() and public.processor_is_open(s.processor_id) and public.program_is_public(s.program_id))) then
    raise exception 'Schedule not found.';
  end if;
  return case s.mode
    when 'marginal'   then public.tier_cost(p_units, s.bands)
    when 'all_volume' then public.tier_cost_all_volume(p_units, s.bands)
    when 'flat'       then round(p_units * s.flat_rate, 2)
    when 'pct_fixed'  then (select coalesce(sum(public.txn_fee(a, s.pct, s.fixed_fee, s.min_fee)), 0) from unnest(p_txn_amounts) a)
  end;
end $$;

-- Owner-only: what the deal saves against the reference rate.
create or replace function public.schedule_savings(p_schedule_id uuid, p_units numeric)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  s      public.pricing_schedules;
  v_ref  numeric;
  v_cost numeric;
begin
  if not public.is_owner() then
    raise exception 'Schedule not found.';
  end if;
  select * into s from public.pricing_schedules where id = p_schedule_id;
  if not found or not (public.is_private_owner() or public.processor_is_open(s.processor_id)) or s.reference_rate is null then
    raise exception 'Schedule not found.';
  end if;
  v_cost := public.schedule_cost(p_schedule_id, p_units);
  v_ref := round(p_units * s.reference_rate, 2);
  return jsonb_build_object('reference', v_ref, 'actual', v_cost, 'savings', v_ref - v_cost);
end $$;

-- Staff see schedules without the owner-only reference rate. The view applies
-- the same visibility rule as the table policy and hides the rate column.
create or replace view public.pricing_schedules_view with (security_barrier = true) as
select id, name, processor_id, program_id, mode, bands, flat_rate, pct, fixed_fee, min_fee,
       case when public.is_owner() then reference_rate end as reference_rate,
       effective_from, effective_to, created_at
  from public.pricing_schedules
 where public.is_private_owner()
    or (public.is_staff() and public.processor_is_open(processor_id) and public.program_is_public(program_id));

-- ---------------------------------------------------------------------------
-- A8 Restore / handoff: content manifest (counts AND content hashes)
-- ---------------------------------------------------------------------------
create or replace function public.data_manifest()
returns table (table_name text, row_count bigint, content_hash text)
language plpgsql stable security definer set search_path = public as $$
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
    'pricing_schedules', 'audit_log']
  loop
    return query execute format(
      'select %L::text, count(*), coalesce(md5(string_agg(md5(x::text), '''' order by md5(x::text))), md5(''''))
         from public.%I x', t, t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------
alter table public.split_rules         enable row level security;
alter table public.split_rule_steps    enable row level security;
alter table public.line_allocations    enable row level security;
alter table public.line_adjustments    enable row level security;
alter table public.payee_periods       enable row level security;
alter table public.deposits            enable row level security;
alter table public.payee_documents     enable row level security;
alter table public.payee_bank_accounts enable row level security;
alter table public.payout_batches      enable row level security;
alter table public.payout_items        enable row level security;
alter table public.payout_transfers    enable row level security;
alter table public.pricing_schedules   enable row level security;

drop policy if exists split_rules_select on public.split_rules;
create policy split_rules_select on public.split_rules for select to authenticated
  using (public.is_staff() and (merchant_id is null or public.staff_can_see_merchant(merchant_id)));
drop policy if exists split_rules_owner on public.split_rules;
create policy split_rules_owner on public.split_rules for insert to authenticated
  with check (public.is_owner() and (merchant_id is null or public.staff_can_see_merchant(merchant_id)));
drop policy if exists split_rules_owner_update on public.split_rules;
create policy split_rules_owner_update on public.split_rules for update to authenticated
  using (public.is_owner() and (merchant_id is null or public.staff_can_see_merchant(merchant_id)))
  with check (public.is_owner());

drop policy if exists split_rule_steps_select on public.split_rule_steps;
create policy split_rule_steps_select on public.split_rule_steps for select to authenticated
  using (exists (select 1 from public.split_rules r where r.id = rule_id));
drop policy if exists split_rule_steps_owner on public.split_rule_steps;
create policy split_rule_steps_owner on public.split_rule_steps for insert to authenticated
  with check (public.is_owner() and exists (select 1 from public.split_rules r where r.id = rule_id)
              and not exists (select 1 from public.line_allocations a where a.rule_id = split_rule_steps.rule_id));

drop policy if exists line_allocations_select on public.line_allocations;
create policy line_allocations_select on public.line_allocations for select to authenticated
  using ((public.is_staff() and public.staff_can_see_line(residual_line_id))
         or (payee_kind = 'iso' and payee_id = public.my_iso_partner_id() and public.line_is_public(residual_line_id)));

drop policy if exists line_adjustments_select on public.line_adjustments;
create policy line_adjustments_select on public.line_adjustments for select to authenticated
  using ((public.is_staff() and public.staff_can_see_line(residual_line_id))
         or (status = 'approved' and iso_partner_id = public.my_iso_partner_id() and public.line_is_public(residual_line_id)));

drop policy if exists payee_periods_select on public.payee_periods;
create policy payee_periods_select on public.payee_periods for select to authenticated
  using (public.is_staff()
         or (payee_kind = 'iso' and payee_id = public.my_iso_partner_id())
         or (payee_kind = 'referral' and payee_id = public.my_referral_partner_id()));

drop policy if exists deposits_select on public.deposits;
create policy deposits_select on public.deposits for select to authenticated
  using (public.is_private_owner() or (public.is_staff() and public.processor_is_open(processor_id)));

drop policy if exists payee_documents_select on public.payee_documents;
create policy payee_documents_select on public.payee_documents for select to authenticated using (public.is_staff());
drop policy if exists payee_documents_insert on public.payee_documents;
create policy payee_documents_insert on public.payee_documents for insert to authenticated with check (public.is_staff());
drop policy if exists payee_bank_select on public.payee_bank_accounts;
create policy payee_bank_select on public.payee_bank_accounts for select to authenticated using (public.is_staff());
drop policy if exists payee_bank_insert on public.payee_bank_accounts;
create policy payee_bank_insert on public.payee_bank_accounts for insert to authenticated with check (public.is_staff());

drop policy if exists payout_batches_select on public.payout_batches;
create policy payout_batches_select on public.payout_batches for select to authenticated using (public.is_staff());
drop policy if exists payout_items_select on public.payout_items;
create policy payout_items_select on public.payout_items for select to authenticated
  using (public.is_staff() or (payee_kind = 'iso' and payee_id = public.my_iso_partner_id() and status = 'released'));
drop policy if exists payout_transfers_select on public.payout_transfers;
create policy payout_transfers_select on public.payout_transfers for select to authenticated using (public.is_staff());

drop policy if exists pricing_schedules_select on public.pricing_schedules;
create policy pricing_schedules_select on public.pricing_schedules for select to authenticated
  using (public.is_private_owner()
         or (public.is_staff() and public.processor_is_open(processor_id) and public.program_is_public(program_id)));
drop policy if exists pricing_schedules_owner on public.pricing_schedules;
create policy pricing_schedules_owner on public.pricing_schedules for insert to authenticated
  with check (public.is_owner() and (public.is_private_owner() or public.processor_is_open(processor_id)));

-- Staff must not read reference rates directly.
revoke all on public.pricing_schedules from authenticated;
grant select (id, name, processor_id, program_id, mode, bands, flat_rate, pct, fixed_fee, min_fee, effective_from, effective_to, created_at)
  on public.pricing_schedules to authenticated;
grant insert on public.pricing_schedules to authenticated;

-- ---------------------------------------------------------------------------
-- Audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['split_rules', 'split_rule_steps', 'line_allocations', 'line_adjustments', 'payee_periods', 'deposits',
                           'payee_documents', 'payee_bank_accounts', 'payout_batches', 'payout_items', 'payout_transfers',
                           'pricing_schedules'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I
                    for each row execute function public.write_audit()', t);
  end loop;
end $$;

revoke all on public.split_rules, public.split_rule_steps, public.line_allocations, public.line_adjustments, public.payee_periods,
  public.deposits, public.payee_documents, public.payee_bank_accounts, public.payout_batches, public.payout_items,
  public.payout_transfers from anon, authenticated;
grant select on public.split_rules, public.split_rule_steps, public.line_allocations, public.line_adjustments, public.payee_periods,
  public.deposits, public.payee_documents, public.payee_bank_accounts, public.payout_batches, public.payout_items,
  public.payout_transfers to authenticated;
grant insert, update on public.split_rules to authenticated;
grant insert on public.split_rule_steps, public.payee_documents, public.payee_bank_accounts to authenticated;
grant all on public.split_rules, public.split_rule_steps, public.line_allocations, public.line_adjustments, public.payee_periods,
  public.deposits, public.payee_documents, public.payee_bank_accounts, public.payout_batches, public.payout_items,
  public.payout_transfers, public.pricing_schedules to service_role;
grant select on public.pricing_schedules_view to authenticated, service_role;

revoke execute on function public.check_split_rule(), public.guard_split_rule(), public.stamp_payee_record(),
  public.invalidate_batch_approval(), public.rule_steps_json(uuid), public.rule_for_line(uuid), public.batch_hash(uuid),
  public.next_open_period(date)
  from public, anon, authenticated;
revoke execute on function public.preview_split(numeric, uuid, jsonb), public.allocate_period(uuid, date),
  public.decide_adjustment(bigint, boolean, text), public.close_payee_period(text, uuid, date),
  public.import_deposits(text, jsonb, text), public.reconciliation(uuid, date),
  public.verify_payee_document(bigint, boolean, text), public.verify_bank_account(bigint, boolean, text),
  public.payee_hold_reasons(text, uuid), public.build_payout_batch(date, text), public.approve_payout_batch(uuid),
  public.release_payout_item(bigint), public.record_transfer_outcome(text, text, text),
  public.schedule_cost(uuid, numeric, numeric[]), public.schedule_savings(uuid, numeric), public.data_manifest()
  from public, anon;
grant execute on function public.preview_split(numeric, uuid, jsonb), public.allocate_period(uuid, date),
  public.decide_adjustment(bigint, boolean, text), public.close_payee_period(text, uuid, date),
  public.import_deposits(text, jsonb, text), public.reconciliation(uuid, date),
  public.verify_payee_document(bigint, boolean, text), public.verify_bank_account(bigint, boolean, text),
  public.payee_hold_reasons(text, uuid), public.build_payout_batch(date, text), public.approve_payout_batch(uuid),
  public.release_payout_item(bigint), public.record_transfer_outcome(text, text, text),
  public.schedule_cost(uuid, numeric, numeric[]), public.schedule_savings(uuid, numeric), public.data_manifest()
  to authenticated, service_role;
grant execute on function public.payee_earnings(text, uuid, date), public.compute_split(numeric, jsonb), public.tier_cost(numeric, jsonb),
  public.tier_cost_all_volume(numeric, jsonb), public.txn_fee(numeric, numeric, numeric, numeric),
  public.allocate_weighted(numeric, numeric[]) to authenticated, service_role;
