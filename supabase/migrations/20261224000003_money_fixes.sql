-- Money fixes: corrections reach every payee, closed statements true up, failed payouts can be sent again,
-- two programs on one processor stay apart, and private accounts stay out of what staff are told.

create or replace function public.eastern_date(p timestamptz) returns date language sql immutable set search_path = public as $$
  select (p at time zone 'America/New_York')::date
$$;

-- ---------------------------------------------------------------------------------------------
-- 1. Shares follow a corrected line. Posted shares never change; the difference is posted next to them.
-- ---------------------------------------------------------------------------------------------
alter table public.line_allocations add column if not exists revision int not null default 0;
alter table public.line_allocations add column if not exists adjustment_id bigint references public.line_adjustments (id);
alter table public.line_allocations drop constraint if exists line_allocations_residual_line_id_seq_key;
create unique index if not exists line_allocations_line_seq_revision on public.line_allocations (residual_line_id, seq, revision);
create index if not exists line_allocations_adjustment_idx on public.line_allocations (adjustment_id);

/* What a line is worth now, with the adjustments that landed in later months. */
create or replace function public.line_amount_now(p_line_id uuid, p_approved_only boolean default false) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select c.corrected_amount from public.residual_corrections c where c.residual_line_id = l.id order by c.id desc limit 1), l.original_amount)
       + coalesce((select sum(j.amount_delta) from public.line_adjustments j where j.residual_line_id = l.id
                    and (j.status = 'approved' or (j.status = 'pending' and not p_approved_only))), 0)
    from public.residual_lines l where l.id = p_line_id
$$;

/* Per payee: the share at this amount, less what is already posted. No rows when the line was never split. */
create or replace function public.split_change(p_line_id uuid, p_amount numeric)
returns table (rule_id uuid, seq int, payee_kind text, payee_id uuid, delta numeric)
language sql stable security definer set search_path = public as $$
  with l as (select * from public.residual_lines where id = p_line_id),
  posted as (select a.seq, sum(a.amount) amt from public.line_allocations a where a.residual_line_id = p_line_id group by a.seq),
  ru as (select a.rule_id from public.line_allocations a where a.residual_line_id = p_line_id order by a.id desc limit 1),
  -- Adjustments approved before this change were booked for the ISO partner only.
  old as (select coalesce(sum(j.partner_delta), 0) amt from public.line_adjustments j where j.residual_line_id = p_line_id and j.status = 'approved'
             and not exists (select 1 from public.line_allocations a where a.adjustment_id = j.id)),
  t as (select (s ->> 'seq')::int seq, s ->> 'payee_kind' pk, (s ->> 'payee_id')::uuid pid, (s ->> 'amount')::numeric amt
          from ru cross join l cross join lateral jsonb_array_elements(public.compute_split(p_amount,
                 (select jsonb_agg(x) from jsonb_array_elements(public.rule_steps_json(ru.rule_id)) x where (x ->> 'seq')::int in (select posted.seq from posted)),
                 l.transactions) -> 'allocations') s)
  select ru.rule_id, t.seq, t.pk, t.pid,
         t.amt - posted.amt - case when t.seq = (select min(z.seq) from t z where z.pk = 'iso' and z.pid = l.iso_partner_id) then old.amt else 0 end
    from t join posted on posted.seq = t.seq cross join ru cross join l cross join old
$$;

create or replace function public.post_split_change(p_line_id uuid, p_amount numeric, p_period date, p_adjustment_id bigint default null) returns int
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  insert into public.line_allocations (residual_line_id, rule_id, seq, payee_kind, payee_id, period, base_amount, amount, revision, adjustment_id)
  select p_line_id, c.rule_id, c.seq, c.payee_kind, c.payee_id, p_period, p_amount, c.delta,
         (select max(revision) + 1 from public.line_allocations where residual_line_id = p_line_id), p_adjustment_id
    from public.split_change(p_line_id, p_amount) c where c.delta <> 0 or p_adjustment_id is not null;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.split_corrected_line() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.post_split_change(new.residual_line_id, public.line_amount_now(new.residual_line_id, true),
                                   (select period from public.residual_lines where id = new.residual_line_id));
  return null;
end $$;
create trigger split_corrected_line after insert on public.residual_corrections for each row execute function public.split_corrected_line();

/* Approved adjustments that count: not on a voided, held or unpublished line. */
create or replace function public.counted_adjustments()
returns table (adjustment_id bigint, line_id uuid, processor_id uuid, merchant_id uuid, iso_partner_id uuid, period date, amount numeric, shares numeric, iso_share numeric, by_rule boolean)
language sql stable security definer set search_path = public as $$
  select j.id, l.id, l.processor_id, l.merchant_id, coalesce(j.iso_partner_id, l.iso_partner_id), j.to_period, j.amount_delta,
         coalesce(a.s, j.partner_delta, 0), coalesce(case when a.s is null then j.partner_delta else a.i end, 0), a.s is not null
    from public.line_adjustments j join public.residual_lines l on l.id = j.residual_line_id
    cross join lateral (select sum(x.amount) s, sum(x.amount) filter (where x.payee_kind = 'iso' and x.payee_id = coalesce(j.iso_partner_id, l.iso_partner_id)) i
                          from public.line_allocations x where x.adjustment_id = j.id) a
   where j.status = 'approved' and not l.voided and not l.held and l.published_at is not null
$$;

-- ---------------------------------------------------------------------------------------------
-- 2. What a payee earned. One list feeds the total, the statement page and the close.
-- ---------------------------------------------------------------------------------------------
-- Rates have four decimals: keep them per item and round once per payee and month.
alter table public.item_payouts alter column amount type numeric(14,4);

create or replace function public.payee_items(p_kind text, p_payee_id uuid, p_period date, p_all boolean)
returns table (source text, line_id uuid, amount numeric)
language sql stable security definer set search_path = public as $$
  select x.source, x.line_id, x.amount from (
    select 'line' source, l.id line_id, v.iso_payout amount from public.residuals_view v join public.residual_lines l on l.id = v.id
     where p_kind = 'iso' and v.iso_partner_id = p_payee_id and v.period = date_trunc('month', p_period)::date
       and not l.held and l.published_at is not null and not exists (select 1 from public.line_allocations a where a.residual_line_id = l.id)
    union all
    select case when a.adjustment_id is null then 'line' else 'adjustment' end, l.id, a.amount from public.line_allocations a join public.residual_lines l on l.id = a.residual_line_id
     where a.payee_kind = p_kind and a.payee_id = p_payee_id and a.period = date_trunc('month', p_period)::date and not l.voided
    union all
    select 'adjustment', c.line_id, c.iso_share from public.counted_adjustments() c
     where p_kind = 'iso' and c.iso_partner_id = p_payee_id and c.period = date_trunc('month', p_period)::date and not c.by_rule) x
   where p_all or public.line_is_public(x.line_id)
  union all
  select 'items', null, round(sum(i.amount), 2) from public.item_payouts i
   where i.payee_kind = p_kind and i.payee_id = p_payee_id and i.period = date_trunc('month', p_period)::date and (p_all or public.merchant_is_public(i.merchant_id))
  having count(*) > 0
$$;

create or replace function public.payee_total(p_kind text, p_payee_id uuid, p_period date, p_all boolean) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0) from public.payee_items(p_kind, p_payee_id, p_period, p_all)
$$;

