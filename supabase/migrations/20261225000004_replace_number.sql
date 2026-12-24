-- A processor can issue a new number for the same business. The old account stays as it was, closed, with its
-- history and earnings; the new one starts on the date with the same partner and terms and points back to it.
alter table public.merchants add column replaces_id uuid references public.merchants(id);
create unique index merchants_replaces_idx on public.merchants (replaces_id);
alter table public.merchants add constraint merchants_replaces_other check (replaces_id <> id);

-- Only replace_mid sets the link.
create or replace function public.guard_replaces() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.replaces_id is distinct from (case when tg_op = 'UPDATE' then old.replaces_id end) and coalesce(current_setting('mb.replace_mid', true), '') <> 'on' and not public.is_backend() then
    raise exception 'Use Replace the number on the account.' using errcode = 'P0001';
  end if;
  return new;
end $$;
create trigger guard_replaces before insert or update of replaces_id on public.merchants for each row execute function public.guard_replaces();

create or replace function public.replace_mid(p_merchant uuid, p_mid text, p_on date, p_reason text) returns uuid
language plpgsql security definer set search_path = public as $$
declare m public.merchants; v_new uuid; v_mid text := btrim(coalesce(p_mid, '')); r public.split_rules; v_rule uuid;
begin
  if not public.is_owner() then raise exception 'Only the owner can replace a merchant number.' using errcode = '42501'; end if;
  select * into m from public.merchants where id = p_merchant for update;
  if not found or not public.staff_can_see_merchant(p_merchant) then raise exception 'Merchant not found.'; end if;
  if v_mid = '' or v_mid = m.mid then raise exception 'Enter the new number from the processor.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  if p_on is null or p_on > public.eastern_today() or p_on < m.opened_on then raise exception 'Check the date.' using errcode = 'P0001'; end if;
  if m.merged_into is not null then raise exception 'This account was merged. Use the one it was merged into.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.merchants where replaces_id = p_merchant) then raise exception 'This number was already replaced.' using errcode = 'P0001'; end if;
  perform set_config('mb.replace_mid', 'on', true);
  insert into public.merchants (mid, dba_name, legal_name, iso_partner_id, processor, status, split_pct_override, contact_name, contact_email, contact_phone, city, state, opened_on, processor_id, program_id, legal_entity_id,
                                location_name, effective_from, restricted, house_approved, referral_partner_id, assigned_to, source, originated_by, site_id, product, replaces_id)
  values (v_mid, m.dba_name, m.legal_name, m.iso_partner_id, m.processor, 'active', m.split_pct_override, m.contact_name, m.contact_email, m.contact_phone, m.city, m.state, p_on, m.processor_id, m.program_id, m.legal_entity_id,
          m.location_name, p_on, m.restricted, m.house_approved, m.referral_partner_id, m.assigned_to, m.source, m.originated_by, m.site_id, m.product, m.id)
  returning id into v_new;
  perform set_config('mb.replace_mid', '', true);
  if v_new is null then return null; end if; -- the number belongs to a private account: the designated owner was told
  insert into public.merchant_contacts (merchant_id, role, full_name, email, phone) select v_new, role, full_name, email, phone from public.merchant_contacts where merchant_id = m.id;
  -- The terms still in force go along with their own dates. The old account keeps its copy for late lines.
  for r in select * from public.split_rules where merchant_id = m.id and active and coalesce(effective_to, 'infinity') >= p_on loop
    insert into public.split_rules (name, merchant_id, iso_partner_id, effective_from, effective_to, partial_month, over_allocation_reason, active)
    values (r.name, v_new, r.iso_partner_id, r.effective_from, r.effective_to, r.partial_month, r.over_allocation_reason, true) returning id into v_rule;
    insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, rate, as_referrer, ends_at) select v_rule, seq, payee_kind, payee_id, pct, basis, rate, as_referrer, ends_at from public.split_rule_steps where rule_id = r.id;
  end loop;
  insert into public.item_rates (program_id, merchant_id, payee_kind, payee_id, rate, effective_from, effective_to)
  select program_id, v_new, payee_kind, payee_id, rate, effective_from, effective_to from public.item_rates where merchant_id = m.id and coalesce(effective_to, 'infinity') >= p_on;
  if m.closed_on is null then perform public.set_account_state(m.id, 'closed', p_on, 'Replaced by ' || v_mid || '. ' || btrim(p_reason)); end if;
  insert into public.account_events (merchant_id, event, happened_on, reason) values (v_new, 'registered', p_on, 'Replaces ' || m.mid || '. ' || btrim(p_reason));
  return v_new;
