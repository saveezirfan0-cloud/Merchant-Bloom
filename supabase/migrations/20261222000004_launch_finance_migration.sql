-- =============================================================================
-- V5.3 Launch — B4 dashboards, partner questions, CPA export; PL owner profit;
-- B5 offboarding; MIG history inventory, parallel closes, rollback, go-live gate.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- What the company keeps, line by line (partner and referral shares already out)
-- ---------------------------------------------------------------------------
create or replace function public.retained_lines(p_from date, p_to date)
returns table (line_id uuid, period date, processor_id uuid, merchant_id uuid, gross numeric, shares numeric, retained numeric)
language sql stable security definer set search_path = public as $$
  select v.id, v.period, v.processor_id, v.merchant_id, v.current_amount, x.shares, v.current_amount - x.shares
    from public.residuals_view v
    cross join lateral (select case when exists (select 1 from public.line_allocations a where a.residual_line_id = v.id)
                                    then (select coalesce(sum(a.amount), 0) from public.line_allocations a where a.residual_line_id = v.id)
                                    else coalesce(v.iso_payout, 0) end shares) x
   where v.period between date_trunc('month', p_from)::date and p_to
     and not v.held and v.published_at is not null
     and (public.is_private_owner() or public.is_backend() or public.line_is_public(v.id))
$$;

create table if not exists public.business_expenses (
  id           bigint generated always as identity primary key,
  kind         text not null check (kind in ('salary', 'commission', 'overhead', 'service')),
  incurred_on  date not null,
  amount       numeric(14,2) not null check (amount <> 0),
  description  text not null check (length(btrim(description)) > 1),
  merchant_id  uuid references public.merchants(id),
  created_by   uuid references public.profiles(id) default auth.uid(),
  created_at   timestamptz not null default now(),
  voided_at    timestamptz,
  void_reason  text,
  check (kind <> 'service' or merchant_id is not null)
);
-- The same salary or bill for the same day is recorded once, however often payroll is re-run.
create unique index if not exists business_expenses_once on public.business_expenses
  (kind, incurred_on, lower(btrim(description)), coalesce(merchant_id, '00000000-0000-0000-0000-000000000000'::uuid)) where voided_at is null;
create index if not exists business_expenses_date_idx on public.business_expenses (incurred_on);
create index if not exists business_expenses_merchant_idx on public.business_expenses (merchant_id);
create index if not exists business_expenses_created_by_idx on public.business_expenses (created_by);