/* true: every line. false: private accounts left out. null: not allowed. */
create or replace function public.payee_view(p_kind text, p_payee_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case when public.is_private_owner() or public.is_backend() or (p_kind = 'staff' and p_payee_id = auth.uid())
                   or (p_kind = 'iso' and p_payee_id = public.my_iso_partner_id()) or (p_kind = 'referral' and p_payee_id = public.my_referral_partner_id()) then true
              when public.is_owner() or (public.is_staff() and public.module_ok('money', 'view') and p_kind <> 'staff') then false end
$$;

create or replace function public.payee_earnings(p_kind text, p_payee_id uuid, p_period date) returns numeric
language sql stable security definer set search_path = public as $$
  select public.payee_total(p_kind, p_payee_id, p_period, v) from public.payee_view(p_kind, p_payee_id) v where v is not null
$$;

/* The same amounts, one row per line, so a statement always adds up to its total. Staff who see residuals but not money get everything except per-item pay. */
create or replace function public.payee_statement(p_kind text, p_payee_id uuid, p_period date) returns table (source text, line_id uuid, amount numeric)
language sql stable security definer set search_path = public as $$
  select i.source, i.line_id, sum(i.amount) from public.payee_view(p_kind, p_payee_id) v cross join lateral public.payee_items(p_kind, p_payee_id, p_period, coalesce(v, false)) i
   where v is not null or (p_kind <> 'staff' and i.source <> 'items' and public.is_staff() and public.module_ok('residuals', 'view')) group by 1, 2
$$;

-- ---------------------------------------------------------------------------------------------
-- 3. Closing a partner statement.
-- ---------------------------------------------------------------------------------------------
alter table public.payee_periods add column if not exists true_up numeric(14,2) not null default 0;
alter table public.payee_periods add column if not exists true_ups jsonb not null default '[]'::jsonb;
alter table public.payee_periods add column if not exists opening boolean not null default false;
comment on column public.payee_periods.true_up is 'Changes to earlier closed statements, paid or recovered here. true_ups lists them by month.';
alter table public.payee_periods disable trigger payee_periods_append_only;
update public.payee_periods p set opening = true where p.earnings = 0 and p.carried_in > 0 and p.recovered = 0
   and not exists (select 1 from public.payee_periods q where q.payee_kind = p.payee_kind and q.payee_id = p.payee_id and q.period < p.period);
alter table public.payee_periods enable trigger payee_periods_append_only;

create or replace function public.set_opening_balance(p_kind text, p_payee_id uuid, p_before date, p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
declare v_period date := (date_trunc('month', p_before) - interval '1 month')::date;
begin
  if not public.is_owner() then raise exception 'Only the owner can set an opening balance.' using errcode = '42501'; end if;
  if p_amount < 0 then raise exception 'Enter the amount still to recover as a positive number.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id) then
    raise exception 'This partner already has closed statements.' using errcode = 'P0001'; end if;
  insert into public.payee_periods (payee_kind, payee_id, period, earnings, carried_in, recovered, carried_out, payable, closed_by, opening)
  values (p_kind, p_payee_id, v_period, 0, p_amount, 0, p_amount, 0, auth.uid(), true);
end $$;

create or replace function public.close_payee_period(p_kind text, p_payee_id uuid, p_period date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_period date := date_trunc('month', p_period)::date;
  v_prev   public.payee_periods;
  v_start  date;
  v_month  date;
  v_diff   numeric(14,2);
  v_true   numeric(14,2) := 0;
  v_trues  jsonb := '[]';
  v_earn   numeric(14,2);
  v_total  numeric(14,2);
  v_in     numeric(14,2);
  v_apply  numeric(14,2) := 0;
  v_row    public.payee_periods;
begin
  if not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner closes partner statements.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtext('mb-close:' || p_kind || ':' || p_payee_id));
  if exists (select 1 from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id and period >= v_period) then
    raise exception 'This statement (or a later one) is already closed.' using errcode = 'P0001';
  end if;
  select * into v_prev from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id
   order by period desc limit 1;
  -- Months up to an opening balance were settled before the CRM.
  select coalesce((select (max(period) + interval '1 month')::date from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id and opening),
                  least((select min(period) from public.residual_lines), (select min(period) from public.item_payouts)), v_period) into v_start;
  select max(l.period) into v_month from public.residual_lines l left join lateral public.rule_for_line(l.id) r on true
   where l.period between least(v_start, v_period) and v_period and not l.voided and not l.held and l.published_at is not null
     and not exists (select 1 from public.line_allocations a where a.residual_line_id = l.id)
     and (r.rule_id is not null or public.line_lacks_terms(l.id))
     and ((p_kind = 'iso' and l.iso_partner_id = p_payee_id)
          or exists (select 1 from public.split_rule_steps s where s.rule_id = r.rule_id and s.payee_kind = p_kind and s.payee_id = p_payee_id));
  if v_month is not null then
    raise exception 'Apply the split rules for % first: some lines for this payee are not split yet.', to_char(v_month, 'Mon YYYY') using errcode = 'P0001';
  end if;
  -- An earlier month that changed after its statement closed is settled here, once.
  for v_month in select generate_series(v_start, v_period - interval '1 month', interval '1 month')::date loop
    v_diff := public.payee_total(p_kind, p_payee_id, v_month, true)
            - coalesce((select sum(q.earnings) from public.payee_periods q where q.payee_kind = p_kind and q.payee_id = p_payee_id and q.period = v_month), 0)
            - coalesce((select sum((t ->> 'amount')::numeric) from public.payee_periods q cross join lateral jsonb_array_elements(q.true_ups) t
                         where q.payee_kind = p_kind and q.payee_id = p_payee_id and (t ->> 'period')::date = v_month), 0);
    continue when v_diff = 0;
    if v_prev.period is null or v_month > v_prev.period then
      raise exception 'Close % first: it has earnings that are not on a statement yet. If they were settled before the CRM, record an opening balance.', to_char(v_month, 'Mon YYYY') using errcode = 'P0001';
    end if;
    v_true := v_true + v_diff;
    v_trues := v_trues || jsonb_build_object('period', v_month, 'amount', v_diff);
  end loop;
  v_in := coalesce(v_prev.carried_out, 0);
  v_earn := public.payee_total(p_kind, p_payee_id, v_period, true);
  v_total := v_earn + v_true;
  if v_total > 0 then
    v_apply := least(v_in, v_total);
  end if;
  insert into public.payee_periods (payee_kind, payee_id, period, earnings, true_up, true_ups, carried_in, recovered, carried_out, payable, closed_by)
  values (p_kind, p_payee_id, v_period, v_earn, v_true, v_trues, v_in, v_apply,
          v_in - v_apply + greatest(-v_total, 0), greatest(v_total - v_apply, 0), auth.uid())
  returning * into v_row;
  return to_jsonb(v_row);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Corrections.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.request_correction(p_line_id uuid, p_amount numeric, p_reason text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_line    public.residual_lines;
  v_current numeric(14,2);
  v_id      bigint;
begin
  perform public.require_module('residuals', 'edit');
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
  if exists (select 1 from public.line_adjustments where residual_line_id = p_line_id and status = 'pending') then
    raise exception 'An adjustment for this line is waiting for a decision. Decide it first.' using errcode = 'P0001';
  end if;
  v_current := public.line_amount_now(p_line_id);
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
end $function$;

-- A line that already has an adjustment in a later month keeps its own month: the next change goes to a later month too.
CREATE OR REPLACE FUNCTION public.decide_correction(p_request_id bigint, p_approve boolean, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  if p_approve then
    if exists (select 1 from public.line_adjustments where residual_line_id = v_line.id and status = 'pending') then
      raise exception 'An adjustment for this line is waiting for a decision. Decide it first.' using errcode = 'P0001';
    end if;
    v_cur := public.line_amount_now(v_line.id);
    if v_cur = v_req.proposed_amount then
      raise exception 'The line is already %. Reject this request.', v_cur using errcode = 'P0001';
    end if;
  end if;
  if p_approve and (public.is_period_locked(v_line.period) or exists (select 1 from public.line_adjustments where residual_line_id = v_line.id and status = 'approved')) then
    -- The closed month stays exactly as it was paid. The difference goes to the
    -- next open month as a linked adjustment that the owner reviews again.
    insert into public.line_adjustments (residual_line_id, correction_request_id, from_period, to_period, previous_amount,
                                         revised_amount, amount_delta, iso_partner_id, partner_delta, reason, created_by)
    values (v_line.id, v_req.id, v_line.period, public.next_open_period(v_line.period), v_cur, v_req.proposed_amount,
            v_req.proposed_amount - v_cur, v_line.iso_partner_id,
            case when exists (select 1 from public.line_allocations where residual_line_id = v_line.id)
                 then (select coalesce(sum(delta), 0) from public.split_change(v_line.id, v_req.proposed_amount) where payee_kind = 'iso' and payee_id = v_line.iso_partner_id)
                 else round(v_req.proposed_amount * v_line.split_pct / 100, 2) - round(v_cur * v_line.split_pct / 100, 2) end,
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
end $function$;

CREATE OR REPLACE FUNCTION public.decide_adjustment(p_adjustment_id bigint, p_approve boolean, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  if p_approve then
    if public.line_amount_now(v.residual_line_id, true) <> v.previous_amount then
      raise exception 'The line changed after this was prepared. Reject it and request the correction again.' using errcode = 'P0001';
    end if;
    -- The month it was meant for may have closed while it waited.
    if public.is_period_locked(v.to_period) then v.to_period := public.next_open_period(v.to_period); end if;
    perform public.post_split_change(v.residual_line_id, v.revised_amount, v.to_period, v.id);
  end if;
  update public.line_adjustments set status = case when p_approve then 'approved' else 'rejected' end, to_period = v.to_period,
         decided_by = auth.uid(), decided_at = now(), decision_note = btrim(p_note)
   where id = p_adjustment_id;
end $function$;

CREATE OR REPLACE FUNCTION public.decide_ambiguous_row(p_exception_id bigint, p_decision text, p_line_id uuid, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    if exists (select 1 from public.line_adjustments where residual_line_id = p_line_id and status <> 'rejected') then
      raise exception 'This line has an adjustment in a later month. Reject this row and correct the line instead.' using errcode = 'P0001';
    end if;
    insert into public.residual_corrections (residual_line_id, previous_amount, corrected_amount, reason)
    values (p_line_id, 0, v_ex.amount, 'Replacement approved: ' || btrim(p_note));
    update public.statement_exceptions set status = 'resolved', resolution = 'replaced', note = btrim(p_note),
           resolved_by = auth.uid(), resolved_at = now()
     where residual_line_id = p_line_id and kind = 'missing_row' and status = 'open';
    v_line := p_line_id;
  elsif p_decision = 'add' then
    select * into v_import from public.residual_imports where id = v_ex.import_id;
    if v_import.voided_at is not null then raise exception 'That import was voided. Import the file again.' using errcode = 'P0001'; end if;
    v_line := public.post_statement_line(v_import, v_ex.merchant_id, v_ex.mid, v_ex.details ->> 'dba', v_ex.details ->> 'line_type',
                                         v_ex.amount, (v_ex.details ->> 'volume')::numeric, (v_ex.details ->> 'txns')::int,
                                         v_ex.details ->> 'source_id', (v_ex.details ->> 'row_no')::int);
  elsif p_decision <> 'reject' then
    raise exception 'Decision must be replace, add or reject.' using errcode = 'P0001';
  end if;

  update public.statement_exceptions
     set status = case when p_decision = 'reject' then 'rejected' else 'resolved' end,
         resolution = p_decision, note = btrim(p_note), resolved_by = auth.uid(), resolved_at = now(),
         residual_line_id = coalesce(residual_line_id, case when p_decision = 'add' then v_line end)
   where id = p_exception_id;
  return jsonb_build_object('status', p_decision, 'line_id', v_line);
end $function$;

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
    begin
      update public.residual_lines set merchant_id = v_m.id, program_id = v_m.program_id where id = v_line.id;
    exception when unique_violation then
      raise exception 'This line is already in the ledger for that account. Exclude this row instead.' using errcode = 'P0001';
    end;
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

-- ---------------------------------------------------------------------------------------------
-- 5. Splitting. A closed month is not split again, and a partner set later does not rewrite published lines.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.allocate_period(p_processor_id uuid, p_period date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  if public.is_period_locked(p_period) then
    raise exception '% is closed. Reopen the month before applying split rules.', to_char(p_period, 'Mon YYYY') using errcode = 'P0001';
  end if;
  -- Lines corrected after they were split, before the difference was posted automatically.
  for v_line in
    select l.* from public.residual_lines l
     where l.processor_id = p_processor_id and l.period = date_trunc('month', p_period)::date and not l.voided
       and exists (select 1 from public.line_allocations a where a.residual_line_id = l.id)
  loop
    if public.post_split_change(v_line.id, public.line_amount_now(v_line.id, true), v_line.period) > 0 then v_posted := v_posted + 1; end if;
  end loop;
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
end $function$;

CREATE OR REPLACE FUNCTION public.attribute_unassigned_lines()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if old.iso_partner_id is null and new.iso_partner_id is not null then
    update public.residual_lines l
       set iso_partner_id = new.iso_partner_id,
           split_pct = coalesce(new.split_pct_override,
                                (select default_split_pct from public.iso_partners where id = new.iso_partner_id), 0)
     where l.merchant_id = new.id and l.iso_partner_id is null and l.published_at is null and not l.voided and not public.is_period_locked(l.period);
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.retained_lines(p_from date, p_to date)
 RETURNS TABLE(line_id uuid, period date, processor_id uuid, merchant_id uuid, gross numeric, shares numeric, retained numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select v.id, v.period, v.processor_id, v.merchant_id, v.current_amount, x.shares, v.current_amount - x.shares
    from public.residuals_view v
    cross join lateral (select case when exists (select 1 from public.line_allocations a where a.residual_line_id = v.id and a.adjustment_id is null)
                                    then (select coalesce(sum(a.amount), 0) from public.line_allocations a where a.residual_line_id = v.id and a.adjustment_id is null)
                                    else coalesce(v.iso_payout, 0) end shares) x
   where v.period between date_trunc('month', p_from)::date and p_to
     and not v.held and v.published_at is not null
     and (public.is_private_owner() or public.is_backend() or public.line_is_public(v.id))
$function$;

CREATE OR REPLACE FUNCTION public.performance_lines()
 RETURNS TABLE(period date, processor_id uuid, merchant_id uuid, iso_partner_id uuid, gross numeric, shares numeric, iso_share numeric, volume numeric, transactions bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select r.period, r.processor_id, r.merchant_id, l.iso_partner_id, r.gross, r.shares,
         case when exists (select 1 from public.line_allocations a where a.residual_line_id = l.id and a.adjustment_id is null) then coalesce((select sum(a.amount) from public.line_allocations a where a.residual_line_id = l.id and a.adjustment_id is null and a.payee_kind = 'iso' and a.payee_id = l.iso_partner_id), 0) when l.iso_partner_id is null then 0 else r.shares end, l.volume, l.transactions::bigint
    from public.retained_lines('2000-01-01', '2999-12-31') r join public.residual_lines l on l.id = r.line_id
  union all
  select c.period, c.processor_id, c.merchant_id, c.iso_partner_id, c.amount, c.shares, c.iso_share, null, null
    from public.counted_adjustments() c where public.is_private_owner() or public.line_is_public(c.line_id)
$function$;

CREATE OR REPLACE FUNCTION public.owner_profit(p_from date, p_to date)
 RETURNS TABLE(month date, gross numeric, partner_shares numeric, retained numeric, salaries numeric, commissions numeric, overhead numeric, service numeric, net numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.is_owner() then raise exception 'Only the owner can see profit.' using errcode = '42501'; end if;
  return query
  with months as (select generate_series(date_trunc('month', p_from), date_trunc('month', p_to), '1 month')::date m),
  inc as (select l.period, sum(l.gross) g, sum(l.shares) s, sum(l.retained) r from public.retained_lines(p_from, p_to) l group by 1),
  adj as (select j.period, sum(j.amount) d, sum(j.shares) pd from public.counted_adjustments() j
           where public.is_private_owner() or public.line_is_public(j.line_id) group by 1),
  ex as (select date_trunc('month', e.incurred_on)::date m, sum(e.amount) filter (where e.kind = 'salary') sal, sum(e.amount) filter (where e.kind = 'commission') com,
                sum(e.amount) filter (where e.kind = 'overhead') ovh, sum(e.amount) filter (where e.kind = 'service') svc
           from public.business_expenses e where e.voided_at is null and e.incurred_on between p_from and p_to
            and (public.is_private_owner() or public.merchant_is_public(e.merchant_id)) group by 1),
  -- Fixed per-item payouts are a commission cost of the month they belong to.
  itm as (select x.period, sum(x.a) a from (select i.period, round(sum(i.amount), 2) a from public.item_payouts i where (public.is_private_owner() or public.merchant_is_public(i.merchant_id)) group by i.period, i.payee_kind, i.payee_id) x group by 1)
  select months.m, coalesce(inc.g, 0) + coalesce(adj.d, 0), coalesce(inc.s, 0) + coalesce(adj.pd, 0),
         coalesce(inc.r, 0) + coalesce(adj.d, 0) - coalesce(adj.pd, 0),
         coalesce(ex.sal, 0), coalesce(ex.com, 0) + coalesce(itm.a, 0), coalesce(ex.ovh, 0), coalesce(ex.svc, 0),
         coalesce(inc.r, 0) + coalesce(adj.d, 0) - coalesce(adj.pd, 0) - coalesce(ex.sal, 0) - coalesce(ex.com, 0) - coalesce(itm.a, 0) - coalesce(ex.ovh, 0) - coalesce(ex.svc, 0)
    from months left join inc on inc.period = months.m left join adj on adj.period = months.m left join ex on ex.m = months.m left join itm on itm.period = months.m
   order by 1;
end $function$;

CREATE OR REPLACE FUNCTION public.value_portfolio(p_as_of date, p_months integer, p_multiple numeric, p_source text, p_save boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_to date := date_trunc('month', p_as_of)::date; v_from date; v_avg numeric; v_have int; v_need int; v_gaps jsonb; v_top jsonb; v_warn text[] := '{}'; r jsonb; v_priv boolean := public.is_private_owner();
begin
  if not v_priv then raise exception 'Only the designated owner, signed in with two steps, can value the portfolio.' using errcode = '42501'; end if;
  if p_months not between 1 and 24 or p_multiple is null or p_multiple < 0 then raise exception 'Choose 1 to 24 months and a multiple.' using errcode = 'P0001'; end if;
  v_from := (v_to - make_interval(months => p_months - 1))::date;
  -- A month without a statement is unknown. It lowers coverage; it is not averaged in as zero.
  with vl as materialized (select l.period, l.processor_id, l.merchant_id, l.gross - l.shares retained from public.performance_lines() l where l.period between v_from and v_to),
  exp as (select p.id, p.name, g::date per from public.processors p cross join generate_series(v_from, v_to, interval '1 month') g where exists (select 1 from public.merchants m where m.processor_id = p.id and m.merged_into is null and m.live_since < g + interval '1 month' and coalesce(m.closed_on, 'infinity') > g)),
  got as (select e.*, exists (select 1 from vl l where l.processor_id = e.id and l.period = e.per) ok from exp e),
  -- Fixed per-item payouts come off what is kept; months are still counted from statements only.
  net as (select processor_id, merchant_id, retained from vl union all
          select m.processor_id, i.merchant_id, -i.amount from public.item_payouts i join public.merchants m on m.id = i.merchant_id
           where i.period between v_from and v_to and exists (select 1 from vl where vl.processor_id = m.processor_id and vl.period = i.period)),
  bm as (select merchant_id, sum(retained) s from net group by 1),
  bp as (select n.processor_id, sum(n.retained) s, sum(n.retained) / (select count(distinct vl.period) from vl where vl.processor_id = n.processor_id) a from net n group by 1)
  select count(*) filter (where ok), count(*), coalesce(jsonb_agg(jsonb_build_object('processor', name, 'month', per) order by per, name) filter (where not ok), '[]'), (select sum(a) from bp),
         jsonb_build_object('largest_merchant', (select jsonb_build_object('name', m.dba_name, 'pct', round(x.s / nullif((select sum(s) from bm), 0) * 100, 1)) from bm x left join public.merchants m on m.id = x.merchant_id order by x.s desc limit 1),
                            'largest_processor', (select jsonb_build_object('name', p.name, 'pct', round(x.s / nullif((select sum(s) from bp), 0) * 100, 1)) from bp x join public.processors p on p.id = x.processor_id order by x.s desc limit 1))
    into v_have, v_need, v_gaps, v_avg, v_top from got;
  if v_avg is null then return jsonb_build_object('value', null, 'reason', 'No verified income in this window.', 'as_of', p_as_of); end if;
  if v_have < v_need then v_warn := v_warn || format('%s of %s expected statements are missing, so the average may be wrong', v_need - v_have, v_need); end if;
  if (v_top -> 'largest_merchant' ->> 'pct')::numeric > 20 then v_warn := v_warn || 'One merchant is more than 20% of the income'::text; end if;
  if (v_top -> 'largest_processor' ->> 'pct')::numeric > 60 then v_warn := v_warn || 'One processor is more than 60% of the income'::text; end if;
  r := jsonb_build_object('as_of', p_as_of, 'from', v_from, 'to', v_to, 'monthly', round(v_avg, 2), 'multiple', p_multiple, 'value', round(v_avg * p_multiple, 2), 'coverage_pct', round(v_have::numeric / nullif(v_need, 0) * 100, 1), 'missing', v_gaps, 'concentration', v_top, 'warnings', to_jsonb(v_warn), 'source', p_source, 'note', 'An estimate from recorded income and your multiple. Not an offer, an appraisal or a guaranteed price.');
  if p_save then insert into public.portfolio_valuations (as_of, months, multiple, basis_source, result) values (p_as_of, p_months, p_multiple, p_source, r); end if;
  return r;
end $function$;

CREATE OR REPLACE FUNCTION public.solve_item_fee(p_items numeric, p_eligible numeric, p_partner_pct numeric, p_target numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
declare v numeric; f numeric; rem numeric;
begin
  if p_items is null or p_eligible is null or p_partner_pct is null or p_target is null then return jsonb_build_object('result', 'inconclusive', 'missing', to_jsonb(array_remove(array[case when p_items is null then 'successful items' end, case when p_eligible is null then 'eligible amount' end, case when p_partner_pct is null then 'partner share' end, case when p_target is null then 'target' end], null))); end if;
  if p_items <= 0 or p_partner_pct < 0 or p_partner_pct >= 100 then return jsonb_build_object('result', 'inconclusive', 'missing', jsonb_build_array('usable item count and share')); end if;
  v := (p_eligible - p_target / (1 - p_partner_pct / 100)) / p_items;
  if v < 0 then return jsonb_build_object('result', 'impossible', 'best_possible', round(p_eligible * (1 - p_partner_pct / 100), 2)); end if;
  f := floor(v * 10000) / 10000; rem := p_eligible - round(f * p_items, 2);
  return jsonb_build_object('result', 'solved', 'max_fee', trim_scale(f), 'fees', round(f * p_items, 2), 'before_share', round(rem, 2), 'partner', round(rem * p_partner_pct / 100, 2), 'retained', round(rem - round(rem * p_partner_pct / 100, 2), 2));
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 6. A payout the bank refused can be sent once more, with its own reference.
-- ---------------------------------------------------------------------------------------------
alter table public.payout_transfers add column if not exists attempt int not null default 1;
alter table public.payout_transfers drop constraint if exists payout_transfers_item_id_key;
create unique index if not exists payout_transfers_item_attempt on public.payout_transfers (item_id, attempt);
create unique index if not exists payout_transfers_one_live on public.payout_transfers (item_id) where outcome <> 'failed';

CREATE OR REPLACE FUNCTION public.release_payout_item(p_item_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_item public.payout_items; v_batch public.payout_batches; v_tr public.payout_transfers; v_holds text[]; v_dec text;
begin
  if not public.is_owner() then raise exception 'Only the owner releases payouts.' using errcode = '42501'; end if;
  select * into v_item from public.payout_items where id = p_item_id for update;
  if not found or v_item.status = 'removed' then raise exception 'Payout item not found.'; end if;
  select * into v_tr from public.payout_transfers where item_id = p_item_id order by attempt desc limit 1;
  if found and v_tr.outcome <> 'failed' then return jsonb_build_object('reference', v_tr.reference, 'outcome', v_tr.outcome, 'repeat', true); end if;
  select * into v_batch from public.payout_batches where id = v_item.batch_id;
  v_holds := public.payee_hold_reasons(v_item.payee_kind, v_item.payee_id);
  if v_batch.status <> 'approved' or v_batch.approval_hash is distinct from public.batch_hash(v_batch.id) then
    raise exception 'The batch changed after approval (or was never approved). Approve it again.%', case when cardinality(v_holds) > 0 then ' Payee on document hold: ' || array_to_string(v_holds, ', ') || '.' else '' end using errcode = 'P0001';
  end if;
  if cardinality(v_holds) > 0 then raise exception 'Payee on document hold: %.', array_to_string(v_holds, ', ') using errcode = 'P0001'; end if;
  select decision into v_dec from public.termination_reviews where payee_kind = v_item.payee_kind and payee_id = v_item.payee_id and earned_period = v_item.period;
  if v_dec is not null and v_dec <> 'pay' then raise exception 'The partnership ended. The owner''s decision for this month is "%".', replace(v_dec, '_', ' ') using errcode = 'P0001'; end if;
  insert into public.payout_transfers (item_id, attempt, reference, amount, released_by) values (p_item_id, coalesce(v_tr.attempt, 0) + 1, 'SIM-' || to_char(v_item.period, 'YYYYMM') || '-' || upper(substr(md5(v_item.payee_kind || v_item.payee_id::text), 1, 8)) || case when v_tr.id is null then '' else '-' || v_tr.attempt + 1 end, v_item.amount, auth.uid()) returning * into v_tr;
  update public.payout_items set status = 'released' where id = p_item_id and status <> 'released';
  return jsonb_build_object('reference', v_tr.reference, 'outcome', v_tr.outcome, 'repeat', false, 'simulated', true);
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 7. Statement totals, and private accounts in summaries. Anyone but the designated owner sees figures
--    without private accounts, with a flag that says so whether or not there are any.
-- ---------------------------------------------------------------------------------------------
alter table public.residual_imports add column if not exists program_id uuid references public.programs (id);
alter table public.residual_imports add column if not exists partial boolean not null default false;
alter table public.residual_imports add column if not exists added_total numeric(14,2);
-- Logins read this table column by column (the row notes are kept back), so new columns are granted by name.
grant select (program_id, partial, added_total) on public.residual_imports to authenticated;
create index if not exists residual_imports_program_idx on public.residual_imports (program_id);
comment on column public.residual_imports.added_total is 'What a partial file adds to the statement: new rows and changed amounts, not rows already on file.';

/* The rows of a file that belong to private accounts. residual_imports holds the figures without them. */
create table if not exists public.import_private_parts (
  import_id     uuid primary key references public.residual_imports (id),
  total_rows    int not null default 0,
  inserted_rows int not null default 0,
  held_rows     int not null default 0,
  control_total numeric(14,2) not null default 0,
  added_total   numeric(14,2) not null default 0,
  issues        jsonb not null default '[]'::jsonb
);
alter table public.import_private_parts enable row level security;
create policy import_private_parts_owner on public.import_private_parts for select to authenticated using ((select public.is_private_owner()));
revoke all on public.import_private_parts from anon, authenticated;
grant select on public.import_private_parts to authenticated;
grant select, insert, update, delete on public.import_private_parts to service_role;

create or replace function public.import_has_private(p_import_id uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.import_private_parts where import_id = p_import_id)
$$;
-- The original file lists every account in it.
create policy residual_import_files_private on public.residual_import_files as restrictive for select to authenticated
  using ((select public.is_private_owner()) or not public.import_has_private(import_id));

-- Files already imported.
insert into public.import_private_parts (import_id, total_rows, inserted_rows, held_rows, control_total, added_total)
select l.import_id, count(*), count(*), count(*) filter (where l.held), sum(l.original_amount), sum(l.original_amount)
  from public.residual_lines l where l.processor_id is not null and public.processor_is_open(l.processor_id) and not public.line_is_public(l.id) group by 1;
update public.residual_imports i
   set total_rows = greatest(i.total_rows - p.total_rows, 0), inserted_rows = greatest(i.inserted_rows - p.inserted_rows, 0), held_rows = greatest(i.held_rows - p.held_rows, 0),
       inserted_amount = i.inserted_amount - p.added_total, control_total = i.control_total - p.control_total,
       held_amount = (select coalesce(sum(l.original_amount), 0) from public.residual_lines l where l.import_id = i.id and l.held and public.line_is_public(l.id)),
       issues = (select coalesce(jsonb_agg(x), '[]') from jsonb_array_elements(i.issues) x
                  where not exists (select 1 from public.residual_lines l where l.import_id = i.id and l.mid = x ->> 'mid' and not public.line_is_public(l.id)))
  from public.import_private_parts p where p.import_id = i.id;

/* The latest full file per program, plus the partial files that came after it. */
drop function public.statement_total(uuid, date);
create function public.statement_total(p_processor_id uuid, p_period date, p_all boolean default true) returns numeric
language sql stable security definer set search_path = public as $$
  with i as (select coalesce(r.program_id, y.program_id) program_id, r.partial, r.created_at, r.control_total + case when p_all then coalesce(x.control_total, 0) else 0 end control,
                    coalesce(r.added_total, r.control_total) + case when p_all then coalesce(x.added_total, 0) else 0 end added
               from public.residual_imports r left join public.import_private_parts x on x.import_id = r.id left join public.import_layouts y on y.id = r.layout_id
              where r.processor_id = p_processor_id and r.period = date_trunc('month', p_period)::date and r.voided_at is null and r.control_total is not null),
  f as (select distinct on (program_id) program_id, created_at, control from i where not partial order by program_id, created_at desc)
  select sum(a) from (select control a from f
                      union all select i.added from i left join f on f.program_id is not distinct from i.program_id
                       where i.partial and (f.created_at is null or i.created_at > f.created_at)) x
$$;

/* The owner decided this row stays out of income for good. */
create or replace function public.line_excluded(p_line_id uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.statement_exceptions e where e.residual_line_id = p_line_id and e.status = 'rejected' and e.resolution = 'excluded')
$$;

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
  v_all boolean := public.is_private_owner();
begin
  perform public.require_module('money', 'view');
    if not (public.is_private_owner() or (public.is_staff() and public.processor_is_open(p_processor_id))) then
    raise exception 'Processor not found.';
  end if;
  select coalesce(sum(v.current_amount), 0) into e from public.residuals_view v
   where v.processor_id = p_processor_id and v.period = v_period and (v_all or public.line_is_public(v.id));
  s := public.statement_total(p_processor_id, v_period, v_all);
  select coalesce(sum(amount), 0) into d from public.deposits where processor_id = p_processor_id and period = v_period;
  return jsonb_build_object('excludes_private', not v_all, 'expected', e, 'statement', s, 'deposited', d,
                            'statement_gap', coalesce(s, e) - e, 'deposit_gap', e - d,
                            'deposits', (select coalesce(jsonb_agg(jsonb_build_object('reference', reference, 'amount', amount) order by id), '[]')
                                           from public.deposits where processor_id = p_processor_id and period = v_period));
end $function$;

CREATE OR REPLACE FUNCTION public.daily_figures(p_period date)
 RETURNS TABLE(processor_id uuid, processor text, expected numeric, accepted numeric, received numeric, gap numeric, task_open boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v date := date_trunc('month', p_period)::date;
begin
  if not public.is_owner() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return query
  select p.id, p.name,
         (select r.control_total + case when public.is_private_owner() then coalesce(x.control_total, 0) else 0 end from public.residual_imports r left join public.import_private_parts x on x.import_id = r.id where r.processor_id = p.id and r.period = v and r.voided_at is null and r.control_total is not null order by r.created_at limit 1),
         (select coalesce(sum(x.current_amount), 0) from public.residuals_view x where x.processor_id = p.id and x.period = v and not x.held and x.published_at is not null and (public.is_private_owner() or public.line_is_public(x.id))),
         (select sum(d.amount) from public.deposits d where d.processor_id = p.id and d.period = v),
         (select coalesce(sum(x.current_amount), 0) from public.residuals_view x where x.processor_id = p.id and x.period = v and not x.held and x.published_at is not null and (public.is_private_owner() or public.line_is_public(x.id)))
           - (select sum(d.amount) from public.deposits d where d.processor_id = p.id and d.period = v),
         exists (select 1 from public.tasks t where t.status = 'open' and t.title like 'Deposit gap: ' || p.name || ' ' || to_char(v, 'Mon YYYY') || '%')
    from public.processors p
   where (public.is_private_owner() or p.visibility = 'open') and exists (select 1 from public.residual_imports r where r.processor_id = p.id and r.period = v and r.voided_at is null)
   order by p.name;
end $function$;

CREATE OR REPLACE FUNCTION public.money_summary(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_iso uuid := public.my_iso_partner_id(); v_all boolean := public.is_private_owner(); v_from date := date_trunc('month', p_from)::date;
begin
  perform public.require_module('money', 'view');
    if not (public.is_staff() or v_iso is not null) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'excludes_private', v_iso is null and not v_all,
    -- Everything the statements say, published or not, less rows the owner excluded, plus later adjustments.
    'expected', case when v_iso is null then (select coalesce(sum(v.current_amount), 0) from public.residuals_view v where v.period between v_from and p_to and (v_all or public.line_is_public(v.id)) and not public.line_excluded(v.id))
      + (select coalesce(sum(c.amount), 0) from public.counted_adjustments() c where c.period between v_from and p_to and (v_all or public.line_is_public(c.line_id))) end,
    'collected', case when v_iso is null then (select coalesce(sum(d.amount), 0) from public.deposits d where d.period between v_from and p_to and (v_all or public.processor_is_open(d.processor_id))) end,
    'earned', (select coalesce(sum(public.payee_earnings(k.kind, k.id, m::date)), 0)
                 from (select 'iso' kind, id from public.iso_partners where v_iso is null or id = v_iso
                       union all select 'referral', id from public.referral_partners where v_iso is null) k
                cross join generate_series(v_from, p_to, '1 month') m),
    'held', case when v_iso is null then (select coalesce(sum(v.current_amount), 0) from public.residuals_view v where v.held and v.period between v_from and p_to and (v_all or public.line_is_public(v.id)) and not public.line_excluded(v.id)) end,
    'approved', (select coalesce(sum(i.amount), 0) from public.payout_items i join public.payout_batches b on b.id = i.batch_id
                  where b.status = 'approved' and i.status = 'pending' and i.period between v_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))),
    'paid', (select coalesce(sum(t.amount), 0) from public.payout_transfers t join public.payout_items i on i.id = t.item_id
              where t.outcome = 'confirmed' and public.eastern_date(t.released_at) between p_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))),
    'awaiting_bank', (select coalesce(sum(t.amount), 0) from public.payout_transfers t join public.payout_items i on i.id = t.item_id
              where t.outcome in ('pending', 'unknown') and public.eastern_date(t.released_at) between p_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))),
    'reversed', (select coalesce(sum(t.amount), 0) from public.payout_transfers t join public.payout_items i on i.id = t.item_id
              where t.outcome = 'failed' and public.eastern_date(t.released_at) between p_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))));
end $function$;

CREATE OR REPLACE FUNCTION public.owner_cash_days(p_from date, p_to date)
 RETURNS TABLE(day date, received numeric, paid_out numeric, expenses numeric, net numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.is_owner() then raise exception 'Only the owner can see profit.' using errcode = '42501'; end if;
  return query
  select x.d, sum(x.r), sum(x.p), sum(x.e), sum(x.r - x.p - x.e) from (
    select received_on d, amount r, 0::numeric p, 0::numeric e from public.deposits where received_on between p_from and p_to
           and (public.is_private_owner() or public.processor_is_open(processor_id))
    union all select public.eastern_date(t.released_at), 0, t.amount, 0 from public.payout_transfers t where t.outcome = 'confirmed' and public.eastern_date(t.released_at) between p_from and p_to
    union all select b.incurred_on, 0, 0, b.amount from public.business_expenses b where b.voided_at is null and b.incurred_on between p_from and p_to
           and (public.is_private_owner() or public.merchant_is_public(b.merchant_id))) x
   group by x.d order by x.d;
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 8. Bank deposits: always dated, and a reference used twice is never dropped without a word.
-- ---------------------------------------------------------------------------------------------
-- A trigger, not a table rule, so a backup that still holds old undated deposits can be restored.
create or replace function public.deposit_needs_date() returns trigger language plpgsql set search_path = public as $$
begin
  if new.received_on is null then raise exception 'Enter the date the bank received this deposit.' using errcode = 'P0001'; end if;
  return new;
end $$;
create trigger deposit_needs_date before insert on public.deposits for each row execute function public.deposit_needs_date();

create or replace function public.import_deposits(p_processor text, p_rows jsonb, p_file_name text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_proc     public.processors;
  v_row      jsonb;
  v_old      public.deposits;
  v_period   date;
  v_on       date;
  v_new      int := 0;
  v_dupes    int := 0;
  v_problems jsonb := '[]';
begin
  perform public.require_module('money', 'edit');
  if not public.is_staff() then
    raise exception 'Only staff can record deposits.' using errcode = '42501';
  end if;
  select * into v_proc from public.processors where lower(btrim(name)) = lower(btrim(p_processor));
  if not found or not (public.is_private_owner() or v_proc.visibility = 'open') then
    raise exception 'Unknown processor "%".', btrim(p_processor) using errcode = 'P0001';
  end if;
  for v_row in select * from jsonb_array_elements(p_rows) loop
    v_period := date_trunc('month', (v_row ->> 'period')::date)::date;
    select * into v_old from public.deposits where processor_id = v_proc.id and reference = btrim(v_row ->> 'reference');
    if found then
      if v_old.amount = round((v_row ->> 'amount')::numeric, 2) and v_old.period = v_period then
        v_dupes := v_dupes + 1;
      else
        v_problems := v_problems || jsonb_build_object('reference', v_old.reference, 'message',
                        format('already recorded as %s for %s', v_old.amount, to_char(v_old.period, 'Mon YYYY')));
      end if;
      continue;
    end if;
    begin v_on := nullif(btrim(v_row ->> 'received_on'), '')::date; exception when others then v_on := null; end;
    if v_on is null then
      v_problems := v_problems || jsonb_build_object('reference', btrim(v_row ->> 'reference'), 'message', 'needs the date the bank received it');
      continue;
    end if;
    insert into public.deposits (processor_id, period, reference, amount, received_on, file_name, created_by)
    values (v_proc.id, v_period, btrim(v_row ->> 'reference'), (v_row ->> 'amount')::numeric, v_on, p_file_name, auth.uid())
    on conflict (processor_id, reference) do nothing;
    if found then v_new := v_new + 1; else v_dupes := v_dupes + 1; end if;
  end loop;
  return jsonb_build_object('inserted', v_new, 'duplicates', v_dupes, 'problems', v_problems);
end $$;

CREATE OR REPLACE FUNCTION public.cpa_summary(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (public.is_owner() or (public.my_role()::text = 'cpa' and public.iso_mfa_satisfied())) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'received', (select coalesce(sum(d.amount), 0) from public.deposits d where d.received_on between p_from and p_to and public.processor_is_open(d.processor_id)),
    -- Deposits recorded before a date was required: not in the total, listed for the accountant.
    'undated', (select coalesce(sum(d.amount), 0) from public.deposits d where d.received_on is null and d.period between date_trunc('month', p_from)::date and p_to and public.processor_is_open(d.processor_id)),
    'paid', (select coalesce(sum(amount), 0) from public.payout_transfers where outcome = 'confirmed' and public.eastern_date(released_at) between p_from and p_to),
    'expenses', (select coalesce(sum(amount), 0) from public.business_expenses e where voided_at is null and incurred_on between p_from and p_to and public.merchant_is_public(e.merchant_id)));
end $function$;

CREATE OR REPLACE FUNCTION public.cpa_export(p_from date, p_to date)
 RETURNS TABLE(entry_type text, entry_date date, reference text, party text, description text, amount numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (public.is_owner() or (public.my_role()::text = 'cpa' and public.iso_mfa_satisfied())) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_to < p_from or p_to - p_from > 1100 then raise exception 'Choose a period of up to three years.' using errcode = 'P0001'; end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'export', 'app', auth.uid()::text, jsonb_build_object('kind', 'cpa', 'from', p_from, 'to', p_to));
  return query
  select * from (
    select 'deposit_received'::text, d.received_on, d.reference, p.name, 'Processor deposit for ' || to_char(d.period, 'Mon YYYY'), d.amount
      from public.deposits d join public.processors p on p.id = d.processor_id where d.received_on between p_from and p_to and p.visibility = 'open'
    union all
    select 'deposit_undated', null, d.reference, p.name, 'Date missing. Processor deposit for ' || to_char(d.period, 'Mon YYYY'), d.amount
      from public.deposits d join public.processors p on p.id = d.processor_id where d.received_on is null and d.period between date_trunc('month', p_from)::date and p_to and p.visibility = 'open'
    union all
    select case when t.outcome = 'failed' then 'partner_payment_failed' else 'partner_payment' end, public.eastern_date(t.released_at), t.reference,
           coalesce((select name from public.iso_partners where i.payee_kind = 'iso' and id = i.payee_id), (select name from public.referral_partners where i.payee_kind = 'referral' and id = i.payee_id), 'Payee'),
           'Share for ' || to_char(i.period, 'Mon YYYY') || case when t.simulated then ' (simulated)' else '' end, case when t.outcome = 'failed' then 0 else -t.amount end
      from public.payout_transfers t join public.payout_items i on i.id = t.item_id
     where t.outcome in ('confirmed', 'failed') and public.eastern_date(t.released_at) between p_from and p_to
    union all
    select e.kind, e.incurred_on, 'EXP-' || e.id, null, e.description, -e.amount from public.business_expenses e
     where e.voided_at is null and e.incurred_on between p_from and p_to and public.merchant_is_public(e.merchant_id)) x(a, b, c, d, e, f)
   order by x.b, x.a, x.c;
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 9. Fixed per-item payouts.
-- ---------------------------------------------------------------------------------------------
/* Settles one recorded item event. Also used again when the same row comes back after the account or rate was added. */
create or replace function public.settle_item_event(p_event_id bigint) returns numeric
language plpgsql security definer set search_path = public as $$
declare
  e public.item_events; v_m public.merchants; v_ids uuid[]; v_hidden boolean; v_period date; v_note text; v_result text; v_sum numeric := 0; v_n int := 0; x record;
  v_all boolean := public.is_private_owner() or public.is_backend();
begin
  select * into e from public.item_events where id = p_event_id for update;
  select array_agg(id), coalesce(bool_or(not public.merchant_is_public(id)), false) into v_ids, v_hidden
    from public.merchants where processor_id = e.processor_id and mid = e.mid and merged_into is null;
  if v_hidden and not v_all and public.processor_is_open(e.processor_id) then
    -- The person importing is only told that the row is held.
    perform public.raise_alert('private-items:' || e.processor_id || ':' || e.mid, 'private_account', 'warning', 'private', null, 'Held items belong to a private account',
                               'MID ' || e.mid || '. Import the item file yourself to release them.', '/items');
  elsif cardinality(v_ids) = 1 then
    select * into v_m from public.merchants where id = v_ids[1];
  end if;
  v_period := date_trunc('month', e.occurred_on)::date;
  if public.is_period_locked(v_period) then v_period := public.next_open_period(v_period); end if;
  v_result := 'recorded';
  if e.status = 'success' then
    if v_m.id is null then v_result := 'held'; v_note := 'Unknown account';
    else
      for x in select distinct on (payee_kind, payee_id) * from public.item_rates i
                where i.program_id = v_m.program_id and (i.merchant_id is null or i.merchant_id = v_m.id) and e.occurred_on between i.effective_from and coalesce(i.effective_to, 'infinity')
                order by payee_kind, payee_id, (merchant_id is not null) desc, effective_from desc loop
        insert into public.item_payouts (event_id, rate_id, merchant_id, payee_kind, payee_id, period, amount) values (e.id, x.id, v_m.id, x.payee_kind, x.payee_id, v_period, x.rate);
        v_sum := v_sum + x.rate; v_n := v_n + 1;
      end loop;
      if v_n = 0 then v_result := 'held'; v_note := 'No approved rate for this account'; else v_result := 'paid'; end if;
    end if;
  elsif e.status = 'partial_refund' then v_result := 'held'; v_note := 'Partial refund: the fixed payout stays until a full reversal is confirmed';
  elsif e.status = 'reversed' then
    for x in select p.* from public.item_payouts p join public.item_events o on o.id = p.event_id
              where o.processor_id = e.processor_id and o.item_ref = e.item_ref and o.status = 'success' loop
      insert into public.item_payouts (event_id, rate_id, merchant_id, payee_kind, payee_id, period, amount, reverses)
      values (e.id, x.rate_id, x.merchant_id, x.payee_kind, x.payee_id, v_period, -x.amount, x.id) on conflict (reverses) do nothing;
      v_sum := v_sum - x.amount; v_n := v_n + 1;
    end loop;
    if v_n = 0 then v_result := 'held'; v_note := 'No paid item to reverse'; else v_result := 'reversed'; end if;
  end if;
  update public.item_events set merchant_id = v_m.id, result = v_result, note = v_note where id = e.id;
  -- A reversal that arrived before its payment has been waiting for this.
  if v_result = 'paid' then
    for x in select id from public.item_events where processor_id = e.processor_id and item_ref = e.item_ref and status = 'reversed' and result = 'held' loop
      v_sum := v_sum + public.settle_item_event(x.id);
    end loop;
  end if;
  return v_sum;
end $$;

create or replace function public.import_items(p_processor_id uuid, p_rows jsonb, p_source text default 'file') returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_old public.item_events; v_event bigint; v_status text; v_on date;
  c_new int := 0; c_dup int := 0; c_held int := 0; c_paid numeric := 0; c_err int := 0; c_released int := 0;
begin
  perform public.require_module('residuals', 'edit');
  if not (public.is_backend() or public.is_private_owner() or (public.is_staff() and public.processor_is_open(p_processor_id))) then
    raise exception 'Processor not found.'; end if;
  if jsonb_array_length(p_rows) > 20000 then raise exception 'Too many rows (max 20,000).' using errcode = 'P0001'; end if;
  perform pg_advisory_xact_lock(hashtext('mb-items:' || p_processor_id));
  for r in select * from jsonb_array_elements(p_rows) loop
    v_status := lower(btrim(r ->> 'status'));
    begin v_on := (r ->> 'date')::date; exception when others then v_on := null; end;
    if coalesce(btrim(r ->> 'item'), '') = '' or v_on is null or v_status is null
       or v_status not in ('success', 'failed', 'declined', 'pending', 'reversed', 'partial_refund') then c_err := c_err + 1; continue; end if;
    select * into v_old from public.item_events where processor_id = p_processor_id and item_ref = btrim(r ->> 'item') and status = v_status;
    if found then
      c_dup := c_dup + 1;
      if v_old.result = 'held' and v_status <> 'partial_refund' then
        c_paid := c_paid + public.settle_item_event(v_old.id);
        if (select result from public.item_events where id = v_old.id) <> 'held' then c_released := c_released + 1; end if;
      end if;
      continue;
    end if;
    insert into public.item_events (processor_id, item_ref, mid, status, amount, occurred_on, source, result, created_by)
    values (p_processor_id, btrim(r ->> 'item'), btrim(r ->> 'mid'), v_status, nullif(r ->> 'amount', '')::numeric, v_on, p_source, 'recorded', auth.uid())
    returning id into v_event;
    c_new := c_new + 1;
    c_paid := c_paid + public.settle_item_event(v_event);
    if (select result from public.item_events where id = v_event) = 'held' then c_held := c_held + 1; end if;
  end loop;
  return jsonb_build_object('new', c_new, 'duplicates', c_dup, 'released', c_released, 'held', c_held, 'errors', c_err, 'net_payout', round(c_paid, 2));
end $$;

-- ---------------------------------------------------------------------------------------------
-- 10. Statement files.
-- ---------------------------------------------------------------------------------------------
-- Two programs on one processor may number their lines the same way.
drop index if exists public.residual_lines_source_id_active;
create unique index residual_lines_source_id_active on public.residual_lines (processor_id, period, source_line_id, coalesce(program_id::text, 'mid:' || mid))
  where not voided and source_line_id is not null;

/* The same undecided row from an earlier file, so a second upload does not ask twice. */
create or replace function public.waiting_change(p_import public.residual_imports, p_mid text, p_line_type text, p_amount numeric, p_used bigint[]) returns bigint
language sql stable security definer set search_path = public as $$
  select e.id from public.statement_exceptions e
   where e.kind = 'ambiguous_change' and e.status = 'open' and e.processor_id = p_import.processor_id and e.period = p_import.period and e.import_id <> p_import.id
     and e.mid = p_mid and e.details ->> 'line_type' = p_line_type and e.amount = p_amount and not (e.id = any (p_used))
   order by e.id limit 1
$$;

CREATE OR REPLACE FUNCTION public.void_import(p_import_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  -- Nothing is left to decide about a voided file or its lines.
  update public.statement_exceptions e set status = 'resolved', resolution = 'import_voided', note = btrim(p_reason), resolved_by = auth.uid(), resolved_at = now()
   where e.status = 'open' and (e.import_id = p_import_id or exists (select 1 from public.residual_lines l where l.id = e.residual_line_id and l.import_id = p_import_id));
  update public.correction_requests r set status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = 'The import was voided: ' || btrim(p_reason)
   where r.status = 'pending' and (r.import_id = p_import_id or exists (select 1 from public.residual_lines l where l.id = r.residual_line_id and l.import_id = p_import_id));
  return jsonb_build_object('status', 'voided', 'import_id', p_import_id, 'lines_voided', v_lines);
end $function$;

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
  -- The designated owner and background jobs work with private accounts; everyone else's rows for them are held.
  v_all       boolean := public.is_private_owner() or public.is_backend();
  v_partial   boolean := coalesce((p_meta ->> 'partial')::boolean, false);
  v_sole      uuid;
  v_hidden    int;
  v_elsewhere int;
  v_held_mids text[] := '{}';
  v_seen      uuid[] := '{}';
  v_used      bigint[] := '{}';
  v_wait      bigint;
  v_no_ids    boolean;
  v_any_plain boolean;
  v_added     numeric(14,2) := 0;
  v_added_p   numeric(14,2) := 0;
  v_said      text;
  p           public.import_private_parts;
begin
  perform public.require_module('residuals', 'edit');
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

  select (array_agg(id))[1] into v_sole from public.programs where processor_id = v_proc.id having count(*) = 1;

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
                                       layout_id, layout_version, headers, program_id, partial)
  values (p_file_name, lower(p_file_sha256), v_proc.name, v_proc.id, v_period, auth.uid(),
          v_layout.id, v_layout.version, v_headers, v_program, v_partial)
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
    source_id text, merchant_id uuid, match_count int, bucket text, earned_at timestamptz, program_id uuid, private boolean
  ) on commit drop;
  create index on pg_temp.mb_rows (bucket);
  create index on pg_temp.mb_rows (source_id);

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
    -- A file that names another processor or month was uploaded in the wrong place.
    v_said := regexp_replace(lower(coalesce(v_row ->> 'processor', '')), '[^a-z0-9]', '', 'g');
    if v_said <> '' and strpos(v_said, regexp_replace(lower(v_proc.name), '[^a-z0-9]', '', 'g')) = 0 and strpos(regexp_replace(lower(v_proc.name), '[^a-z0-9]', '', 'g'), v_said) = 0 then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'error', 'message', format('The file says processor "%s", not %s', v_row ->> 'processor', v_proc.name));
      continue;
    end if;
    if v_row ->> 'period' ~ '^\d{4}-\d{2}' and left(v_row ->> 'period', 7) <> to_char(v_period, 'YYYY-MM') then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', v_row -> 'row', 'mid', v_mid, 'type', 'error', 'message', format('The file says month %s, not %s', left(v_row ->> 'period', 7), to_char(v_period, 'YYYY-MM')));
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

    -- A named program only takes its own accounts.
    select count(*) filter (where c.here), (array_agg(c.id) filter (where c.here))[1], count(*) filter (where c.here and not c.pub), count(*) filter (where not c.pub)
      into v_mcount, v_merchant, v_hidden, v_elsewhere
      from (select m.id, v_program is null or m.program_id = v_program as here, public.merchant_is_public(m.id) or v_proc.visibility <> 'open' as pub
              from public.merchants m where m.processor_id = v_proc.id and m.mid = v_mid and m.merged_into is null) c;
    -- A private account is never the reason given for a hold, and is never attached to someone else's file.
    if (v_hidden > 0 and (not v_all or v_mcount > 1)) or (v_mcount = 0 and v_elsewhere > 0) then
      v_mcount := 0;
      v_held_mids := v_held_mids || v_mid;
    end if;
    v_control := v_control + v_amount;
    insert into pg_temp.mb_rows values ((v_row ->> 'row')::int, v_mid,
      coalesce(nullif(btrim(v_row ->> 'dba_name'), ''), v_mid), v_type, v_amount, v_volume, v_txns, v_sid,
      case when v_mcount = 1 then v_merchant end, v_mcount,
      coalesce(case when v_mcount = 1 then v_merchant::text end, 'mid:' || v_mid) || '|' || v_type, v_earned,
      coalesce(case when v_mcount = 1 then (select m.program_id from public.merchants m where m.id = v_merchant) end, v_program, v_sole), v_mcount = 1 and v_hidden > 0);
  end loop;

  select exists (select 1 from public.residual_lines where processor_id = v_proc.id and period = v_period and source_line_id is null and not voided and import_id <> v_import.id) into v_any_plain;
  -- 2) Rows with a stable source ID: matched by ID, never by amount or order.
  for r in select * from pg_temp.mb_rows where source_id is not null order by row_no loop
    select l.id, l.mid, l.original_amount into v_line
      from public.residual_lines l
     where l.processor_id = v_proc.id and l.period = v_period and l.source_line_id = r.source_id and not l.voided
       and (coalesce(l.program_id, v_sole) is not distinct from r.program_id or ((l.program_id is null or r.program_id is null) and l.mid = r.mid))
       and (v_all or public.line_is_public(l.id))
     order by (l.program_id is not distinct from r.program_id) desc, l.id limit 1;
    if not found then
      -- The same account and type may be on file from before the processor added line IDs.
      select coalesce(array_agg(l.id order by public.line_amount_now(l.id) = r.amount desc, l.id), '{}') into v_missing
        from public.residual_lines l
       where v_any_plain and l.processor_id = v_proc.id and l.period = v_period and l.source_line_id is null and not l.voided and l.import_id <> v_import.id
         and l.line_type = r.line_type and not (l.id = any (v_seen))
         and ((r.merchant_id is not null and l.merchant_id = r.merchant_id) or (r.merchant_id is null and l.merchant_id is null and l.mid = r.mid))
         and not exists (select 1 from pg_temp.mb_rows x where x.bucket = r.bucket and x.source_id is null);
      if cardinality(v_missing) > 0 then
        v_wait := public.waiting_change(v_import, r.mid, r.line_type, r.amount, v_used);
        if public.line_amount_now(v_missing[1]) = r.amount then
          v_seen := v_seen || v_missing[1];
          v_dupes := v_dupes + 1;
          v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'duplicate', 'message', 'Already imported without a line ID — skipped');
        elsif v_wait is not null then
          v_used := v_used || v_wait;
          v_dupes := v_dupes + 1;
          v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'duplicate', 'message', format('%s is already waiting for a decision', r.amount));
        else
          insert into public.statement_exceptions (processor_id, period, import_id, merchant_id, mid, kind, amount, details)
          values (v_proc.id, v_period, v_import.id, r.merchant_id, r.mid, 'ambiguous_change', r.amount, to_jsonb(r) - 'private' || jsonb_build_object('candidates', to_jsonb(v_missing)));
          v_ambiguous := v_ambiguous + 1;
          v_added := v_added + r.amount; v_added_p := v_added_p + case when r.private then r.amount else 0 end;
          v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'held',
                         'message', format('Line %s may be a line already on file without an ID: decide replace, add or reject', r.source_id));
        end if;
        continue;
      end if;
      perform public.post_statement_line(v_import, r.merchant_id, r.mid, r.dba, r.line_type, r.amount, r.volume, r.txns,
                                         r.source_id, r.row_no,
                                         case when r.match_count > 1 then 'ambiguous_account' else 'unknown_account' end, r.earned_at);
      v_inserted := v_inserted + 1;
      v_sum := v_sum + r.amount;
      v_added := v_added + r.amount; v_added_p := v_added_p + case when r.private then r.amount else 0 end;
      continue;
    end if;
    v_seen := v_seen || v_line.id;
    if v_line.mid <> r.mid then
      v_errors := v_errors + 1;
      v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'error',
                     'message', format('Line ID %s already belongs to MID %s', r.source_id, v_line.mid));
      continue;
    end if;
    v_current := public.line_amount_now(v_line.id);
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
      v_added := v_added + r.amount - v_current; v_added_p := v_added_p + case when r.private then r.amount - v_current else 0 end;
      v_issues := v_issues || jsonb_build_object('row', r.row_no, 'mid', r.mid, 'type', 'revision',
                     'message', format('Line %s changed %s → %s: staged for owner approval, balances unchanged',
                                       r.source_id, v_current, r.amount));
    end if;
  end loop;

  -- 3) Rows without IDs: reconcile grouped counts per account + line type.
  for b in select distinct bucket, merchant_id, mid, line_type, match_count, private from pg_temp.mb_rows where source_id is null loop
    v_matched := '{}';
    -- A processor that stopped sending line IDs: compare with the lines that have one.
    v_no_ids := not exists (select 1 from pg_temp.mb_rows x where x.bucket = b.bucket and x.source_id is not null);
    v_new := '[]'::jsonb;
    for r in select * from pg_temp.mb_rows where source_id is null and bucket = b.bucket order by row_no loop
      select x.id into v_hit from (
        select l.id, l.original_amount,
               public.line_amount_now(l.id) cur
          from public.residual_lines l
         where l.processor_id = v_proc.id and l.period = v_period and (l.source_line_id is null or v_no_ids) and not l.voided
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
     where l.processor_id = v_proc.id and l.period = v_period and (l.source_line_id is null or v_no_ids) and not l.voided
       and l.line_type = b.line_type
       and ((b.merchant_id is not null and l.merchant_id = b.merchant_id)
            or (b.merchant_id is null and l.merchant_id is null and l.mid = b.mid))
       and not (l.id = any (v_matched));
    v_seen := v_seen || v_matched || v_missing;

    if jsonb_array_length(v_new) > 0 and cardinality(v_missing) > 0 then
      -- A changed amount next to a missing row: never infer a replacement.
      for v_row in select * from jsonb_array_elements(v_new) loop
        v_wait := public.waiting_change(v_import, b.mid, b.line_type, (v_row ->> 'amount')::numeric, v_used);
        if v_wait is not null then
          v_used := v_used || v_wait;
          v_dupes := v_dupes + 1;
          v_issues := v_issues || jsonb_build_object('row', v_row -> 'row_no', 'mid', b.mid, 'type', 'duplicate', 'message', format('%s is already waiting for a decision', v_row ->> 'amount'));
          continue;
        end if;
        insert into public.statement_exceptions (processor_id, period, import_id, merchant_id, mid, kind, amount, details)
        values (v_proc.id, v_period, v_import.id, b.merchant_id, b.mid, 'ambiguous_change', (v_row ->> 'amount')::numeric,
                v_row - 'private' || jsonb_build_object('candidates', to_jsonb(v_missing)));
        v_ambiguous := v_ambiguous + 1;
        v_added := v_added + (v_row ->> 'amount')::numeric; v_added_p := v_added_p + case when b.private then (v_row ->> 'amount')::numeric else 0 end;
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
        v_added := v_added + (v_row ->> 'amount')::numeric; v_added_p := v_added_p + case when b.private then (v_row ->> 'amount')::numeric else 0 end;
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

  -- 4) A full file: lines already on file that it no longer has, and expected accounts that are absent.
  if not v_partial then
    with gone as (
      insert into public.statement_exceptions (processor_id, period, import_id, residual_line_id, merchant_id, mid, kind, amount, details)
      select v_proc.id, v_period, v_import.id, l.id, l.merchant_id, l.mid, 'missing_row', l.original_amount,
             jsonb_build_object('file_name', p_file_name, 'line_type', l.line_type, 'source_line_id', l.source_line_id)
        from public.residual_lines l
       where l.processor_id = v_proc.id and l.period = v_period and not l.voided and l.import_id <> v_import.id and not (l.id = any (v_seen))
         -- Only the programs this file covers.
         and (coalesce(l.program_id, v_sole) in (select x.program_id from pg_temp.mb_rows x) or (l.program_id is null and v_program is null))
         and not exists (select 1 from public.statement_exceptions e where e.residual_line_id = l.id
                          and ((e.kind = 'missing_row' and e.status <> 'open') or (e.status = 'rejected' and e.resolution = 'excluded')))
      on conflict (residual_line_id, kind) where status = 'open' and residual_line_id is not null do nothing
      returning residual_line_id)
    select v_missing_n + count(*) into v_missing_n from gone where v_all or public.line_is_public(gone.residual_line_id);

    with gone as (insert into public.statement_exceptions (processor_id, period, import_id, merchant_id, mid, kind, details)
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
                         and e.kind = 'missing_expected_mid' and e.status = 'open')
      returning merchant_id)
    select count(*) into v_expected from gone where v_all or public.merchant_is_public(gone.merchant_id);
  end if;

  select count(*), coalesce(sum(original_amount), 0) into v_held, v_held_amt
    from public.residual_lines where import_id = v_import.id and held;

  -- What staff can read about this file leaves private accounts out; those figures are kept apart.
  p.issues := '[]';
  if exists (select 1 from pg_temp.mb_rows where private) then
    insert into public.import_private_parts (import_id, total_rows, control_total, added_total, inserted_rows, held_rows, issues)
    select v_import.id, count(*), sum(x.amount), v_added_p,
           (select count(*) from public.residual_lines l where l.import_id = v_import.id and not public.line_is_public(l.id)),
           (select count(*) from public.residual_lines l where l.import_id = v_import.id and l.held and not public.line_is_public(l.id)),
           (select coalesce(jsonb_agg(i), '[]') from jsonb_array_elements(v_issues) i where exists (select 1 from pg_temp.mb_rows y where y.private and y.mid = i ->> 'mid'))
      from pg_temp.mb_rows x where x.private
    returning * into p;
  end if;
  update public.residual_imports
     set total_rows = v_total - coalesce(p.total_rows, 0), inserted_rows = v_inserted - coalesce(p.inserted_rows, 0), error_rows = v_errors, new_merchants = 0,
         duplicate_rows = v_dupes - (select count(*) from jsonb_array_elements(p.issues) i where i ->> 'type' = 'duplicate'),
         revision_rows = v_revisions - (select count(*) from jsonb_array_elements(p.issues) i where i ->> 'type' = 'revision'),
         inserted_amount = v_sum - (select coalesce(sum(l.original_amount), 0) from public.residual_lines l where p.import_id is not null and l.import_id = v_import.id and not public.line_is_public(l.id)),
         issues = (select coalesce(jsonb_agg(i), '[]') from jsonb_array_elements(v_issues) i where p.import_id is null or not exists (select 1 from pg_temp.mb_rows y where y.private and y.mid = i ->> 'mid')),
         control_total = v_control - coalesce(p.control_total, 0), added_total = v_added - v_added_p,
         held_rows = v_held - coalesce(p.held_rows, 0),
         held_amount = v_held_amt - (select coalesce(sum(l.original_amount), 0) from public.residual_lines l where p.import_id is not null and l.import_id = v_import.id and l.held and not public.line_is_public(l.id))
   where id = v_import.id;
  if cardinality(v_held_mids) > 0 then
    perform public.raise_alert('private-rows:' || v_import.id, 'private_account', 'warning', 'private', null, 'Held rows belong to a private account',
                               p_file_name || ', ' || v_proc.name || ' ' || to_char(v_period, 'Mon YYYY') || ': MID ' || (select string_agg(distinct m, ', ') from unnest(v_held_mids) m) || '. Link them or exclude them.', '/exceptions');
  end if;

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