exception when unique_violation then raise exception 'That number already exists on this program.' using errcode = 'P0001';
end $$;
revoke all on function public.replace_mid(uuid, text, date, text), public.guard_replaces() from public, anon;
grant execute on function public.replace_mid(uuid, text, date, text) to authenticated;

-- A replaced number is not a lost merchant.
CREATE OR REPLACE FUNCTION public.processor_performance(p_month date)
 RETURNS TABLE(processor_id uuid, processor text, pending bigint, live bigint, suspended bigint, closed bigint, submitted bigint, submitted_live_pct numeric, attrition_pct numeric, scope text, volume numeric, transactions bigint, gross numeric, shares numeric, retained numeric, costs numeric, deposited numeric, statement_on date, deposit_on date)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare m date := date_trunc('month', p_month)::date;
begin
  if not public.is_owner() then raise exception 'Only the owner can see processor performance.' using errcode = '42501'; end if;
  return query
  with sc(scope, f, t) as (values ('month', m, m), ('prior', (m - interval '1 month')::date, (m - interval '1 month')::date), ('year', date_trunc('year', m)::date, m), ('lifetime', '2000-01-01'::date, m)),
  pr as (select p.* from public.processors p where public.is_private_owner() or public.processor_is_open(p.id)),
  mer as (select x.processor_id pid, public.account_state(x) st, x.closed_on, x.live_since, exists (select 1 from public.merchants n where n.replaces_id = x.id) replaced from public.merchants x where x.merged_into is null and (public.is_private_owner() or public.merchant_is_public(x.id))),
  ac as (select pid, count(*) filter (where st in ('approved_not_live', 'unverified')) a, count(*) filter (where st = 'live') b, count(*) filter (where st = 'suspended') c, count(*) filter (where st = 'closed' and not replaced) d,
                round(count(*) filter (where not replaced and closed_on between m - interval '1 year' and m + interval '1 month')::numeric / nullif(count(*) filter (where live_since < m - interval '1 year' and coalesce(closed_on, 'infinity') >= m - interval '1 year'), 0) * 100, 1) att from mer group by 1),
  ap as (select g.processor_id pid, count(*) n, round(count(*) filter (where l.account_state = 'live')::numeric / nullif(count(*), 0) * 100, 1) c from public.applications a join public.programs g on g.id = a.program_id
           join lateral (select public.account_state(z) account_state from (select 1) o left join public.merchants z on z.id = a.merchant_id) l on true where a.submitted_on is not null and (public.is_private_owner() or public.program_is_public(a.program_id)) group by 1),
  pl as (select q.processor_id pid, s.scope sc, sum(q.volume) v, sum(q.transactions)::bigint tx, sum(q.gross) g, sum(q.shares) sh from public.performance_lines() q join sc s on q.period between s.f and s.t group by 1, 2),
  co as (select e.processor_id pid, s.scope sc, sum(e.costs) c from public.contract_expectations e join sc s on e.period between s.f and s.t where e.superseded_at is null group by 1, 2),
  de as (select d.processor_id pid, s.scope sc, sum(d.amount) a, max(d.received_on) o from public.deposits d join sc s on d.period between s.f and s.t group by 1, 2),
  im as (select i.processor_id pid, s.scope sc, max(i.created_at)::date o from public.residual_imports i join sc s on i.period between s.f and s.t where i.voided_at is null group by 1, 2)
  select pr.id, pr.name, coalesce(ac.a, 0), coalesce(ac.b, 0), coalesce(ac.c, 0), coalesce(ac.d, 0), coalesce(ap.n, 0), ap.c, ac.att, s.scope, pl.v, pl.tx, pl.g, pl.sh, pl.g - pl.sh, co.c, de.a, im.o, de.o
    from pr cross join sc s left join ac on ac.pid = pr.id left join ap on ap.pid = pr.id left join pl on pl.pid = pr.id and pl.sc = s.scope left join co on co.pid = pr.id and co.sc = s.scope left join de on de.pid = pr.id and de.sc = s.scope left join im on im.pid = pr.id and im.sc = s.scope
   order by pr.name;
end $function$;

