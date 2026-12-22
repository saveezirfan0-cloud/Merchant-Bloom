-- My day, task series, meetings, alerts and the smaller scope gaps found in the acceptance review.
-- V01 to V03, V05, V21 to V24, V26, V28, V31, V33 to V35, N23, U60-20, U62-19, U65-04.

-- ---------------------------------------------------------------- new columns
alter table public.ops_settings
  add column meeting_grace_minutes int not null default 15 check (meeting_grace_minutes between 0 and 1440),
  add column alert_email boolean not null default false;   -- the owner approves the e-mail fallback by turning it on
alter table public.tasks
  add column priority text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  add column remind_minutes int check (remind_minutes between 0 and 20160),
  add column series_start date,
  add column series_time time;
alter table public.meetings
  add column first_starts_at timestamptz,
  add column change_reason text;

-- Where a request came from. The app sends the page; a call that skips the app is marked as direct.
create or replace function public.request_route() returns text language sql stable set search_path = public as $$
  select case when coalesce(current_setting('request.headers', true), '') = '' then null
              else left(coalesce(nullif(current_setting('request.headers', true)::jsonb ->> 'x-route', ''), 'direct call'), 200) end
$$;
alter table public.task_events add column route text default public.request_route();

-- ---------------------------------------------------------------- one rule for "may this alert name the record"
create or replace function public.record_is_public(p_href text) returns boolean language plpgsql stable security definer set search_path = public as $$
declare v text[] := regexp_match(coalesce(p_href, ''), '^/(tasks|cases|merchants|leads|applications|meetings)(?:/|\?id=)([0-9a-f]{8}-[0-9a-f-]{27})$'); v_id uuid; v_ok boolean;
begin
  if v is null then return true; end if;
  v_id := v[2]::uuid;
  case v[1]
    when 'tasks' then select not t.sanitized and public.merchant_is_public(t.merchant_id) and (t.lead_id is null or public.lead_is_public(t.lead_id)) into v_ok from public.tasks t where t.id = v_id;
    when 'cases' then select not c.private and public.merchant_is_public(c.merchant_id) into v_ok from public.cases c where c.id = v_id;
    when 'merchants' then v_ok := public.merchant_is_public(v_id);
    when 'leads' then v_ok := public.lead_is_public(v_id);
    when 'applications' then select public.program_is_public(a.program_id) and public.merchant_is_public(a.merchant_id) and public.entity_is_public(a.legal_entity_id) into v_ok from public.applications a where a.id = v_id;
    else select public.merchant_is_public(m.merchant_id) and (m.lead_id is null or public.lead_is_public(m.lead_id)) into v_ok from public.meetings m where m.id = v_id;
  end case;
  return coalesce(v_ok, true);
