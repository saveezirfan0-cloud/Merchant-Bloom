-- V6.6.1, part 3: the full rate dictionary, the reverse fee solver, processor and ISO performance, and portfolio value.
-- Nothing here posts to the ledger or changes an agreement.

create table public.rate_schedules (
  id uuid primary key default gen_random_uuid(), program_id uuid not null references public.programs(id),
  side text not null check (side in ('merchant', 'buy')), name text not null check (length(btrim(name)) >= 2),
  model text not null check (model in ('flat', 'interchange_plus', 'tiered', 'err')),
  reference_pct numeric(8,4) check (reference_pct between 0 and 100),  -- ERR: the interchange already covered by the qualified rate
  status text not null default 'draft' check (status in ('draft', 'approved', 'superseded')), version int not null default 1, replaces_id uuid references public.rate_schedules(id),
  effective_from date not null, effective_to date, source_ref text not null check (length(btrim(source_ref)) >= 3), source_date date not null,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(),
  approved_by uuid references public.profiles(id) on delete set null, approved_at timestamptz, check (effective_to is null or effective_to >= effective_from)
);
create index rate_schedules_program_idx on public.rate_schedules (program_id, side);
create table public.rate_lines (
  id bigint generated always as identity primary key, schedule_id uuid not null references public.rate_schedules(id) on delete cascade,
  fee text not null check (fee in ('discount', 'err_surcharge', 'authorization', 'batch', 'return_item', 'chargeback', 'system', 'gateway_item', 'monthly', 'statement', 'pci', 'gateway_monthly', 'minimum', 'ach', 'ach_return', 'ach_unauthorized', 'ach_notice')),
  brand text not null default 'any' check (brand in ('any', 'visa', 'mastercard', 'discover', 'amex', 'debit_network')),
  card text not null default 'any' check (card in ('any', 'credit', 'debit')), tier text not null default 'any' check (tier in ('any', 'qualified', 'mid', 'nonqualified')),
  state text not null default 'known' check (state in ('known', 'unknown', 'not_applicable')),
  pct numeric(8,4) check (pct between 0 and 100), amount numeric(12,4) check (amount >= 0),
  waived_until date, waiver_note text,
  check (state <> 'known' or pct is not null or amount is not null), check (waived_until is null or length(btrim(coalesce(waiver_note, ''))) >= 3),
  unique (schedule_id, fee, brand, card, tier)
);

create or replace function public.rate_schedule_visible(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.rate_schedules s where s.id = p_id and (public.is_private_owner() or (public.program_is_public(s.program_id) and (public.is_owner() or (s.side = 'merchant' and public.is_staff() and public.module_ok('pricing', 'view'))))))
$$;
create or replace function public.freeze_rate_lines() returns trigger language plpgsql set search_path = public as $$
begin
  if (select status from public.rate_schedules where id = coalesce(new.schedule_id, old.schedule_id)) <> 'draft' then raise exception 'An approved schedule cannot be edited. Start a new version.' using errcode = 'P0001'; end if;
  return coalesce(new, old);
end $$;
create trigger freeze_rate_lines before insert or update or delete on public.rate_lines for each row execute function public.freeze_rate_lines();