-- What each partner was really paid, by calendar year of the payment.
create or replace function public.cpa_payees(p_from date, p_to date)
returns table (payee_kind text, payee_id uuid, payee text, year int, payments bigint, paid numeric, simulated numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.is_owner() or (public.my_role()::text = 'cpa' and public.iso_mfa_satisfied())) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_to < p_from or p_to - p_from > 1100 then raise exception 'Choose a period of up to three years.' using errcode = 'P0001'; end if;
  return query
  select i.payee_kind, i.payee_id, coalesce(max(a.name), max(b.name), 'Payee'), extract(year from public.eastern_date(t.released_at))::int, count(*), sum(t.amount), coalesce(sum(t.amount) filter (where t.simulated), 0)
    from public.payout_transfers t join public.payout_items i on i.id = t.item_id
    left join public.iso_partners a on i.payee_kind = 'iso' and a.id = i.payee_id left join public.referral_partners b on i.payee_kind = 'referral' and b.id = i.payee_id
   where t.outcome = 'confirmed' and public.eastern_date(t.released_at) between p_from and p_to
   group by i.payee_kind, i.payee_id, 4 order by 3, 4;
end $$;
revoke all on function public.cpa_payees(date, date) from public, anon;
grant execute on function public.cpa_payees(date, date) to authenticated;

-- share_merchant_contact already puts a new contact in the directory. This second trigger did it again, so a person could be listed twice.
drop trigger if exists adopt_merchant_contact on public.merchant_contacts;
drop function if exists public.adopt_merchant_contact();