create or replace function public.void_expense(p_id bigint, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  update public.business_expenses set voided_at = now(), void_reason = btrim(p_reason) where id = p_id and voided_at is null;
end $$;

-- Months: statement basis (what was earned). Expenses by the date they were incurred.
create or replace function public.owner_profit(p_from date, p_to date)
returns table (month date, gross numeric, partner_shares numeric, retained numeric, salaries numeric, commissions numeric, overhead numeric, service numeric, net numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can see profit.' using errcode = '42501'; end if;
  return query
  with months as (select generate_series(date_trunc('month', p_from), date_trunc('month', p_to), '1 month')::date m),
  inc as (select l.period, sum(l.gross) g, sum(l.shares) s, sum(l.retained) r from public.retained_lines(p_from, p_to) l group by 1),
  adj as (select j.to_period, sum(j.amount_delta) d, sum(coalesce(j.partner_delta, 0)) pd from public.line_adjustments j
           where j.status = 'approved' and (public.is_private_owner() or public.line_is_public(j.residual_line_id)) group by 1),
  ex as (select date_trunc('month', e.incurred_on)::date m, sum(e.amount) filter (where e.kind = 'salary') sal, sum(e.amount) filter (where e.kind = 'commission') com,
                sum(e.amount) filter (where e.kind = 'overhead') ovh, sum(e.amount) filter (where e.kind = 'service') svc
           from public.business_expenses e where e.voided_at is null and e.incurred_on between p_from and p_to
            and (public.is_private_owner() or public.merchant_is_public(e.merchant_id)) group by 1),
  -- Fixed per-item payouts are a commission cost of the month they belong to.
  itm as (select i.period, sum(i.amount) a from public.item_payouts i where (public.is_private_owner() or public.merchant_is_public(i.merchant_id)) group by 1)
  select months.m, coalesce(inc.g, 0) + coalesce(adj.d, 0), coalesce(inc.s, 0) + coalesce(adj.pd, 0),
         coalesce(inc.r, 0) + coalesce(adj.d, 0) - coalesce(adj.pd, 0),
         coalesce(ex.sal, 0), coalesce(ex.com, 0) + coalesce(itm.a, 0), coalesce(ex.ovh, 0), coalesce(ex.svc, 0),
         coalesce(inc.r, 0) + coalesce(adj.d, 0) - coalesce(adj.pd, 0) - coalesce(ex.sal, 0) - coalesce(ex.com, 0) - coalesce(itm.a, 0) - coalesce(ex.ovh, 0) - coalesce(ex.svc, 0)
    from months left join inc on inc.period = months.m left join adj on adj.to_period = months.m left join ex on ex.m = months.m left join itm on itm.period = months.m
   order by 1;
end $$;

-- Days: cash basis (what actually moved that day).
create or replace function public.owner_cash_days(p_from date, p_to date)
returns table (day date, received numeric, paid_out numeric, expenses numeric, net numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can see profit.' using errcode = '42501'; end if;
  return query
  select x.d, sum(x.r), sum(x.p), sum(x.e), sum(x.r - x.p - x.e) from (
    select received_on d, amount r, 0::numeric p, 0::numeric e from public.deposits where received_on between p_from and p_to
           and (public.is_private_owner() or public.processor_is_open(processor_id))
    union all select t.released_at::date, 0, t.amount, 0 from public.payout_transfers t where t.outcome = 'confirmed' and t.released_at::date between p_from and p_to
    union all select b.incurred_on, 0, 0, b.amount from public.business_expenses b where b.voided_at is null and b.incurred_on between p_from and p_to
           and (public.is_private_owner() or public.merchant_is_public(b.merchant_id))) x
   group by x.d order by x.d;
end $$;

-- One set of labels for the owner and for a partner. Figures are never added together.
create or replace function public.money_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_iso uuid := public.my_iso_partner_id(); v_all boolean := public.is_private_owner(); v_from date := date_trunc('month', p_from)::date;
begin
  if not (public.is_staff() or v_iso is not null) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'expected', case when v_iso is null then (select coalesce(sum(v.current_amount), 0) from public.residuals_view v where v.period between v_from and p_to and (v_all or public.line_is_public(v.id))) end,
    'collected', case when v_iso is null then (select coalesce(sum(d.amount), 0) from public.deposits d where d.period between v_from and p_to and (v_all or public.processor_is_open(d.processor_id))) end,
    'earned', (select coalesce(sum(public.payee_earnings(k.kind, k.id, m::date)), 0)
                 from (select 'iso' kind, id from public.iso_partners where v_iso is null or id = v_iso
                       union all select 'referral', id from public.referral_partners where v_iso is null) k
                cross join generate_series(v_from, p_to, '1 month') m),
    'held', case when v_iso is null then (select coalesce(sum(l.original_amount), 0) from public.residual_lines l where l.held and not l.voided and l.period between v_from and p_to and (v_all or public.line_is_public(l.id))) end,
    'approved', (select coalesce(sum(i.amount), 0) from public.payout_items i join public.payout_batches b on b.id = i.batch_id
                  where b.status = 'approved' and i.status = 'pending' and i.period between v_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))),
    'paid', (select coalesce(sum(t.amount), 0) from public.payout_transfers t join public.payout_items i on i.id = t.item_id
              where t.outcome = 'confirmed' and t.released_at::date between p_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))),
    'awaiting_bank', (select coalesce(sum(t.amount), 0) from public.payout_transfers t join public.payout_items i on i.id = t.item_id
              where t.outcome in ('pending', 'unknown') and t.released_at::date between p_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))),
    'reversed', (select coalesce(sum(t.amount), 0) from public.payout_transfers t join public.payout_items i on i.id = t.item_id
              where t.outcome = 'failed' and t.released_at::date between p_from and p_to and (v_iso is null or (i.payee_kind = 'iso' and i.payee_id = v_iso))));
end $$;