-- ---------------------------------------------------------------------------------------------
-- 11. Adding an account whose MID belongs to a private one: nothing is saved, the person is told it
--     needs the owner, and the owner is told which account it is.
-- ---------------------------------------------------------------------------------------------
create or replace function public.hold_private_mid() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.is_private_owner() or public.is_backend() or (tg_op = 'UPDATE' and (new.mid, new.program_id) is not distinct from (old.mid, old.program_id)) then return new; end if;
  if exists (select 1 from public.merchants m where m.program_id = new.program_id and m.mid = new.mid and m.id <> new.id and not public.merchant_is_public(m.id)) then
    perform public.raise_alert('private-mid:' || new.program_id || ':' || new.mid, 'private_account', 'warning', 'private', null, 'Someone tried to add a private account',
                               coalesce((select email from public.profiles where id = auth.uid()), 'Someone') || ' entered MID ' || new.mid || ' (' || new.dba_name || '). Nothing was saved.', '/merchants');
    return null;
  end if;
  return new;
end $$;
create trigger z_hold_private_mid before insert or update on public.merchants for each row execute function public.hold_private_mid();

CREATE OR REPLACE FUNCTION public.register_account(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  -- Held for the owner: the MID needs a private decision.
  if v is null then perform set_config('mb.account_state', '', true); return null; end if;
  if a.id is not null then
    update public.applications set merchant_id = v, updated_at = now() where id = a.id;
    insert into public.contact_links (contact_id, link_kind, link_id, role) select contact_id, 'merchant', v, role from public.contact_links where link_kind = 'application' and link_id = a.id and effective_to is null on conflict do nothing;
  end if;
  insert into public.account_events (merchant_id, event, happened_on, reason) values (v, 'registered', v_on, btrim(p ->> 'issuance_ref'));
  perform set_config('mb.account_state', '', true);
  return v;
end $function$;

CREATE OR REPLACE FUNCTION public.convert_lead(p_lead_id uuid, p_processor text, p_mid text, p_location text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_lead public.leads;
  v_mid  uuid;
begin
  perform public.require_module('merchants', 'edit');
    perform public.require_module('applications', 'edit');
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
  perform set_config('mb.lead_internal', 'on', true); -- the referral credit of the lead goes with it
  insert into public.merchants (mid, dba_name, legal_name, processor, status, iso_partner_id, contact_name,
                                contact_email, contact_phone, location_name, referral_partner_id, assigned_to, source)
  values (btrim(p_mid), v_lead.dba_name, v_lead.legal_name, p_processor, 'pending', v_lead.iso_partner_id,
          v_lead.contact_name, v_lead.contact_email, v_lead.contact_phone, nullif(btrim(coalesce(p_location, '')), ''),
          v_lead.referral_partner_id, v_lead.assigned_to, v_lead.source)
  returning id into v_mid;
  perform set_config('mb.lead_internal', '', true);
  if v_mid is null then return null; end if; -- held for the owner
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
end $function$;

CREATE OR REPLACE FUNCTION public.import_accounts(p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    -- A second administrator is told the row is held; the designated owner is told why.
    if v_proc.visibility = 'open' and not (public.is_private_owner() or public.is_backend())
       and exists (select 1 from public.merchants m where m.processor_id = v_proc.id and m.mid = v_mid and m.merged_into is null having count(*) > 0 and not bool_or(public.merchant_is_public(m.id))) then
      perform public.raise_alert('private-mid:' || v_proc.id || ':' || v_mid, 'private_account', 'warning', 'private', null, 'An account file names a private account', 'MID ' || v_mid || '. The row was held and nothing changed.', '/merchants');
      v_errors := v_errors || jsonb_build_object('row', v_row -> 'row', 'message', 'Held for the owner to review');
      continue;
    end if;
    v_split := nullif(btrim(v_row ->> 'split_pct'), '')::numeric;
    select id into v_id from public.merchants where processor_id = v_proc.id and mid = v_mid and merged_into is null and (public.is_private_owner() or public.is_backend() or v_proc.visibility <> 'open' or public.merchant_is_public(id)) limit 1;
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
end $function$;

-- ---------------------------------------------------------------------------------------------
-- 12. Who may call what.
-- ---------------------------------------------------------------------------------------------
revoke execute on function public.line_amount_now(uuid, boolean), public.split_change(uuid, numeric), public.post_split_change(uuid, numeric, date, bigint), public.split_corrected_line(),
  public.counted_adjustments(), public.payee_items(text, uuid, date, boolean), public.payee_total(text, uuid, date, boolean), public.payee_view(text, uuid), public.statement_total(uuid, date, boolean),
  public.line_excluded(uuid), public.settle_item_event(bigint), public.waiting_change(public.residual_imports, text, text, numeric, bigint[]), public.hold_private_mid(), public.deposit_needs_date(),
  public.payee_statement(text, uuid, date), public.import_has_private(uuid), public.eastern_date(timestamptz) from public, anon, authenticated;
grant execute on function public.payee_statement(text, uuid, date), public.import_has_private(uuid), public.eastern_date(timestamptz) to authenticated, service_role;