create or replace function public.save_rate_schedule(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v public.rate_schedules; l jsonb; v_old public.rate_schedules;
begin
  if not public.is_owner() then raise exception 'Only the owner can change rates.' using errcode = '42501'; end if;
  if not (public.is_private_owner() or public.program_is_public((p ->> 'program_id')::uuid)) then raise exception 'Program not found.'; end if;
  if nullif(p ->> 'id', '') is not null then
    select * into v from public.rate_schedules where id = (p ->> 'id')::uuid for update;
    if not found or not public.rate_schedule_visible(v.id) then raise exception 'Schedule not found.'; end if;
    if v.status <> 'draft' then raise exception 'An approved schedule cannot be edited. Start a new version.' using errcode = 'P0001'; end if;
    update public.rate_schedules set name = p ->> 'name', model = p ->> 'model', reference_pct = nullif(p ->> 'reference_pct', '')::numeric, effective_from = (p ->> 'effective_from')::date, source_ref = p ->> 'source_ref', source_date = (p ->> 'source_date')::date where id = v.id;
    delete from public.rate_lines where schedule_id = v.id;
  else
    if nullif(p ->> 'replaces_id', '') is not null then
      select * into v_old from public.rate_schedules where id = (p ->> 'replaces_id')::uuid;
      if not found or not public.rate_schedule_visible(v_old.id) then raise exception 'Schedule not found.'; end if;
    end if;
    insert into public.rate_schedules (program_id, side, name, model, reference_pct, effective_from, source_ref, source_date, replaces_id, version)
    values (coalesce(v_old.program_id, (p ->> 'program_id')::uuid), coalesce(v_old.side, p ->> 'side'), p ->> 'name', p ->> 'model', nullif(p ->> 'reference_pct', '')::numeric, (p ->> 'effective_from')::date, p ->> 'source_ref', (p ->> 'source_date')::date, v_old.id, coalesce(v_old.version, 0) + 1) returning * into v;
  end if;
  for l in select * from jsonb_array_elements(p -> 'lines') loop
    insert into public.rate_lines (schedule_id, fee, brand, card, tier, state, pct, amount, waived_until, waiver_note)
    values (v.id, l ->> 'fee', coalesce(nullif(l ->> 'brand', ''), 'any'), coalesce(nullif(l ->> 'card', ''), 'any'), coalesce(nullif(l ->> 'tier', ''), 'any'), coalesce(nullif(l ->> 'state', ''), 'known'),
            nullif(l ->> 'pct', '')::numeric, nullif(l ->> 'amount', '')::numeric, nullif(l ->> 'waived_until', '')::date, nullif(l ->> 'waiver_note', ''));
  end loop;
  return v.id;
exception when unique_violation then raise exception 'The same fee is listed twice.' using errcode = 'P0001';
end $$;
create or replace function public.approve_rate_schedule(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v public.rate_schedules;
begin
  if not public.is_owner() then raise exception 'Only the owner approves rates.' using errcode = '42501'; end if;
  select * into v from public.rate_schedules where id = p_id for update;
  if not found or not public.rate_schedule_visible(p_id) then raise exception 'Schedule not found.'; end if;
  if v.status <> 'draft' then raise exception 'This schedule was already approved.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.rate_lines where schedule_id = p_id) then raise exception 'Add at least one fee.' using errcode = 'P0001'; end if;
  if v.replaces_id is not null then
    update public.rate_schedules set status = 'superseded', effective_to = v.effective_from - 1 where id = v.replaces_id and status = 'approved' and effective_from < v.effective_from;
    if not found then raise exception 'The new version must start after the one it replaces, and that one must be approved.' using errcode = 'P0001'; end if;
  end if;
  update public.rate_schedules set status = 'approved', approved_by = auth.uid(), approved_at = now() where id = p_id;
end $$;

-- One month of activity against one schedule. Each fee is charged once, on its own basis. Anything missing makes the answer incomplete, never zero.
-- activity: {"on": date, "sales": [{brand, card, tier, volume, count, interchange}], "authorizations", "batches", "returns", "chargebacks", "ach_volume", "ach_count", "ach_returns", "ach_unauthorized", "ach_notices"}
create or replace function public.price_activity(p_schedule uuid, p_activity jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s public.rate_schedules; l public.rate_lines; r jsonb; v_on date := coalesce(nullif(p_activity ->> 'on', '')::date, public.eastern_today()); v_lines jsonb := '[]'; v_issues text[] := '{}'; v_total numeric := 0; v_disc numeric := 0; a numeric; n numeric; ic numeric; v_what text; v_min numeric; v_qty text;
begin
  select * into s from public.rate_schedules where id = p_schedule;
  if not found or not public.rate_schedule_visible(p_schedule) then raise exception 'Schedule not found.'; end if;
  if s.status = 'draft' then v_issues := v_issues || 'The schedule is not approved'::text; end if;
  if v_on < s.effective_from or v_on > coalesce(s.effective_to, 'infinity') then v_issues := v_issues || 'The schedule does not cover this date'::text; end if;
  for r in select * from jsonb_array_elements(coalesce(p_activity -> 'sales', '[]')) loop
    v_what := concat_ws(' ', r ->> 'brand', r ->> 'card', r ->> 'tier');
    if coalesce((r ->> 'volume')::numeric, -1) < 0 or coalesce((r ->> 'count')::numeric, -1) < 0 then v_issues := v_issues || ('Volume or count missing for ' || v_what); continue; end if;
    select * into l from public.rate_lines x where x.schedule_id = s.id and x.fee = 'discount' and x.brand in ('any', r ->> 'brand') and x.card in ('any', r ->> 'card')
       and x.tier in ('any', case when s.model = 'err' then 'qualified' else r ->> 'tier' end)
     order by (x.brand <> 'any') desc, (x.card <> 'any') desc, (x.tier <> 'any') desc limit 1;
    if not found or l.state = 'unknown' then v_issues := v_issues || ('No known rate for ' || v_what); continue; end if;
    if l.state = 'not_applicable' then v_issues := v_issues || (v_what || ' is not accepted on this schedule'); continue; end if;
    a := 0;
    if l.waived_until is null or l.waived_until < v_on then a := round((r ->> 'volume')::numeric * coalesce(l.pct, 0) / 100, 2) + round((r ->> 'count')::numeric * coalesce(l.amount, 0), 2); end if;
    v_lines := v_lines || jsonb_build_object('fee', 'discount', 'label', v_what, 'basis', concat_ws(' + ', case when l.pct is not null then trim_scale(l.pct) || '% of ' || (r ->> 'volume') end, case when l.amount is not null then trim_scale(l.amount) || ' x ' || (r ->> 'count') end), 'amount', a, 'waived', l.waived_until >= v_on);
    v_disc := v_disc + a;
    if s.model in ('interchange_plus', 'err') then
      ic := nullif(r ->> 'interchange', '')::numeric;
      if s.model = 'interchange_plus' then
        if ic is null then v_issues := v_issues || ('Interchange missing for ' || v_what);
        else v_lines := v_lines || jsonb_build_object('fee', 'interchange', 'label', 'Interchange, ' || v_what, 'basis', 'Passed through', 'amount', round(ic, 2)); v_total := v_total + round(ic, 2); end if;
      elsif r ->> 'tier' <> 'qualified' then
        select * into l from public.rate_lines x where x.schedule_id = s.id and x.fee = 'err_surcharge' and x.brand in ('any', r ->> 'brand') order by (x.brand <> 'any') desc limit 1;
        if ic is null or s.reference_pct is null or not found or l.state <> 'known' then v_issues := v_issues || ('Interchange, reference rate or surcharge missing for ' || v_what);
        else
          a := round(greatest(ic - (r ->> 'volume')::numeric * s.reference_pct / 100, 0), 2) + round((r ->> 'volume')::numeric * coalesce(l.pct, 0) / 100, 2) + round((r ->> 'count')::numeric * coalesce(l.amount, 0), 2);
          v_lines := v_lines || jsonb_build_object('fee', 'err_surcharge', 'label', 'Downgrade, ' || v_what, 'basis', 'Interchange above ' || trim_scale(s.reference_pct) || '% plus surcharge', 'amount', a); v_total := v_total + a;
        end if;
      end if;
    end if;
  end loop;
  v_total := v_total + v_disc;
  for l in select * from public.rate_lines x where x.schedule_id = s.id and x.fee not in ('discount', 'err_surcharge', 'minimum') order by x.id loop
    continue when l.state = 'not_applicable';
    v_qty := case l.fee when 'authorization' then 'authorizations' when 'system' then 'authorizations' when 'gateway_item' then 'authorizations' when 'batch' then 'batches' when 'return_item' then 'returns' when 'chargeback' then 'chargebacks' when 'ach' then 'ach_count' when 'ach_return' then 'ach_returns' when 'ach_unauthorized' then 'ach_unauthorized' when 'ach_notice' then 'ach_notices' end;
    if l.state = 'unknown' then v_issues := v_issues || ('Fee not known: ' || replace(l.fee, '_', ' ')); continue; end if;
    if v_qty is not null and nullif(p_activity ->> v_qty, '') is null then v_issues := v_issues || ('Count missing: ' || replace(v_qty, '_', ' ')); continue; end if;
    n := case when v_qty is null then 1 else (p_activity ->> v_qty)::numeric end;
    if l.fee = 'ach' and coalesce(l.pct, 0) > 0 and nullif(p_activity ->> 'ach_volume', '') is null then v_issues := v_issues || 'ACH volume missing'::text; continue; end if;
    a := round(n * coalesce(l.amount, 0), 2) + case when l.fee = 'ach' then round(coalesce((p_activity ->> 'ach_volume')::numeric, 0) * coalesce(l.pct, 0) / 100, 2) else 0 end;
    if l.waived_until >= v_on then a := 0; end if;
    v_lines := v_lines || jsonb_build_object('fee', l.fee, 'label', replace(l.fee, '_', ' '), 'basis', case when v_qty is null then 'Once a month' else trim_scale(coalesce(l.amount, 0)) || ' x ' || n end, 'amount', a, 'waived', coalesce(l.waived_until >= v_on, false));
    v_total := v_total + a;
  end loop;
  select * into l from public.rate_lines x where x.schedule_id = s.id and x.fee = 'minimum' limit 1;
  if found then
    if l.state = 'unknown' then v_issues := v_issues || 'Fee not known: minimum'::text;
    elsif l.state = 'known' and (l.waived_until is null or l.waived_until < v_on) and v_disc < l.amount then
      v_min := l.amount - v_disc; v_lines := v_lines || jsonb_build_object('fee', 'minimum', 'label', 'Monthly minimum top-up', 'basis', 'Up to ' || trim_scale(l.amount), 'amount', v_min); v_total := v_total + v_min;
    end if;
  end if;
  return jsonb_build_object('schedule', s.name, 'version', s.version, 'source', s.source_ref, 'source_date', s.source_date, 'lines', v_lines, 'total', case when cardinality(v_issues) = 0 then v_total end, 'known_total', v_total, 'complete', cardinality(v_issues) = 0, 'issues', to_jsonb(v_issues));
end $$;

-- The highest per-item fee to a partner that still leaves the company its target, after the partner's share of the rest.
create or replace function public.solve_item_fee(p_items numeric, p_eligible numeric, p_partner_pct numeric, p_target numeric) returns jsonb
language plpgsql immutable set search_path = public as $$
declare v numeric; f numeric; rem numeric;
begin
  if p_items is null or p_eligible is null or p_partner_pct is null or p_target is null then return jsonb_build_object('result', 'inconclusive', 'missing', to_jsonb(array_remove(array[case when p_items is null then 'successful items' end, case when p_eligible is null then 'eligible amount' end, case when p_partner_pct is null then 'partner share' end, case when p_target is null then 'target' end], null))); end if;
  if p_items <= 0 or p_partner_pct < 0 or p_partner_pct >= 100 then return jsonb_build_object('result', 'inconclusive', 'missing', jsonb_build_array('usable item count and share')); end if;
  v := (p_eligible - p_target / (1 - p_partner_pct / 100)) / p_items;
  if v < 0 then return jsonb_build_object('result', 'impossible', 'best_possible', round(p_eligible * (1 - p_partner_pct / 100), 2)); end if;
  f := floor(v * 10000) / 10000; rem := p_eligible - f * p_items;
  return jsonb_build_object('result', 'solved', 'max_fee', trim_scale(f), 'fees', round(f * p_items, 2), 'before_share', round(rem, 2), 'partner', round(rem * p_partner_pct / 100, 2), 'retained', round(rem - round(rem * p_partner_pct / 100, 2), 2));
end $$;

-- ---------------------------------------------------------------- performance
create table public.direct_cost_confirmations (
  iso_partner_id uuid not null references public.iso_partners(id), period date not null check (extract(day from period) = 1), note text not null check (length(btrim(note)) >= 3),
  confirmed_by uuid default auth.uid() references public.profiles(id) on delete set null, confirmed_at timestamptz not null default now(), primary key (iso_partner_id, period)
);
-- Published lines plus approved adjustments, once each, as the profit report counts them.
create or replace function public.performance_lines() returns table (period date, processor_id uuid, merchant_id uuid, iso_partner_id uuid, gross numeric, shares numeric, iso_share numeric, volume numeric, transactions bigint)
language sql stable security definer set search_path = public as $$
  select r.period, r.processor_id, r.merchant_id, l.iso_partner_id, r.gross, r.shares,
         case when exists (select 1 from public.line_allocations a where a.residual_line_id = l.id) then coalesce((select sum(a.amount) from public.line_allocations a where a.residual_line_id = l.id and a.payee_kind = 'iso' and a.payee_id = l.iso_partner_id), 0) when l.iso_partner_id is null then 0 else r.shares end, l.volume, l.transactions::bigint
    from public.retained_lines('2000-01-01', '2999-12-31') r join public.residual_lines l on l.id = r.line_id
  union all
  select j.to_period, l.processor_id, l.merchant_id, coalesce(j.iso_partner_id, l.iso_partner_id), j.amount_delta, coalesce(j.partner_delta, 0), coalesce(j.partner_delta, 0), null, null
    from public.line_adjustments j join public.residual_lines l on l.id = j.residual_line_id where j.status = 'approved' and (public.is_private_owner() or public.line_is_public(j.residual_line_id))
$$;
create or replace function public.processor_performance(p_month date) returns table (processor_id uuid, processor text, pending bigint, live bigint, suspended bigint, closed bigint, submitted bigint, submitted_live_pct numeric, attrition_pct numeric,
  scope text, volume numeric, transactions bigint, gross numeric, shares numeric, retained numeric, costs numeric, deposited numeric, statement_on date, deposit_on date)
language plpgsql stable security definer set search_path = public as $$
declare m date := date_trunc('month', p_month)::date;
begin
  if not public.is_owner() then raise exception 'Only the owner can see processor performance.' using errcode = '42501'; end if;
  return query
  with sc(scope, f, t) as (values ('month', m, m), ('prior', (m - interval '1 month')::date, (m - interval '1 month')::date), ('year', date_trunc('year', m)::date, m), ('lifetime', '2000-01-01'::date, m)),
  pr as (select p.* from public.processors p where public.is_private_owner() or public.processor_is_open(p.id)),
  mer as (select x.processor_id pid, public.account_state(x) st, x.closed_on, x.live_since from public.merchants x where x.merged_into is null and (public.is_private_owner() or public.merchant_is_public(x.id))),
  ac as (select pid, count(*) filter (where st in ('approved_not_live', 'unverified')) a, count(*) filter (where st = 'live') b, count(*) filter (where st = 'suspended') c, count(*) filter (where st = 'closed') d,
                round(count(*) filter (where closed_on between m - interval '1 year' and m + interval '1 month')::numeric / nullif(count(*) filter (where live_since < m - interval '1 year' and coalesce(closed_on, 'infinity') >= m - interval '1 year'), 0) * 100, 1) att from mer group by 1),
  ap as (select g.processor_id pid, count(*) n, round(count(*) filter (where l.account_state = 'live')::numeric / nullif(count(*), 0) * 100, 1) c from public.applications a join public.programs g on g.id = a.program_id
           join lateral (select public.account_state(z) account_state from (select 1) o left join public.merchants z on z.id = a.merchant_id) l on true where a.submitted_on is not null and (public.is_private_owner() or public.program_is_public(a.program_id)) group by 1),
  pl as (select q.processor_id pid, s.scope sc, sum(q.volume) v, sum(q.transactions)::bigint tx, sum(q.gross) g, sum(q.shares) sh from public.performance_lines() q join sc s on q.period between s.f and s.t group by 1, 2),
  co as (select e.processor_id pid, s.scope sc, sum(e.costs) c from public.contract_expectations e join sc s on e.period between s.f and s.t where e.superseded_at is null group by 1, 2),
  de as (select d.processor_id pid, s.scope sc, sum(d.amount) a, max(d.received_on) o from public.deposits d join sc s on d.period between s.f and s.t group by 1, 2),
  im as (select i.processor_id pid, s.scope sc, max(i.created_at)::date o from public.residual_imports i join sc s on i.period between s.f and s.t where i.voided_at is null group by 1, 2)
  select pr.id, pr.name, coalesce(ac.a, 0), coalesce(ac.b, 0), coalesce(ac.c, 0), coalesce(ac.d, 0), coalesce(ap.n, 0), ap.c, ac.att, s.scope, pl.v, pl.tx, pl.g, pl.sh, pl.g - pl.sh, co.c, de.a, im.o, de.o
    from pr cross join sc s left join ac on ac.pid = pr.id left join ap on ap.pid = pr.id left join pl on pl.pid = pr.id and pl.sc = s.scope left join co on co.pid = pr.id and co.sc = s.scope left join de on de.pid = pr.id and de.sc = s.scope left join im on im.pid = pr.id and im.sc = s.scope
   order by pr.name;
end $$;
create or replace function public.partner_performance(p_month date) returns table (iso_partner_id uuid, partner text, scope text, accounts bigint, gross numeric, partner_share numeric, other_shares numeric, retained numeric, held numeric, paid numeric, carried numeric, direct_costs numeric, unconfirmed_months bigint, contribution numeric)
language plpgsql stable security definer set search_path = public as $$
declare m date := date_trunc('month', p_month)::date;
begin
  if not public.is_owner() then raise exception 'Only the owner can see partner profitability.' using errcode = '42501'; end if;
  return query
  with sc(scope, f, t) as (values ('month', m, m), ('prior', (m - interval '1 month')::date, (m - interval '1 month')::date), ('year', date_trunc('year', m)::date, m), ('lifetime', '2000-01-01'::date, m)),
  pl as materialized (select * from public.performance_lines() q where q.iso_partner_id is not null),
  a as (select q.iso_partner_id i, s.scope sc, count(distinct q.merchant_id) n, sum(q.gross) g, sum(q.iso_share) p, sum(q.shares) - sum(q.iso_share) o,
               count(distinct q.period) filter (where not exists (select 1 from public.direct_cost_confirmations c where c.iso_partner_id = q.iso_partner_id and c.period = q.period)) u from pl q join sc s on q.period between s.f and s.t group by 1, 2),
  h as (select l.iso_partner_id i, s.scope sc, sum(l.original_amount) x from public.residual_lines l join sc s on l.period between s.f and s.t where l.held and not l.voided and (public.is_private_owner() or public.line_is_public(l.id)) group by 1, 2),
  pd as (select i.payee_id i, s.scope sc, sum(t.amount) x from public.payout_items i join public.payout_transfers t on t.item_id = i.id join sc s on i.period between s.f and s.t where i.payee_kind = 'iso' and i.status = 'released' and t.outcome = 'confirmed' group by 1, 2),
  cx as (select x.iso_partner_id i, s.scope sc, sum(e.amount) c from public.business_expenses e join public.merchants x on x.id = e.merchant_id join sc s on date_trunc('month', e.incurred_on)::date between s.f and s.t where e.voided_at is null and (public.is_private_owner() or public.merchant_is_public(x.id)) group by 1, 2)
  select p.id, p.name, s.scope, coalesce(a.n, 0), a.g, a.p, a.o, a.g - a.p - a.o, coalesce(h.x, 0), coalesce(pd.x, 0), (select y.carried_out from public.payee_periods y where y.payee_kind = 'iso' and y.payee_id = p.id and y.period <= s.t order by y.period desc limit 1),
         cx.c, coalesce(a.u, 0), case when a.g is not null and a.u = 0 then a.g - a.p - a.o - coalesce(cx.c, 0) end
    from public.iso_partners p cross join sc s left join a on a.i = p.id and a.sc = s.scope left join h on h.i = p.id and h.sc = s.scope left join pd on pd.i = p.id and pd.sc = s.scope left join cx on cx.i = p.id and cx.sc = s.scope order by p.name;
end $$;

-- ---------------------------------------------------------------- what the existing portfolio might be worth
create table public.portfolio_valuations (
  id uuid primary key default gen_random_uuid(), as_of date not null, months int not null check (months between 1 and 24), multiple numeric(6,2) not null check (multiple between 0 and 100),
  basis_source text not null check (length(btrim(basis_source)) >= 3), result jsonb not null, created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create or replace function public.value_portfolio(p_as_of date, p_months int, p_multiple numeric, p_source text, p_save boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_to date := date_trunc('month', p_as_of)::date; v_from date; v_avg numeric; v_have int; v_need int; v_gaps jsonb; v_top jsonb; v_warn text[] := '{}'; r jsonb; v_priv boolean := public.is_private_owner();
begin
  if not v_priv then raise exception 'Only the designated owner, signed in with two steps, can value the portfolio.' using errcode = '42501'; end if;
  if p_months not between 1 and 24 or p_multiple is null or p_multiple < 0 then raise exception 'Choose 1 to 24 months and a multiple.' using errcode = 'P0001'; end if;
  v_from := (v_to - make_interval(months => p_months - 1))::date;
  -- A month without a statement is unknown. It lowers coverage; it is not averaged in as zero.
  with vl as materialized (select l.period, l.processor_id, l.merchant_id, l.gross - l.shares retained from public.performance_lines() l where l.period between v_from and v_to),
  exp as (select p.id, p.name, g::date per from public.processors p cross join generate_series(v_from, v_to, interval '1 month') g where exists (select 1 from public.merchants m where m.processor_id = p.id and m.merged_into is null and m.live_since < g + interval '1 month' and coalesce(m.closed_on, 'infinity') > g)),
  got as (select e.*, exists (select 1 from vl l where l.processor_id = e.id and l.period = e.per) ok from exp e),
  bm as (select merchant_id, sum(retained) s from vl group by 1), bp as (select processor_id, sum(retained) s, sum(retained) / count(distinct period) a from vl group by 1)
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
end $$;

do $$
declare t text; f text;
begin
  foreach t in array array['rate_schedules', 'rate_lines', 'direct_cost_confirmations', 'portfolio_valuations'] loop
    execute format('alter table public.%I enable row level security', t); execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t); execute format('grant select on public.%I to authenticated', t);
    execute format('create trigger audit_%s after insert or update or delete on public.%I for each row execute function public.write_audit()', t, t);
  end loop;
  execute 'revoke execute on function public.performance_lines() from public, anon, authenticated'; execute 'grant execute on function public.performance_lines() to service_role';
  execute 'revoke execute on function public.freeze_rate_lines() from public, anon, authenticated';
  foreach f in array array['rate_schedule_visible(uuid)', 'save_rate_schedule(jsonb)', 'approve_rate_schedule(uuid)', 'price_activity(uuid, jsonb)', 'solve_item_fee(numeric, numeric, numeric, numeric)', 'processor_performance(date)', 'partner_performance(date)', 'value_portfolio(date, int, numeric, text, boolean)'] loop
    execute format('revoke execute on function public.%s from public, anon', f); execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
create policy rate_schedules_select on public.rate_schedules for select to authenticated using (public.rate_schedule_visible(id));
create policy rate_lines_select on public.rate_lines for select to authenticated using (public.rate_schedule_visible(schedule_id));
grant insert, delete on public.direct_cost_confirmations to authenticated;
create policy cost_confirm_select on public.direct_cost_confirmations for select to authenticated using ((select public.is_owner()));
create policy cost_confirm_insert on public.direct_cost_confirmations for insert to authenticated with check ((select public.is_owner()));
create policy cost_confirm_delete on public.direct_cost_confirmations for delete to authenticated using ((select public.is_owner()));
create policy valuations_select on public.portfolio_valuations for select to authenticated using ((select public.is_private_owner()));