-- ---------------------------------------------------------------------------
-- A partner's question about one line
-- ---------------------------------------------------------------------------
create table if not exists public.line_questions (
  id                bigint generated always as identity primary key,
  residual_line_id  uuid not null references public.residual_lines(id),
  iso_partner_id    uuid not null references public.iso_partners(id),
  question          text not null,
  asked_by          uuid references public.profiles(id),
  asked_at          timestamptz not null default now(),
  answer            text,
  answered_by       uuid references public.profiles(id),
  answered_at       timestamptz,
  case_id           uuid references public.cases(id)
);
create index if not exists line_questions_line_idx on public.line_questions (residual_line_id);
create index if not exists line_questions_partner_idx on public.line_questions (iso_partner_id);
create index if not exists line_questions_asked_idx on public.line_questions (asked_by);
create index if not exists line_questions_answered_idx on public.line_questions (answered_by);
create index if not exists line_questions_case_idx on public.line_questions (case_id);

create or replace function public.ask_line_question(p_line_id uuid, p_question text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_iso uuid := public.my_iso_partner_id(); l public.residual_lines; v_id bigint; v_case uuid; v_owner uuid;
begin
  select * into l from public.residual_lines where id = p_line_id and iso_partner_id = v_iso and published_at is not null and not held and not voided;
  if v_iso is null or not found or not public.line_is_public(p_line_id) then raise exception 'Record not found.'; end if;
  if length(btrim(coalesce(p_question, ''))) < 5 then raise exception 'Write your question first.' using errcode = 'P0001'; end if;
  if not public.rate_limit('line_question', 20, 3600) then raise exception 'Too many questions in a short time. Try again later.' using errcode = 'P0001'; end if;
  select coalesce(case_owner, (select id from public.profiles where role = 'owner' and active order by is_designated_owner desc limit 1)) into v_owner from public.ops_settings where id;
  insert into public.cases (kind, subject, description, merchant_id, assigned_to, due_at, source)
  values ('question', format('Partner question: MID %s, %s', l.mid, to_char(l.period, 'Mon YYYY')), left(btrim(p_question), 2000), l.merchant_id, v_owner, null, 'partner') returning id into v_case;
  insert into public.line_questions (residual_line_id, iso_partner_id, question, asked_by, case_id) values (p_line_id, v_iso, left(btrim(p_question), 2000), auth.uid(), v_case) returning id into v_id;
  return v_id;
end $$;

create or replace function public.answer_line_question(p_id bigint, p_answer text)
returns void language plpgsql security definer set search_path = public as $$
declare q public.line_questions;
begin
  select * into q from public.line_questions where id = p_id for update;
  if not found or not public.staff_can_see_line(q.residual_line_id) then raise exception 'Question not found.'; end if;
  if q.answered_at is not null then raise exception 'This question was already answered.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_answer, ''))) < 2 then raise exception 'Write an answer first.' using errcode = 'P0001'; end if;
  update public.line_questions set answer = btrim(p_answer), answered_by = auth.uid(), answered_at = now() where id = p_id;
  update public.cases set status = 'resolved', resolution = 'Answered: ' || left(btrim(p_answer), 500) where id = q.case_id and status in ('open', 'waiting');
end $$;

-- ---------------------------------------------------------------------------
-- Accountant export: actual dates and references, no tax IDs, no bank numbers,
-- nothing about private providers. Every use is logged.
-- ---------------------------------------------------------------------------
create or replace function public.cpa_export(p_from date, p_to date)
returns table (entry_type text, entry_date date, reference text, party text, description text, amount numeric)
language plpgsql security definer set search_path = public as $$
begin
  if not (public.is_owner() or public.my_role()::text = 'cpa') then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_to < p_from or p_to - p_from > 1100 then raise exception 'Choose a period of up to three years.' using errcode = 'P0001'; end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'export', 'app', auth.uid()::text, jsonb_build_object('kind', 'cpa', 'from', p_from, 'to', p_to));
  return query
  select * from (
    select 'deposit_received'::text, d.received_on, d.reference, p.name, 'Processor deposit for ' || to_char(d.period, 'Mon YYYY'), d.amount
      from public.deposits d join public.processors p on p.id = d.processor_id where d.received_on between p_from and p_to and p.visibility = 'open'
    union all
    select case when t.outcome = 'failed' then 'partner_payment_failed' else 'partner_payment' end, t.released_at::date, t.reference,
           coalesce((select name from public.iso_partners where i.payee_kind = 'iso' and id = i.payee_id), (select name from public.referral_partners where i.payee_kind = 'referral' and id = i.payee_id), 'Payee'),
           'Share for ' || to_char(i.period, 'Mon YYYY') || case when t.simulated then ' (simulated)' else '' end, case when t.outcome = 'failed' then 0 else -t.amount end
      from public.payout_transfers t join public.payout_items i on i.id = t.item_id
     where t.outcome in ('confirmed', 'failed') and t.released_at::date between p_from and p_to
    union all
    select e.kind, e.incurred_on, 'EXP-' || e.id, null, e.description, -e.amount from public.business_expenses e
     where e.voided_at is null and e.incurred_on between p_from and p_to and public.merchant_is_public(e.merchant_id)) x(a, b, c, d, e, f)
   order by x.b, x.a, x.c;