-- Mail counts as answered only by an answer.
CREATE OR REPLACE FUNCTION public.core_issues()
 RETURNS TABLE(issue_key text, kind text, title text, detail text, since date, merchant_id uuid, application_id uuid, processor_id uuid, period date, projected numeric, confirmed numeric, private boolean, assignee uuid, href text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with t as (select public.eastern_today() d), ru as (select r.kind k, r.after_days n from public.follow_up_rules r where r.enabled),
  late as (select h.processor_id, min(h.processor) nm, string_agg(h.program, ', ') pr, max(h.last_good_at)::date last_ok, bool_or(not public.processor_is_open(h.processor_id)) priv from public.connection_health() h where h.stale
             -- A program that never sent a file is late only once an account has been live long enough to be on one.
             and (h.last_good_at is not null or exists (select 1 from public.merchants m where m.program_id = h.program_id and m.live_since < public.eastern_today() - 45)) group by 1),
  act as (select * from public.activity_review()),
  out as (select l.processor_id from late l union select a.processor_id from act a where a.kind = 'feed_incident'),
  est_app as (select distinct on (e.application_id) e.application_id, e.monthly_amount from public.revenue_estimates e where e.application_id is not null order by 1, e.id desc),
  est_mer as (select distinct on (e.merchant_id) e.merchant_id, e.monthly_amount from public.revenue_estimates e where e.merchant_id is not null order by 1, e.id desc),
  ap as (select a.*, g.processor_id from public.applications a join public.programs g on g.id = a.program_id),
  mer as (select m.*, public.account_state(m) st from public.merchants m where m.merged_into is null),
  dep as (select i.processor_id, i.period, max(i.created_at)::date got from public.residual_imports i where i.voided_at is null group by 1, 2)
  select 'stalled:' || a.id || ':' || a.status, 'stalled_application', a.dba_name || ': application has not moved', a.ref || ', ' || replace(a.status, '_', ' ') || ' since ' || a.status_on, a.status_on, a.merchant_id, a.id, a.processor_id, null::date, x.monthly_amount, null::numeric,
         not public.program_is_public(a.program_id), a.assigned_to, '/applications/' || a.id
    from ap a cross join t join ru on ru.k = 'stalled_application' left join est_app x on x.application_id = a.id where a.status in ('prospect', 'received', 'incomplete', 'pre_submitted', 'submitted', 'underwriting') and a.status_changed_at::date <= t.d - ru.n
  union all
  select 'documents:' || a.id, 'missing_documents', a.dba_name || ': documents missing', (select string_agg(replace(p, '_', ' '), ', ') from unnest(f.proofs) p where not exists (select 1 from public.application_proofs q where q.application_id = a.id and q.kind = p)), a.status_on, null, a.id, a.processor_id, null, null, null, not public.program_is_public(a.program_id), a.assigned_to, '/applications/' || a.id
    from ap a cross join t join ru on ru.k = 'missing_documents' join public.application_templates f on f.id = a.template_id
   where a.status in ('received', 'incomplete', 'pre_submitted') and a.created_at::date <= t.d - ru.n and exists (select 1 from unnest(f.proofs) p where not exists (select 1 from public.application_proofs q where q.application_id = a.id and q.kind = p))
  union all
  select 'notlive:' || a.id, 'approved_not_live', a.dba_name || ': approved, not processing', case when a.merchant_id is null then 'The MID has not been issued.' else 'No transaction or settlement recorded.' end, a.decided_on, a.merchant_id, a.id, a.processor_id, null, coalesce(x.monthly_amount, y.monthly_amount), null,
         not public.program_is_public(a.program_id) or not public.merchant_is_public(a.merchant_id), a.assigned_to, '/applications/' || a.id
    from ap a cross join t join ru on ru.k = 'approved_not_live' left join mer m on m.id = a.merchant_id left join est_app x on x.application_id = a.id left join est_mer y on y.merchant_id = a.merchant_id
   where a.status = 'approved' and (a.merchant_id is null or m.st = 'approved_not_live') and a.decided_on <= t.d - ru.n and a.processor_id not in (select processor_id from out)
  union all
  select 'settle:' || m.id, 'awaiting_settlement', m.dba_name || ': no first settlement yet', 'Live since ' || m.live_since, m.live_since, m.id, null, m.processor_id, null, x.monthly_amount, null, not public.merchant_is_public(m.id), m.assigned_to, '/merchants/' || m.id
    from mer m cross join t join ru on ru.k = 'awaiting_settlement' left join est_mer x on x.merchant_id = m.id
   where m.st = 'live' and m.live_since <= t.d - ru.n and exists (select 1 from public.account_milestones q where q.merchant_id = m.id and q.kind = 'first_transaction') and not exists (select 1 from public.account_milestones q where q.merchant_id = m.id and q.kind in ('first_settlement', 'first_residual')) and m.processor_id not in (select processor_id from out)
  union all
  select 'residual:' || m.id, 'awaiting_residual', m.dba_name || ': no first residual yet', 'Live since ' || m.live_since || '. Missing evidence, not a confirmed shortage.', m.live_since, m.id, null, m.processor_id, null, x.monthly_amount, null, not public.merchant_is_public(m.id), m.assigned_to, '/merchants/' || m.id
    from mer m cross join t join ru on ru.k = 'awaiting_residual' left join est_mer x on x.merchant_id = m.id
   where m.st = 'live' and m.live_since <= t.d - ru.n and not exists (select 1 from public.account_milestones q where q.merchant_id = m.id and q.kind = 'first_residual') and m.processor_id not in (select processor_id from out)
  union all
  select 'late:' || l.processor_id || ':' || coalesce(l.last_ok::text, 'never'), 'late_statement', l.nm || ': statement is late', l.pr || '. Last good file ' || coalesce(l.last_ok::text, 'never') || '.', l.last_ok, null, null, l.processor_id, null, null, null, l.priv, null, '/connections' from late l join ru on ru.k = 'late_statement'
  union all
  select 'incident:' || a.processor_id || ':' || a.period, 'feed_incident', a.processor || ': most accounts went quiet', a.note, a.period, null, null, a.processor_id, a.period, null, null, not public.processor_is_open(a.processor_id), null, '/activity' from act a join ru on ru.k = 'feed_incident' where a.kind = 'feed_incident' and a.processor_id not in (select processor_id from late)
  union all
  select 'inactive:' || a.merchant_id || ':' || a.period, 'inactive_merchant', a.dba_name || ': no activity', a.note, a.period, a.merchant_id, null, a.processor_id, a.period, null, null, not public.merchant_is_public(a.merchant_id), (select assigned_to from public.merchants where id = a.merchant_id), '/merchants/' || a.merchant_id
    from act a join ru on ru.k = 'inactive_merchant' where a.kind = 'inactive' and a.processor_id not in (select processor_id from out)
  union all
  select 'deposit:' || d.processor_id || ':' || d.period, 'missing_deposit', p.name || ': no deposit for ' || to_char(d.period, 'Mon YYYY'), 'The statement arrived on ' || d.got || '.', d.got, null, null, d.processor_id, d.period, null, null, p.visibility <> 'open', null, '/money'
    from dep d join public.processors p on p.id = d.processor_id cross join t join ru on ru.k = 'missing_deposit' where d.got <= t.d - ru.n and d.period >= t.d - interval '6 months' and not exists (select 1 from public.deposits x where x.processor_id = d.processor_id and x.period = d.period)
  union all
  select 'gap:' || d.processor_id || ':' || d.period, 'deposit_gap', p.name || ': deposit does not match ' || to_char(d.period, 'Mon YYYY'), 'Statement ' || s.total || ', received ' || r.got || '.', d.got, null, null, d.processor_id, d.period, null, s.total - r.got, p.visibility <> 'open', null, '/money'
    from dep d join public.processors p on p.id = d.processor_id cross join t join ru on ru.k = 'deposit_gap'
    cross join lateral (select sum(v.current_amount) total from public.residuals_view v where v.processor_id = d.processor_id and v.period = d.period) s
    cross join lateral (select sum(x.amount) got from public.deposits x where x.processor_id = d.processor_id and x.period = d.period) r
   where d.period >= t.d - interval '6 months' and r.got is not null and abs(s.total - r.got) >= 0.01
  union all
  select 'variance:' || e.id, 'residual_variance', coalesce(m.dba_name, 'MID ' || e.mid) || ': confirmed shortage', 'From the statement for ' || to_char(e.period, 'Mon YYYY') || '.', e.created_at::date, e.merchant_id, null, e.processor_id, e.period, null, abs(e.amount), not public.processor_is_open(e.processor_id) or not public.merchant_is_public(e.merchant_id), m.assigned_to, '/exceptions'
    from public.statement_exceptions e left join public.merchants m on m.id = e.merchant_id join ru on ru.k = 'residual_variance' where e.status = 'open' and e.kind = 'fixed_shortfall' and e.amount is not null
  union all
  select 'dispute:' || c.id, 'dispute_deadline', c.ref || ': dispute deadline', 'Due ' || to_char(c.due_at at time zone 'America/New_York', 'Mon DD, HH12:MI AM'), c.created_at::date, c.merchant_id, null, null, null, null, c.dispute_amount, c.private or not public.merchant_is_public(c.merchant_id), c.assigned_to, '/cases/' || c.id
    from public.cases c join ru on ru.k = 'dispute_deadline' where c.kind = 'dispute' and c.status in ('open', 'waiting') and c.due_at < now() + make_interval(days => ru.n)
  union all
  select 'support:' || c.id, 'unanswered_support', c.ref || ': no answer yet', c.subject, w.since::date, c.merchant_id, null, null, null, null, null, c.private or not public.merchant_is_public(c.merchant_id), c.assigned_to, '/cases/' || c.id
    -- Waiting since the last message from outside. Opening, handing over or re-dating a case is not an answer.
    from public.cases c join ru on ru.k = 'unanswered_support' cross join lateral (select greatest(c.created_at, max(e.created_at)) since, coalesce(max(e.id), 0) last from public.case_events e where e.case_id = c.id and e.kind = 'message') w
   where c.kind = 'support' and c.status = 'open' and w.since < now() - make_interval(days => ru.n) and not exists (select 1 from public.case_events e where e.case_id = c.id and e.actor_id is not null and e.kind not in ('created', 'assignment', 'deadline') and e.id > w.last)
  union all
  select 'terminal:' || x.id, 'unreturned_terminal', m.dba_name || ': terminal ' || x.serial || ' not returned', 'Replaced on ' || x.removed_on, x.removed_on, m.id, null, m.processor_id, null, null, null, not public.merchant_is_public(m.id), m.assigned_to, '/merchants/' || m.id
    from public.terminals x join public.merchants m on m.id = x.merchant_id cross join t join ru on ru.k = 'unreturned_terminal' where x.status = 'replaced' and x.removed_on <= t.d - ru.n
$function$;

-- A gap the monitor already gave to someone does not get a second task from the daily page.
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
           or exists (select 1 from public.follow_ups f join public.tasks t on t.id = f.task_id where t.status = 'open' and f.issue_key = 'gap:' || p.id || ':' || v)
    from public.processors p
   where (public.is_private_owner() or p.visibility = 'open') and exists (select 1 from public.residual_imports r where r.processor_id = p.id and r.period = v and r.voided_at is null)
   order by p.name;
end $function$;