end $$;
-- Released work keeps its neutral wording and reaches only a person who still has the program.
create or replace function public.record_open_to(p_href text, p_who uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.record_is_public(p_href) or exists (
    select 1 from public.tasks t join public.program_grants g on g.program_id = t.program_id and g.profile_id = p_who and g.revoked_at is null where t.sanitized and '/tasks/' || t.id = p_href)
$$;
revoke all on function public.request_route(), public.record_is_public(text), public.record_open_to(text, uuid) from public, anon;
grant execute on function public.request_route(), public.record_is_public(text), public.record_open_to(text, uuid) to authenticated, service_role;
-- An alert about a record that became private later disappears for everyone else at once, also from the history.
create policy alerts_record_open on public.alerts as restrictive for select to authenticated
  using ((select public.is_private_owner()) or audience = 'private' or public.record_open_to(href, (select auth.uid())));

create or replace function public.raise_alert(p_key text, p_kind text, p_severity text, p_audience text, p_profile uuid, p_title text, p_detail text DEFAULT NULL::text, p_href text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; v_to record;
begin
  -- What has become private is taken back from everyone who was told before, history included.
  if p_audience = 'private' then
    update public.alerts set audience = 'private', profile_id = null, read_by = null, read_at = null where dedupe_key = p_key and audience <> 'private';
  end if;
  insert into public.alerts (dedupe_key, kind, severity, audience, profile_id, title, detail, href)
  values (p_key, p_kind, p_severity, p_audience, p_profile, p_title, p_detail, p_href)
  on conflict (dedupe_key) where resolved_at is null do nothing
  returning id into v_id;
  if v_id is null then return false; end if;
  if p_severity = 'critical' then
    for v_to in
      select distinct p.email from public.profiles p
       where p.active and p.email <> '' and (
             (p_audience = 'user' and p.id = p_profile)
          or (p_audience = 'private' and p.is_designated_owner and p.role = 'owner')
          or (p_audience in ('owner', 'staff') and (p.role = 'owner' or p.id = (select backup_person from public.ops_settings where id))))
    loop
      -- Nothing about a private provider leaves the CRM.
      insert into public.outbox_messages (to_email, subject, body, kind)
      values (v_to.email,
              case when p_audience = 'private' then 'Merchant Bloom: an item needs your attention' else 'Merchant Bloom: ' || p_title end,
              case when p_audience = 'private' then 'Sign in with two-factor to see it.' else coalesce(p_detail, p_title) end, 'alert');
    end loop;
  end if;
  return true;
end $function$
;

-- ---------------------------------------------------------------- tasks: priority, reminder, series
create or replace function public.task_overdue(t public.tasks) returns boolean language sql stable set search_path = public as $$
  select t.status = 'open' and coalesce(t.due_at < now(), t.due_on < public.eastern_today(), false)
$$;
revoke all on function public.task_overdue(public.tasks) from public, anon;
grant execute on function public.task_overdue(public.tasks) to authenticated, service_role;

create or replace function public.guard_protected_task()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.due_at is not null and (tg_op = 'INSERT' or new.due_at is distinct from old.due_at) then new.due_on := (new.due_at at time zone new.due_tz)::date;
  elsif tg_op = 'UPDATE' and new.due_on is distinct from old.due_on then new.due_at := null; end if;
  if coalesce(current_setting('mb.task_internal', true), '') = 'on' then
    if tg_op = 'UPDATE' and (new.title, new.due_on, new.due_at, new.assigned_to, new.status, new.priority, new.remind_minutes, new.recurrence) is distinct from (old.title, old.due_on, old.due_at, old.assigned_to, old.status, old.priority, old.remind_minutes, old.recurrence) then new.version := old.version + 1; end if;
    return new;
  end if;
  if tg_op = 'INSERT' then
    -- The first date and hour of a series. Moving one date later never moves the others.
    new.series_start := case when new.recurrence <> 'none' then coalesce(new.due_on, public.eastern_today()) end;
    new.series_time := case when new.recurrence <> 'none' then (new.due_at at time zone new.due_tz)::time end;
    new.version := 1; new.original_due_on := new.due_on;
    new.protected := public.is_owner() and new.assigned_to is not null and new.assigned_to <> auth.uid();
    new.assigned_by := case when new.protected then auth.uid() end;
    new.work_state := case when new.protected then 'assigned' end;
    return new;
  end if;
  if old.protected and not public.is_backend() and auth.uid() is distinct from old.assigned_by and not public.is_designated_owner() then
    raise exception 'This was assigned by an administrator. Submit your work or ask for a change.' using errcode = '42501';
  end if;
  if (new.protected, new.assigned_by, new.version, new.original_due_on, new.work_state, new.series_start, new.series_time) is distinct from (old.protected, old.assigned_by, old.version, old.original_due_on, old.work_state, old.series_start, old.series_time) and not public.is_backend() then
    raise exception 'Use the task''s own buttons for this.' using errcode = 'P0001';
  end if;
  if new.recurrence is distinct from old.recurrence then
    new.series_start := case when new.recurrence <> 'none' then coalesce(new.due_on, public.eastern_today()) end;
    new.series_time := case when new.recurrence <> 'none' then (new.due_at at time zone new.due_tz)::time end;
  end if;
  if not old.protected and new.assigned_to is distinct from old.assigned_to and public.is_owner() and new.assigned_to is not null and new.assigned_to <> auth.uid() and new.status = 'open' then
    new.protected := true; new.assigned_by := auth.uid(); new.work_state := 'assigned';
  elsif old.protected and new.assigned_to is distinct from old.assigned_to then new.work_state := 'assigned'; end if;
  if old.protected and new.status = 'done' and old.status <> 'done' and auth.uid() = old.assigned_to then
    raise exception 'Someone else has to accept your own work.' using errcode = '42501';
  end if;
  if (new.title, new.due_on, new.due_at, new.assigned_to, new.status, new.priority, new.remind_minutes, new.recurrence) is distinct from (old.title, old.due_on, old.due_at, old.assigned_to, old.status, old.priority, old.remind_minutes, old.recurrence) then new.version := old.version + 1; end if;
  return new;
end $function$
;

alter table public.tasks disable trigger user;
update public.tasks set series_start = coalesce(original_due_on, due_on, created_at::date), series_time = (due_at at time zone due_tz)::time where recurrence <> 'none';
alter table public.tasks enable trigger user;

-- The next date is counted from the first date of the series, so 31 January is followed by 28 February and then 31 March.
create or replace function public.next_task_date(t public.tasks) returns date language plpgsql stable set search_path = public as $$
declare v_start date := coalesce(t.series_start, t.original_due_on, t.due_on, public.eastern_today()); v_after date; n int;
begin
  -- A series nobody touched for months comes back with its last month, not with hundreds of tasks.
  v_after := greatest(v_start, t.original_due_on, public.eastern_today() - 32);
  if t.recurrence = 'daily' then return v_after + 1; end if;
  if t.recurrence = 'weekly' then return v_start + ((v_after - v_start) / 7 + 1) * 7; end if;
  if t.recurrence <> 'monthly' then return null; end if;
  n := (extract(year from v_after)::int - extract(year from v_start)::int) * 12 + extract(month from v_after)::int - extract(month from v_start)::int;
  if (v_start + make_interval(months => n))::date <= v_after then n := n + 1; end if;
  return (v_start + make_interval(months => n))::date;
end $$;
create or replace function public.add_next_task(t public.tasks) returns public.tasks language plpgsql security definer set search_path = public as $$
declare v_next date := public.next_task_date(t); v_flag text := coalesce(current_setting('mb.task_internal', true), ''); v public.tasks;
begin
  perform set_config('mb.task_internal', 'on', true);
  insert into public.tasks (title, details, assigned_to, backup_to, due_on, due_at, due_tz, lead_id, merchant_id, sanitized, program_id, recurrence, previous_task_id, protected, assigned_by, work_state, original_due_on, priority, remind_minutes, series_start, series_time)
  values (t.title, t.details, t.assigned_to, t.backup_to, v_next, case when t.series_time is not null then (v_next + t.series_time) at time zone t.due_tz end, t.due_tz,
          t.lead_id, t.merchant_id, t.sanitized, t.program_id, t.recurrence, t.id, t.protected, t.assigned_by, case when t.protected then 'assigned' end, v_next, t.priority, t.remind_minutes, coalesce(t.series_start, t.original_due_on, v_next), t.series_time)
  on conflict (previous_task_id) where previous_task_id is not null do nothing returning * into v;
  perform set_config('mb.task_internal', v_flag, true);
  return v;
end $$;
-- Finishing or cancelling one date leads to the next one. Setting "repeats" to never ends the series.
create or replace function public.next_recurring_task() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status <> 'open' and old.status = 'open' and new.recurrence <> 'none' then perform public.add_next_task(new); end if;
  return null;
end $$;
revoke all on function public.next_task_date(public.tasks), public.add_next_task(public.tasks), public.next_recurring_task() from public, anon, authenticated;

-- The person assigned hears about a new assignment, and about a change to one. The history says what changed and from where.
create or replace function public.announce_task() returns trigger language plpgsql security definer set search_path = public as $$
declare v_due text := coalesce(to_char(new.due_at at time zone new.due_tz, 'Mon DD, HH12:MI AM'), to_char(new.due_on, 'Mon DD')); v_note text;
begin
  if not new.protected or new.status <> 'open' or new.assigned_to is null then return null; end if;
  if tg_op = 'INSERT' or new.assigned_to is distinct from old.assigned_to or not old.protected then
    insert into public.task_events (task_id, event, note) values (new.id, case when tg_op = 'INSERT' then 'assigned' else 'reassigned' end,
      case when tg_op = 'UPDATE' and new.assigned_to is distinct from old.assigned_to then 'From ' || public.person_name(old.assigned_to) || ' to ' || public.person_name(new.assigned_to) end);
    perform public.raise_alert('task-assigned:' || new.id || ':' || new.version, 'task_assigned', 'info', 'user', new.assigned_to, 'New assignment: ' || new.title, 'Due ' || v_due, '/tasks/' || new.id);
  elsif coalesce(current_setting('mb.task_internal', true), '') <> 'on' then
    v_note := nullif(concat_ws('. ',
      case when new.title <> old.title then 'New title' end, case when new.details is distinct from old.details then 'New details' end,
      case when (new.due_on, new.due_at) is distinct from (old.due_on, old.due_at) then 'Due ' || coalesce(to_char(old.due_at at time zone old.due_tz, 'Mon DD, HH12:MI AM'), to_char(old.due_on, 'Mon DD'), 'no date') || ' → ' || coalesce(v_due, 'no date') end,
      case when new.priority <> old.priority then 'Priority ' || old.priority || ' → ' || new.priority end, case when new.remind_minutes is distinct from old.remind_minutes then 'Reminder changed' end,
      case when new.recurrence <> old.recurrence then 'Repeats ' || old.recurrence || ' → ' || new.recurrence end), '');
    if v_note is not null then
      insert into public.task_events (task_id, event, note) values (new.id, 'changed', v_note);
      if new.assigned_to is distinct from auth.uid() then
        perform public.raise_alert('task-changed:' || new.id || ':' || new.version, 'task_changed', 'info', 'user', new.assigned_to, 'Assignment changed: ' || new.title, v_note, '/tasks/' || new.id);
      end if;
    end if;
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------- meetings: moving and cancelling
create or replace function public.guard_meeting() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.starts_at is distinct from old.starts_at then
    new.first_starts_at := coalesce(old.first_starts_at, old.starts_at);
    -- A time read from the person's own calendar has no reason to give.
    if new.external_id is null and length(btrim(coalesce(new.change_reason, ''))) < 3 then raise exception 'Say why the meeting is moved.' using errcode = 'P0001'; end if;
  end if;
  if new.status is distinct from old.status then
    if new.status in ('held', 'missed') and new.starts_at > now() then raise exception 'This meeting has not started yet. Move it or cancel it.' using errcode = 'P0001'; end if;
    new.outcome_at := case when new.status <> 'scheduled' then now() end;
  end if;
  if (new.starts_at, new.ends_at, new.status) is distinct from (old.starts_at, old.ends_at, old.status) then
    -- What was said about the old time no longer counts.
    update public.alerts set resolved_at = now() where resolved_at is null and kind in ('meeting_missed', 'meeting_outcome', 'meeting_absent', 'meeting_reminder') and href = '/meetings?id=' || old.id;
  end if;
  return new;
end $$;
revoke all on function public.guard_meeting() from public, anon, authenticated;
create trigger guard_meeting before update on public.meetings for each row execute function public.guard_meeting();

-- ---------------------------------------------------------------- was it delivered (not the same as: was it read)
create table public.alert_deliveries (
  alert_id bigint not null references public.alerts(id) on delete cascade, profile_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  channel text not null check (channel in ('desktop', 'email')), status text not null default 'unknown' check (status in ('unknown', 'shown', 'queued', 'sent', 'simulated', 'failed')),
  outbox_id bigint references public.outbox_messages(id) on delete set null, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (alert_id, profile_id, channel)
);
alter table public.alert_deliveries enable row level security;
revoke all on public.alert_deliveries from anon, authenticated;
grant select, insert, update on public.alert_deliveries to authenticated; grant all on public.alert_deliveries to service_role;
create policy alert_deliveries_own on public.alert_deliveries for select to authenticated using (profile_id = (select auth.uid()));
create policy alert_deliveries_claim on public.alert_deliveries for insert to authenticated with check (profile_id = (select auth.uid()) and channel = 'desktop' and status = 'unknown' and outbox_id is null);
create policy alert_deliveries_confirm on public.alert_deliveries for update to authenticated using (profile_id = (select auth.uid()) and channel = 'desktop') with check (profile_id = (select auth.uid()) and channel = 'desktop' and status in ('shown', 'failed') and outbox_id is null);

-- The next alerts to show on screen, each to one browser once. What does not fit now comes with the next call. The person's own rules decide what they see.
create or replace function public.claim_alerts() returns table (id bigint, kind text) language sql volatile set search_path = public as $$
  with pick as (select a.id, a.kind from public.alerts a where a.read_at is null and a.resolved_at is null and a.created_at > now() - interval '24 hours'
                   and not exists (select 1 from public.alert_deliveries d where d.alert_id = a.id and d.profile_id = auth.uid() and d.channel = 'desktop')
                 order by array_position(array['critical', 'warning', 'info'], a.severity), a.id limit 3),
       put as (insert into public.alert_deliveries (alert_id, channel) select p.id, 'desktop' from pick p on conflict do nothing returning alert_id)
  select p.id, p.kind from pick p join put on put.alert_id = p.id
$$;
revoke all on function public.claim_alerts() from public, anon;
grant execute on function public.claim_alerts() to authenticated;

-- When nothing was shown on screen or read within 15 minutes, one e-mail without any detail. Critical alerts already have their own e-mail.
create or replace function public.queue_alert_mail() returns int language plpgsql security definer set search_path = public as $$
declare r record; v_mail bigint; n int := 0;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  update public.alert_deliveries d set status = o.status, updated_at = now() from public.outbox_messages o where o.id = d.outbox_id and d.status = 'queued' and o.status <> 'queued';
  if not (select alert_email from public.ops_settings where id) then return 0; end if;
  for r in select p.id, p.email, array_agg(a.id) ids from public.alerts a join public.profiles p on (a.audience = 'user' and p.id = a.profile_id) or (a.audience = 'private' and p.is_designated_owner)
            where p.active and p.role in ('owner', 'staff') and p.email <> '' and a.severity <> 'critical' and a.read_at is null and a.resolved_at is null
              and a.created_at between now() - interval '24 hours' and now() - interval '15 minutes' and (a.audience = 'private' or public.record_open_to(a.href, p.id))
              and not exists (select 1 from public.alert_deliveries d where d.alert_id = a.id and d.profile_id = p.id and (d.channel = 'email' or d.status = 'shown'))
            group by p.id, p.email loop
    insert into public.outbox_messages (to_email, subject, body, kind) values (r.email, 'Merchant Bloom: something is waiting for you', 'Sign in and open Alerts to see it.', 'alert') returning id into v_mail;
    insert into public.alert_deliveries (alert_id, profile_id, channel, status, outbox_id) select x, r.id, 'email', 'queued', v_mail from unnest(r.ids) x;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.queue_alert_mail() from public, anon, authenticated;
grant execute on function public.queue_alert_mail() to service_role;

-- ---------------------------------------------------------------- the monitors
create or replace function public.run_monitors()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  r record; v_keys text[] := '{}'; k text; v_new int := 0; v_set public.ops_settings; v_aud text; v_escalated int := 0; v_reassigned int := 0;
  v_all boolean := public.is_backend() or public.is_private_owner(); v_boss uuid; v_due text; v_who text;
begin
  if not (public.is_backend() or public.is_owner()) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtext('mb-monitors'));
  select * into v_set from public.ops_settings where id;
  select id into v_boss from public.profiles where is_designated_owner and active and role = 'owner' limit 1;

  for r in select * from public.staff_absences where applied_at is null and current_date between starts_on and ends_on loop
    perform public.reassign_work(r.profile_id, r.backup_to, 'Absence cover ' || r.starts_on || ' to ' || r.ends_on);
    update public.staff_absences set applied_at = now() where id = r.id;
    v_reassigned := v_reassigned + 1;
  end loop;

  -- Overdue cases: one escalation, to the backup and the owner.
  for r in select c.*, c.private or not public.merchant_is_public(c.merchant_id) priv from public.cases c where c.status in ('open', 'waiting') and c.due_at < now() loop
    k := 'case-overdue:' || r.id; v_keys := v_keys || k;
    v_aud := case when r.priv then 'private' else 'owner' end;
    if r.escalated_at is null then
      update public.cases set escalated_at = now(), priority = case when priority in ('low', 'normal') then 'high' else priority end where id = r.id;
      insert into public.case_events (case_id, kind, body) values (r.id, 'escalation', 'Deadline missed: escalated to the owner and the backup');
      v_escalated := v_escalated + 1;
    end if;
    if public.raise_alert(k, 'case_overdue', 'warning', v_aud, null, r.ref || ' missed its deadline', r.subject, '/cases/' || r.id) then v_new := v_new + 1; end if;
    if r.backup_to is not null and not r.priv then
      k := k || ':backup'; v_keys := v_keys || k;
      perform public.raise_alert(k, 'case_overdue', 'warning', 'user', r.backup_to, r.ref || ' is overdue and you are the backup', r.subject, '/cases/' || r.id);
    end if;
  end loop;

  -- Overdue work: once to the person, once to the administrator who assigned it, once to the designated owner.
  for r in select t.*, public.record_is_public('/tasks/' || t.id) pub, public.record_open_to('/tasks/' || t.id, t.assigned_to) mine, public.record_open_to('/tasks/' || t.id, t.assigned_by) boss
             from public.tasks t where public.task_overdue(t) loop
    k := 'task-overdue:' || r.id;
    v_due := 'Due ' || coalesce(to_char(r.due_at at time zone r.due_tz, 'Mon DD, HH12:MI AM'), to_char(r.due_on, 'Mon DD'));
    if r.assigned_to is not null and r.mine then
      v_keys := v_keys || k;
      if public.raise_alert(k, 'task_overdue', 'warning', 'user', r.assigned_to, 'Overdue task: ' || r.title, v_due, '/tasks/' || r.id) then v_new := v_new + 1; end if;
    end if;
    if r.assigned_by is not null and r.boss and r.assigned_by is distinct from r.assigned_to and r.assigned_by is distinct from v_boss then
      v_keys := v_keys || (k || ':assigner');
      perform public.raise_alert(k || ':assigner', 'task_overdue', 'warning', 'user', r.assigned_by, 'Overdue assignment: ' || r.title, public.person_name(r.assigned_to) || '. ' || v_due, '/tasks/' || r.id);
    end if;
    if not r.pub or v_boss is distinct from r.assigned_to then
      v_keys := v_keys || (k || ':owner');
      perform public.raise_alert(k || ':owner', 'task_overdue', 'warning', case when not r.pub then 'private' when v_boss is null then 'owner' else 'user' end, case when r.pub then v_boss end,
        'Overdue: ' || r.title, public.person_name(r.assigned_to) || '. ' || v_due, '/tasks/' || r.id);
    end if;
  end loop;

  -- Meetings: not confirmed, held without an outcome, and confirmed missed are three separate alerts. Passing time alone never means "missed".
  -- An entry read from someone's own calendar stays with that person unless it is linked to an account or a lead.
  for r in select m.*, public.record_is_public('/meetings?id=' || m.id) pub, m.ends_at < now() - make_interval(mins => v_set.meeting_grace_minutes) late,
                  m.external_id is null or m.merchant_id is not null or m.lead_id is not null work, (select c.id from public.profiles c where c.id = m.created_by and c.role = 'owner' and c.active) admin,
                  case m.status when 'scheduled' then 'missed' when 'held' then 'outcome' else 'absent' end step
             from public.meetings m
            where (m.status = 'scheduled' and m.ends_at < now() - make_interval(mins => v_set.meeting_grace_minutes)) or (m.status = 'held' and coalesce(btrim(m.outcome), '') = '')
               or (m.status = 'missed' and coalesce(m.outcome_at, m.updated_at) > now() - interval '30 days') loop
    k := 'meeting-' || r.step || ':' || r.id;
    v_aud := case r.step when 'missed' then 'Was this meeting held? ' when 'outcome' then 'Outcome not recorded: ' else 'Meeting missed: ' end || r.title;
    v_who := public.person_name(r.owner_id) || ', ' || to_char(r.starts_at at time zone 'America/New_York', 'Mon DD, HH12:MI AM') || coalesce('. ' || nullif(btrim(r.outcome), ''), '');
    if r.pub and r.step <> 'absent' then
      v_keys := v_keys || k;
      if public.raise_alert(k, 'meeting_' || r.step, case r.step when 'outcome' then 'info' else 'warning' end, 'user', r.owner_id, v_aud, case r.step when 'missed' then 'Mark it as held, missed or cancelled.' else 'Add what was agreed.' end, '/meetings?id=' || r.id) then v_new := v_new + 1; end if;
    end if;
    continue when not r.work or not r.late;
    if r.pub and r.admin is not null and r.admin <> r.owner_id and r.admin is distinct from v_boss then
      v_keys := v_keys || (k || ':admin');
      perform public.raise_alert(k || ':admin', 'meeting_' || r.step, 'warning', 'user', r.admin, v_aud, v_who, '/meetings?id=' || r.id);
    end if;
    if not r.pub or v_boss is distinct from r.owner_id then
      v_keys := v_keys || (k || ':owner');
      perform public.raise_alert(k || ':owner', 'meeting_' || r.step, 'warning', case when not r.pub then 'private' when v_boss is null then 'owner' else 'user' end, case when r.pub then v_boss end,
        v_aud, v_who, '/meetings?id=' || r.id);
    end if;
  end loop;
  -- Half an hour before. The time is part of the key, so a moved meeting is announced for its new time only.
  for r in select m.* from public.meetings m where m.status = 'scheduled' and m.starts_at between now() and now() + interval '30 minutes' and public.record_is_public('/meetings?id=' || m.id) loop
    k := 'meeting-soon:' || r.id || ':' || extract(epoch from r.starts_at)::bigint; v_keys := v_keys || k;
    perform public.raise_alert(k, 'meeting_reminder', 'info', 'user', r.owner_id, 'Starts soon: ' || r.title, to_char(r.starts_at at time zone 'America/New_York', 'HH12:MI AM') || ' Eastern' || coalesce(', ' || r.location, ''), '/meetings?id=' || r.id);
  end loop;

  for r in select * from public.mailbox_accounts where enabled and revoked_at is null
            and coalesce(last_success_at, created_at) < now() - make_interval(mins => v_set.mailbox_poll_minutes * 3) loop
    k := 'mailbox:' || r.id; v_keys := v_keys || k;
    if public.raise_alert(k, 'mailbox_down', 'critical', 'staff', null, 'Mailbox monitoring is down: ' || r.address,
         'No successful check since ' || to_char(coalesce(r.last_success_at, r.created_at) at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC. Read the inbox by hand until it recovers.', '/mailbox') then
      v_new := v_new + 1;
      if r.backup_to is not null then
        insert into public.outbox_messages (to_email, subject, body, kind)
        select email, 'Merchant Bloom: cover the ' || r.address || ' inbox', 'Automatic monitoring is down. Please check the inbox by hand until you hear it has recovered.', 'alert'
          from public.profiles where id = r.backup_to and active;
      end if;
    end if;
  end loop;

  for r in select h.*, public.program_is_public(h.program_id) pub from public.connection_health() h where h.stale loop
    k := 'feed:' || r.program_id || ':' || coalesce(r.last_period::text, 'none'); v_keys := v_keys || k;
    if public.raise_alert(k, 'feed_stale', 'warning', case when r.pub then 'staff' else 'private' end, null,
         r.processor || ' statement is late', 'Last good import: ' || coalesce(to_char(r.last_good_at, 'YYYY-MM-DD'), 'never') || '. Fallback: ' || r.fallback, '/connections') then
      v_new := v_new + 1;
      insert into public.cases (kind, subject, description, due_at, source, thread_key, private)
      values ('feed', r.processor || ' (' || r.program || '): statement is late', 'Fallback: ' || r.fallback, null, 'monitor', k, not r.pub)
      on conflict (thread_key) do nothing;
    end if;
  end loop;

  for r in select a.*, (a.merchant_id is not null and not public.merchant_is_public(a.merchant_id))
                      or (a.processor_id is not null and not public.processor_is_open(a.processor_id)) priv
             from public.agreements a where a.status = 'active' and a.ends_on - a.notice_days <= current_date loop
    k := 'renewal:' || r.id || ':' || r.ends_on; v_keys := v_keys || k;
    if public.raise_alert(k, 'renewal', case when r.ends_on < current_date then 'critical' else 'warning' end, case when r.priv then 'private' else 'owner' end, null,
         r.title || case when r.ends_on < current_date then ' expired ' else ' ends ' end || r.ends_on,
         case when r.auto_renews then 'Renews automatically unless notice is given.' else 'Does not renew automatically.' end, '/agreements') then v_new := v_new + 1; end if;
  end loop;

  for r in select x.*, case when x.merchant_id is null then public.processor_is_open(x.processor_id) else public.merchant_is_public(x.merchant_id) end pub
             from public.activity_review() x where x.kind in ('feed_incident', 'inactive') loop
    k := 'activity:' || coalesce(r.merchant_id, r.processor_id) || ':' || r.period; v_keys := v_keys || k;
    if public.raise_alert(k, case when r.kind = 'inactive' then 'merchant_inactive' else 'feed_incident' end, 'warning', case when r.pub then 'staff' else 'private' end, null,
         case when r.kind = 'inactive' then r.dba_name || ' (' || r.mid || ') had no activity' else r.processor || ': most accounts are silent' end,
         r.note, '/activity') then v_new := v_new + 1; end if;
  end loop;

  update public.signing_envelopes set status = 'expired' where status in ('sent', 'viewed') and expires_at < now();
  for r in select d.*, d.private or not public.merchant_is_public(d.merchant_id) priv from public.vault_documents d where d.expires_on is not null and d.purged_at is null and d.status <> 'rejected' and d.expires_on <= current_date + 30 loop
    k := 'document:' || r.id; v_keys := v_keys || k;
    if public.raise_alert(k, 'document_expiring', 'warning', case when r.priv then 'private' else 'owner' end, null,
         'Document ' || r.ref || case when r.expires_on < current_date then ' expired ' else ' expires ' end || r.expires_on, 'Ask for a current copy.', '/vault') then v_new := v_new + 1; end if;
  end loop;

  if v_set.backup_expected and not exists (select 1 from public.job_heartbeats where job = 'backup' and last_ok_at > now() - interval '26 hours') then
    k := 'backup'; v_keys := v_keys || k;
    if public.raise_alert(k, 'backup_missed', 'critical', 'owner', null, 'Nightly backup missed',
         'No successful off-site backup in the last 26 hours. Run scripts/backup/backup.sh by hand and check the job.', '/overview') then v_new := v_new + 1; end if;
  end if;

  -- Another administrator's run does not see private feeds and accounts, so it must not clear what it could not check.
  update public.alerts set resolved_at = now()
   where resolved_at is null and dedupe_key <> all (v_keys) and (v_all or audience <> 'private')
     and kind in ('case_overdue', 'task_overdue', 'meeting_missed', 'meeting_outcome', 'meeting_absent', 'meeting_reminder', 'mailbox_down', 'feed_stale', 'renewal',
                  'merchant_inactive', 'feed_incident', 'backup_missed', 'document_expiring');

  insert into public.job_heartbeats (job, last_ok_at, last_run_at) values ('monitors', now(), now())
  on conflict (job) do update set last_ok_at = now(), last_run_at = now(), last_error = null;
  return jsonb_build_object('new_alerts', v_new, 'open_conditions', cardinality(v_keys), 'escalated', v_escalated, 'absences_applied', v_reassigned);
end $function$
;

create or replace function public.run_work_monitors()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; v_t public.tasks; v_open boolean; v_soon text[]; v_rule public.follow_up_rules; v_set public.ops_settings; v_boss uuid; v_who uuid; v_task uuid; v_fu bigint; v_new int := 0; v_clear int := 0; v_keys text[] := '{}'; k text;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.apply_due_relationships(); perform public.sync_milestones();
  select * into v_set from public.ops_settings where id;
  select id into v_boss from public.profiles where is_designated_owner and active and role = 'owner' limit 1;
  -- One task for each date of a series, also when an earlier one is still open. Looks back a month at most.
  for v_t in select t.* from public.tasks t where t.status = 'open' and t.recurrence <> 'none' and not exists (select 1 from public.tasks n where n.previous_task_id = t.id) loop
    while v_t.id is not null and public.next_task_date(v_t) <= public.eastern_today() loop v_t := public.add_next_task(v_t); end loop;
  end loop;
  for r in select * from public.current_issues() loop
    r.private := r.private or not public.merchant_is_public(r.merchant_id);
    v_keys := v_keys || r.issue_key;
    insert into public.follow_ups (issue_key, kind, title, detail, since, merchant_id, application_id, processor_id, period, projected_monthly, confirmed_gap, private, href)
    values (r.issue_key, r.kind, r.title, r.detail, r.since, r.merchant_id, r.application_id, r.processor_id, r.period, r.projected, r.confirmed, r.private, r.href)
    on conflict (issue_key) where status = 'open' do update set detail = excluded.detail, projected_monthly = excluded.projected_monthly, confirmed_gap = excluded.confirmed_gap, private = excluded.private returning id into v_fu;
    select task_id is not null or opened_at < now() into v_open from public.follow_ups where id = v_fu;
    if not v_open then v_new := v_new + 1; end if;
    if r.private then
      -- Private work reaches the designated owner only, also when it became private later.
      perform public.raise_alert('issue:' || r.issue_key, 'follow_up', 'warning', 'private', null, r.title, r.detail, r.href);
    end if;
    continue when r.private or v_open;
    select * into v_rule from public.follow_up_rules where kind = r.kind;
    v_who := coalesce((select id from public.profiles where id = r.assignee and active and role in ('owner', 'staff')), (select id from public.profiles where id = v_rule.owner_id and active), (select id from public.profiles where id = v_set.case_owner and active), v_boss);
    continue when v_who is null;
    perform set_config('mb.task_internal', 'on', true);
    insert into public.tasks (title, details, assigned_to, backup_to, due_on, original_due_on, merchant_id, protected, assigned_by, work_state)
    values (r.title, r.detail, v_who, nullif(coalesce(v_rule.backup_id, v_set.backup_person), v_who), public.eastern_today() + v_rule.due_days, public.eastern_today() + v_rule.due_days, r.merchant_id, v_who is distinct from v_boss, case when v_who is distinct from v_boss then v_boss end, case when v_who is distinct from v_boss then 'assigned' end) returning id into v_task;
    perform set_config('mb.task_internal', '', true);
    update public.follow_ups set task_id = v_task where id = v_fu;
  end loop;
  for r in select f.id, f.task_id from public.follow_ups f where f.status = 'open' and f.issue_key <> all (v_keys) loop
    update public.follow_ups set status = 'cleared', closed_at = now(), outcome = 'The condition cleared' where id = r.id;
    perform set_config('mb.task_internal', 'on', true);
    update public.tasks set status = 'cancelled' where id = r.task_id and status = 'open' and coalesce(work_state, 'assigned') in ('assigned', 'acknowledged');
    perform set_config('mb.task_internal', '', true);
    v_clear := v_clear + 1;
  end loop;
  update public.alerts set resolved_at = now() where kind = 'follow_up' and resolved_at is null and substr(dedupe_key, 7) <> all (v_keys);
  -- Reminders: at the time chosen on the task, or a day before an exact deadline. A date without an hour counts from 9 in the morning.
  v_soon := '{}';
  for r in select t.*, coalesce(t.remind_minutes, case when t.due_at is not null then 1440 end) mins, coalesce(t.due_at, (t.due_on + time '09:00') at time zone 'America/New_York') at_time
             from public.tasks t where t.status = 'open' and t.assigned_to is not null and not public.task_overdue(t) loop
    continue when r.mins is null or r.at_time is null or r.at_time - make_interval(mins => r.mins) > now() or not public.record_open_to('/tasks/' || r.id, r.assigned_to);
    k := 'task-soon:' || r.id || ':' || r.version; v_soon := v_soon || k;
    perform public.raise_alert(k, 'task_reminder', 'info', 'user', r.assigned_to, 'Due soon: ' || r.title, 'Due ' || coalesce(to_char(r.due_at at time zone r.due_tz, 'Mon DD, HH12:MI AM'), to_char(r.due_on, 'Mon DD')), '/tasks/' || r.id);
  end loop;
  update public.alerts set resolved_at = now() where kind = 'task_reminder' and resolved_at is null and dedupe_key <> all (v_soon);
  perform public.queue_alert_mail();
  return jsonb_build_object('new', v_new, 'cleared', v_clear, 'open', cardinality(v_keys));
end $function$
;

-- ---------------------------------------------------------------- the owner's view of the team
create or replace function public.team_workload() returns table (profile_id uuid, person text, open_tasks bigint, overdue bigint, due_week bigint, oldest_days int, handed_in bigint, requests bigint, done bigint, done_late bigint, postponed bigint, reassigned bigint, cancelled bigint, cases bigint, cases_late bigint, meetings bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can see the team''s workload.' using errcode = '42501'; end if;
  return query
  with see as (select t.*, public.task_overdue(t) late, (t.completed_at at time zone t.due_tz)::date done_on from public.tasks t
                where public.is_private_owner() or public.record_is_public('/tasks/' || t.id)),
  a as (select s.assigned_to who, count(*) filter (where s.status = 'open') o, count(*) filter (where s.late) l, count(*) filter (where s.status = 'open' and not s.late and s.due_on <= public.eastern_today() + 7) w,
               max(public.eastern_today() - coalesce(s.original_due_on, s.due_on)) filter (where s.late) d, count(*) filter (where s.status = 'open' and s.work_state = 'submitted') h,
               count(*) filter (where s.status = 'done' and s.completed_at > now() - interval '30 days') f, count(*) filter (where s.status = 'done' and s.completed_at > now() - interval '30 days' and s.done_on > coalesce(s.original_due_on, s.due_on)) fl,
               count(*) filter (where s.status = 'cancelled' and s.updated_at > now() - interval '30 days') x from see s group by 1),
  q as (select r.requested_by who, count(*) filter (where r.status = 'pending' and s.status = 'open') p, count(*) filter (where r.status = 'approved' and r.kind = 'extension' and r.decided_at > now() - interval '30 days') e from public.task_requests r join see s on s.id = r.task_id group by 1),
  g as (select s.assigned_to who, count(*) n from public.task_events v join see s on s.id = v.task_id where v.event = 'reassigned' and v.created_at > now() - interval '30 days' group by 1),
  c as (select k.assigned_to who, count(*) n, count(*) filter (where k.due_at < now()) l from public.cases k where k.status in ('open', 'waiting') and (public.is_private_owner() or public.record_is_public('/cases/' || k.id)) group by 1),
  m as (select z.owner_id who, count(*) n from public.meetings z where (z.status = 'scheduled' and z.ends_at < now() - (select make_interval(mins => meeting_grace_minutes) from public.ops_settings where id) or (z.status = 'held' and coalesce(btrim(z.outcome), '') = ''))
          and (public.is_private_owner() or public.record_is_public('/meetings?id=' || z.id)) group by 1),
  p as (select f.id, coalesce(f.full_name, f.email) nm from public.profiles f where (f.role in ('owner', 'staff') and f.active) or f.id in (select who from a where o > 0 union select who from c)
        union all select null, 'Nobody yet' where exists (select 1 from a where who is null and o > 0) or exists (select 1 from c where who is null))
  select p.id, p.nm, coalesce(a.o, 0), coalesce(a.l, 0), coalesce(a.w, 0), a.d, coalesce(a.h, 0), coalesce(q.p, 0), coalesce(a.f, 0), coalesce(a.fl, 0), coalesce(q.e, 0), coalesce(g.n, 0), coalesce(a.x, 0), coalesce(c.n, 0), coalesce(c.l, 0), coalesce(m.n, 0)
    from p left join a on a.who is not distinct from p.id left join q on q.who = p.id left join g on g.who = p.id left join c on c.who is not distinct from p.id left join m on m.who = p.id
   order by coalesce(a.l, 0) desc, p.nm;
end $$;
revoke all on function public.team_workload() from public, anon;
grant execute on function public.team_workload() to authenticated;

-- ---------------------------------------------------------------- applications and accounts per processor, each state on its own
create or replace function public.processor_states() returns table (processor_id uuid, bucket text, applications bigint) language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can see processor performance.' using errcode = '42501'; end if;
  return query
  select g.processor_id, case when a.status in ('submitted', 'underwriting') then 'with_processor' when a.merchant_id is null then 'pending_issuance' else public.account_state(m) end, count(*)
    from public.applications a join public.programs g on g.id = a.program_id left join public.merchants m on m.id = a.merchant_id
   where a.status in ('submitted', 'underwriting', 'approved') and (public.is_private_owner() or public.record_is_public('/applications/' || a.id)) group by 1, 2;
end $$;
revoke all on function public.processor_states() from public, anon;
grant execute on function public.processor_states() to authenticated;

-- ---------------------------------------------------------------- a statement from a processor nobody registered
create table public.refused_files (
  id bigint generated always as identity primary key, file_name text not null, headers text[] not null default '{}', processor_typed text not null, sender uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), handled_at timestamptz, handled_by uuid references public.profiles(id) on delete set null
);
alter table public.refused_files enable row level security;
revoke all on public.refused_files from anon, authenticated;
grant select on public.refused_files to authenticated; grant all on public.refused_files to service_role;
create policy refused_files_private on public.refused_files for select to authenticated using ((select public.is_private_owner()));
-- Only the name and the column headings are kept. The rows are never stored.
create or replace function public.report_refused_file(p_file_name text, p_headers text[], p_processor text) returns void language plpgsql security definer set search_path = public as $$
declare v bigint; v_heads text[];
begin
  perform public.require_module('residuals', 'edit');
  if not public.is_staff() then raise exception 'Only staff can import residuals.' using errcode = '42501'; end if;
  if exists (select 1 from public.processors where lower(btrim(name)) = lower(btrim(p_processor)) and visibility = 'open') then return; end if;
  select coalesce(array_agg(left(h, 80) order by n), '{}') into v_heads from unnest(p_headers[1:60]) with ordinality u(h, n);
  -- Sending the same file again does not alert twice.
  if exists (select 1 from public.refused_files where sender = auth.uid() and file_name = left(p_file_name, 200) and lower(processor_typed) = lower(left(btrim(p_processor), 120)) and handled_at is null) then return; end if;
  insert into public.refused_files (file_name, headers, processor_typed) values (left(p_file_name, 200), v_heads, left(btrim(p_processor), 120)) returning id into v;
  perform public.raise_alert('refused-file:' || v, 'refused_file', 'warning', 'private', null, 'A statement from an unknown processor was refused', 'Sent by ' || public.person_name(auth.uid()) || ' as "' || left(btrim(p_processor), 120) || '": ' || left(p_file_name, 200), '/imports');
end $$;
create or replace function public.close_refused_file(p_id bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_private_owner() then raise exception 'Only the designated owner can do this.' using errcode = '42501'; end if;
  update public.refused_files set handled_at = now(), handled_by = auth.uid() where id = p_id and handled_at is null;
  update public.alerts set resolved_at = now() where dedupe_key = 'refused-file:' || p_id and resolved_at is null;
end $$;
revoke all on function public.report_refused_file(text, text[], text), public.close_refused_file(bigint) from public, anon;
grant execute on function public.report_refused_file(text, text[], text), public.close_refused_file(bigint) to authenticated;