end $$;

create or replace function public.cpa_summary(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_owner() or public.my_role()::text = 'cpa') then raise exception 'Not allowed.' using errcode = '42501'; end if;
  return jsonb_build_object(
    'received', (select coalesce(sum(d.amount), 0) from public.deposits d where d.received_on between p_from and p_to and public.processor_is_open(d.processor_id)),
    'paid', (select coalesce(sum(amount), 0) from public.payout_transfers where outcome = 'confirmed' and released_at::date between p_from and p_to),
    'expenses', (select coalesce(sum(amount), 0) from public.business_expenses e where voided_at is null and incurred_on between p_from and p_to and public.merchant_is_public(e.merchant_id)));
end $$;

-- ---------------------------------------------------------------------------
-- Offboarding: everything off at once; earned amounts stay
-- ---------------------------------------------------------------------------
create or replace function public.offboard_user(p_profile_id uuid, p_backup uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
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
end $$;

create table if not exists public.calendar_links (
  profile_id   uuid primary key references public.profiles(id) on delete cascade default auth.uid(),
  feed_hash    text unique,
  import_url   text,
  last_sync_at timestamptz,
  last_error   text
);

-- ---------------------------------------------------------------------------
-- Migration
-- ---------------------------------------------------------------------------
create table if not exists public.migration_batches (
  id           uuid primary key default gen_random_uuid(),
  name         text not null check (length(btrim(name)) > 1),
  source       text not null,
  status       text not null default 'open' check (status in ('open', 'signed_off', 'rolled_back')),
  notes        text,
  signed_by    uuid references public.profiles(id),
  signed_at    timestamptz,
  created_by   uuid references public.profiles(id) default auth.uid(),
  created_at   timestamptz not null default now()
);
create index if not exists migration_batches_signed_idx on public.migration_batches (signed_by);
create index if not exists migration_batches_created_idx on public.migration_batches (created_by);

create table if not exists public.migration_items (
  id            bigint generated always as identity primary key,
  batch_id      uuid not null references public.migration_batches(id) on delete cascade,
  processor_id  uuid not null references public.processors(id),
  period        date not null check (extract(day from period) = 1),
  source_file   text,
  source_rows   int,
  source_total  numeric(14,2),
  import_id     uuid references public.residual_imports(id),
  gap_reason    text,
  unique (batch_id, processor_id, period)
);
create index if not exists migration_items_processor_idx on public.migration_items (processor_id);
create index if not exists migration_items_import_idx on public.migration_items (import_id);

-- What the old system says, for the parallel closes.
create table if not exists public.legacy_totals (
  id            bigint generated always as identity primary key,
  batch_id      uuid not null references public.migration_batches(id) on delete cascade,
  kind          text not null check (kind in ('mid', 'partner', 'cash')),
  processor_id  uuid references public.processors(id),
  period        date not null check (extract(day from period) = 1),
  key           text not null,
  amount        numeric(14,2) not null
);
create unique index if not exists legacy_totals_key on public.legacy_totals (batch_id, kind, coalesce(processor_id, '00000000-0000-0000-0000-000000000000'::uuid), period, key);
create index if not exists legacy_totals_processor_idx on public.legacy_totals (processor_id);

create table if not exists public.parallel_closes (
  id           bigint generated always as identity primary key,
  batch_id     uuid not null references public.migration_batches(id) on delete cascade,
  period       date not null,
  differences  int not null,
  note         text not null,
  accepted_by  uuid references public.profiles(id),
  accepted_at  timestamptz not null default now(),
  unique (batch_id, period)
);
create index if not exists parallel_closes_by_idx on public.parallel_closes (accepted_by);

create or replace function public.migration_access(p_processor_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or public.is_backend() or (public.is_staff() and public.processor_is_open(p_processor_id))
$$;

create or replace function public.migration_inventory(p_batch_id uuid)
returns table (item_id bigint, processor text, period date, source_file text, source_rows int, source_total numeric, loaded_rows int, rejected_rows int, crm_total numeric, difference numeric, status text, gap_reason text)
language sql stable security definer set search_path = public as $$
  select i.id, p.name, i.period, i.source_file, i.source_rows, i.source_total, r.total_rows, r.error_rows, x.t, x.t - i.source_total,
         case when i.import_id is null and i.gap_reason is not null then 'known gap' when i.import_id is null then 'missing'
              when r.voided_at is not null then 'rolled back' when x.t is distinct from i.source_total or r.error_rows > 0 then 'check' else 'matched' end, i.gap_reason
    from public.migration_items i join public.processors p on p.id = i.processor_id
    left join public.residual_imports r on r.id = i.import_id
    left join lateral (select coalesce(sum(l.original_amount), 0) t from public.residual_lines l where l.import_id = i.import_id and not l.voided) x on i.import_id is not null
   where i.batch_id = p_batch_id and public.migration_access(i.processor_id)
   order by p.name, i.period
$$;

create or replace function public.parallel_compare(p_batch_id uuid, p_period date)
returns table (kind text, processor text, key text, legacy numeric, crm numeric, difference numeric)
language sql stable security definer set search_path = public as $$
  with l as (select * from public.legacy_totals t where t.batch_id = p_batch_id and t.period = date_trunc('month', p_period)::date and (t.processor_id is null or public.migration_access(t.processor_id))),
  mids as (
    select 'mid'::text kind, p.name processor, coalesce(l.key, c.mid) key, l.amount legacy, c.amt crm
      from (select * from l where l.kind = 'mid') l
      full join (select v.processor_id, v.mid, sum(v.current_amount) amt from public.residuals_view v
                  where v.period = date_trunc('month', p_period)::date and v.processor_id in (select processor_id from l where l.kind = 'mid') group by 1, 2) c
        on c.processor_id = l.processor_id and c.mid = l.key
      join public.processors p on p.id = coalesce(l.processor_id, c.processor_id)),
  partners as (
    select 'partner'::text, null::text, l.key, l.amount, (select public.payee_earnings('iso', i.id, p_period) from public.iso_partners i where i.code = upper(l.key)) from l where l.kind = 'partner'),
  cash as (
    select 'cash'::text, p.name, l.key, l.amount, (select sum(d.amount) from public.deposits d where d.processor_id = l.processor_id and d.period = l.period and (l.key = 'total' or d.reference = l.key))
      from l join public.processors p on p.id = l.processor_id where l.kind = 'cash')
  select x.*, coalesce(x.crm, 0) - coalesce(x.legacy, 0) from (select * from mids union all select * from partners union all select * from cash) x
   where public.is_staff() or public.is_backend()
   order by abs(coalesce(x.crm, 0) - coalesce(x.legacy, 0)) desc, 1, 3
$$;

create or replace function public.accept_parallel_close(p_batch_id uuid, p_period date, p_note text)
returns int language plpgsql security definer set search_path = public as $$
declare v_diff int; v_rows int; v_kinds int;
begin
  if not public.is_owner() then raise exception 'Only the owner can accept a parallel close.' using errcode = '42501'; end if;
  select count(*), count(*) filter (where difference <> 0), count(distinct kind) into v_rows, v_diff, v_kinds from public.parallel_compare(p_batch_id, p_period);
  if v_rows = 0 or v_kinds < 3 then raise exception 'Load the old totals by MID, by partner and for cash first.' using errcode = 'P0001'; end if;
  if v_diff > 0 then raise exception 'There are still % difference(s). Resolve them first.', v_diff using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Add a note for the record.' using errcode = 'P0001'; end if;
  insert into public.parallel_closes (batch_id, period, differences, note, accepted_by) values (p_batch_id, date_trunc('month', p_period)::date, v_diff, btrim(p_note), auth.uid())
  on conflict (batch_id, period) do update set note = excluded.note, accepted_by = excluded.accepted_by, accepted_at = now(), differences = excluded.differences;
  return v_diff;
end $$;

create or replace function public.rollback_migration(p_batch_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; v_n int := 0; b public.migration_batches;
begin
  if not public.is_owner() then raise exception 'Only the owner can roll back a migration.' using errcode = '42501'; end if;
  select * into b from public.migration_batches where id = p_batch_id for update;
  if not found then raise exception 'Migration not found.'; end if;
  if b.status <> 'open' then raise exception 'Only an open migration can be rolled back.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.migration_items i where i.batch_id = p_batch_id and not public.migration_access(i.processor_id)) then
    raise exception 'Sign in as the designated owner with two-factor to roll this back.' using errcode = '42501'; end if;
  for r in select i.import_id from public.migration_items i join public.residual_imports x on x.id = i.import_id where i.batch_id = p_batch_id and x.voided_at is null loop
    perform public.void_import(r.import_id, 'Migration rollback: ' || p_reason);
    v_n := v_n + 1;
  end loop;
  update public.migration_batches set status = 'rolled_back', notes = concat_ws(E'\n', notes, 'Rolled back: ' || btrim(p_reason)) where id = p_batch_id;
  return jsonb_build_object('imports_voided', v_n);
end $$;

create or replace function public.set_opening_balance(p_kind text, p_payee_id uuid, p_before date, p_amount numeric)
returns void language plpgsql security definer set search_path = public as $$
declare v_period date := (date_trunc('month', p_before) - interval '1 month')::date;
begin
  if not public.is_owner() then raise exception 'Only the owner can set an opening balance.' using errcode = '42501'; end if;
  if p_amount < 0 then raise exception 'Enter the amount still to recover as a positive number.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.payee_periods where payee_kind = p_kind and payee_id = p_payee_id) then
    raise exception 'This partner already has closed statements.' using errcode = 'P0001'; end if;
  insert into public.payee_periods (payee_kind, payee_id, period, earnings, carried_in, recovered, carried_out, payable, closed_by)
  values (p_kind, p_payee_id, v_period, 0, p_amount, 0, p_amount, 0, auth.uid());
end $$;

create or replace function public.golive_status(p_batch_id uuid)
returns table (step text, ok boolean, detail text)
language plpgsql stable security definer set search_path = public as $$
declare v_block int; v_items int; v_bad int; v_close int; v_reh timestamptz; v_unasked int;
begin
  if not public.is_owner() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select count(*) into v_block from public.switch_blockers();
  select count(*), count(*) filter (where i.status not in ('matched', 'known gap')) into v_items, v_bad from public.migration_inventory(p_batch_id) i;
  select count(*) into v_close from public.parallel_closes c where c.batch_id = p_batch_id and c.differences = 0;
  select max(performed_at) into v_reh from public.rehearsals where kind = 'restore' and passed;
  select count(*) into v_unasked from public.statement_exceptions where status = 'open' and (public.is_private_owner() or public.processor_is_open(processor_id));
  return query values
    ('All history inventoried and matched', v_items > 0 and v_bad = 0, format('%s month file(s), %s to check', v_items, v_bad)),
    ('Two complete parallel closes with no differences', v_close >= 2, format('%s of 2 accepted', v_close)),
    ('Every active MID has a tested route', v_block = 0, case when v_block = 0 then 'All covered' else format('%s MID(s) still blocked', v_block) end),
    ('No open statement exceptions', v_unasked = 0, format('%s open', v_unasked)),
    ('Restore rehearsed in the last 90 days', coalesce(v_reh > now() - interval '90 days', false), coalesce('Last passed ' || to_char(v_reh, 'YYYY-MM-DD'), 'Not yet rehearsed'));
end $$;

create or replace function public.sign_off_migration(p_batch_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v text;
begin
  if not public.is_private_owner() then raise exception 'The designated owner signs off, with two-factor.' using errcode = '42501'; end if;
  select string_agg(step, '; ') into v from public.golive_status(p_batch_id) where not ok;
  if v is not null then raise exception 'Not ready to switch: %', v using errcode = 'P0001'; end if;
  update public.migration_batches set status = 'signed_off', signed_by = auth.uid(), signed_at = now() where id = p_batch_id and status = 'open';
  if not found then raise exception 'This migration is not open.' using errcode = 'P0001'; end if;
end $$;

create table if not exists public.rehearsals (
  id            bigint generated always as identity primary key,
  kind          text not null check (kind in ('restore', 'continuity')),
  performed_at  timestamptz not null default now(),
  backup_ref    text,
  minutes       int check (minutes > 0),
  passed        boolean not null,
  result        text not null check (length(btrim(result)) > 4),
  checklist     jsonb not null default '[]'::jsonb,
  created_by    uuid references public.profiles(id) default auth.uid()
);
create index if not exists rehearsals_created_by_idx on public.rehearsals (created_by);

-- ---------------------------------------------------------------------------
-- RLS, audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['business_expenses', 'line_questions', 'calendar_links', 'migration_batches', 'migration_items', 'legacy_totals', 'parallel_closes', 'rehearsals'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
    if t <> 'calendar_links' then
      execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
      execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function public.write_audit()', t);
    end if;
  end loop;
end $$;
create policy expenses_owner on public.business_expenses for select to authenticated using (public.is_owner() and (public.is_private_owner() or public.merchant_is_public(merchant_id)));
create policy expenses_owner_insert on public.business_expenses for insert to authenticated with check (public.is_owner() and (public.is_private_owner() or public.merchant_is_public(merchant_id)));
grant select, insert on public.business_expenses to authenticated;
create policy line_questions_select on public.line_questions for select to authenticated using (
  public.staff_can_see_line(residual_line_id) or (iso_partner_id = public.my_iso_partner_id() and public.line_is_public(residual_line_id)));
grant select on public.line_questions to authenticated;
create policy calendar_links_own on public.calendar_links for all to authenticated using (profile_id = (select auth.uid()) and public.is_staff()) with check (profile_id = (select auth.uid()) and public.is_staff());
grant select, insert, update, delete on public.calendar_links to authenticated;
create policy migration_batches_select on public.migration_batches for select to authenticated using (public.is_staff());
create policy migration_batches_insert on public.migration_batches for insert to authenticated with check (public.is_owner() and status = 'open' and signed_by is null);
grant select, insert on public.migration_batches to authenticated;
create policy migration_items_select on public.migration_items for select to authenticated using (public.migration_access(processor_id));
create policy migration_items_write on public.migration_items for insert to authenticated with check (public.migration_access(processor_id) and exists (select 1 from public.migration_batches b where b.id = batch_id and b.status = 'open'));
create policy migration_items_update on public.migration_items for update to authenticated using (public.migration_access(processor_id) and exists (select 1 from public.migration_batches b where b.id = batch_id and b.status = 'open'));
grant select, insert, update on public.migration_items to authenticated;
create policy legacy_totals_select on public.legacy_totals for select to authenticated using (public.is_staff() and (processor_id is null or public.migration_access(processor_id)));
create policy legacy_totals_insert on public.legacy_totals for insert to authenticated with check (public.is_staff() and (processor_id is null or public.migration_access(processor_id)) and exists (select 1 from public.migration_batches b where b.id = batch_id and b.status = 'open'));
create policy legacy_totals_update on public.legacy_totals for update to authenticated using (public.is_staff() and (processor_id is null or public.migration_access(processor_id)) and exists (select 1 from public.migration_batches b where b.id = batch_id and b.status = 'open'));
grant select, insert, update on public.legacy_totals to authenticated;
create policy parallel_closes_select on public.parallel_closes for select to authenticated using (public.is_staff());
grant select on public.parallel_closes to authenticated;
create policy rehearsals_select on public.rehearsals for select to authenticated using (public.is_staff());
create policy rehearsals_insert on public.rehearsals for insert to authenticated with check (public.is_owner());
grant select, insert on public.rehearsals to authenticated;
grant usage on all sequences in schema public to service_role;

do $$
declare f text;
begin
  foreach f in array array['retained_lines(date, date)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['void_expense(bigint, text)', 'owner_profit(date, date)', 'owner_cash_days(date, date)', 'money_summary(date, date)', 'ask_line_question(uuid, text)',
     'answer_line_question(bigint, text)', 'cpa_export(date, date)', 'cpa_summary(date, date)', 'offboard_user(uuid, uuid, text)', 'migration_access(uuid)', 'migration_inventory(uuid)',
     'parallel_compare(uuid, date)', 'accept_parallel_close(uuid, date, text)', 'rollback_migration(uuid, text)', 'set_opening_balance(text, uuid, date, numeric)', 'golive_status(uuid)', 'sign_off_migration(uuid)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
