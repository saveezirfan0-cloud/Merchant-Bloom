-- =============================================================================
-- V5.3 Launch — operations
--   B3  cases, disputes, equipment, escalation, absence cover
--   REN agreement renewals, basic inactivity (C3 adds the baseline comparison)
--   C4a mailbox monitoring: verified sender + MID, one case per thread
--   C4c AI drafts (drafts only; nothing here can send)
--   MYDAY meetings, recurring tasks, reminders, digests
--   B2  feed health and tested routes; B5 heartbeats and alerts
-- Private providers: anything linked to one is visible to the designated owner
-- (with two-factor) only, and alerts/e-mails about it carry no details.
-- =============================================================================

create table if not exists public.ops_settings (
  id                    boolean primary key default true check (id),
  ai_enabled            boolean not null default false,
  ai_monthly_cap_usd    numeric(8,2) not null default 40 check (ai_monthly_cap_usd >= 0),
  ai_max_data_age_days  int not null default 45 check (ai_max_data_age_days between 1 and 365),
  mailbox_poll_minutes  int not null default 5 check (mailbox_poll_minutes between 1 and 60),
  case_default_hours    int not null default 48 check (case_default_hours between 1 and 720),
  case_owner            uuid references public.profiles(id),
  backup_person         uuid references public.profiles(id),
  backup_expected       boolean not null default false,
  updated_at            timestamptz not null default now()
);
insert into public.ops_settings (id) values (true) on conflict do nothing;

-- Same missing-or-forbidden answer everywhere.
create or replace function public.item_visible(p_private boolean, p_merchant_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_private_owner()
      or (public.is_staff() and not coalesce(p_private, false) and public.merchant_is_public(p_merchant_id))
$$;

-- ---------------------------------------------------------------------------
-- Alerts, e-mail outbox, heartbeats
-- ---------------------------------------------------------------------------
create table if not exists public.alerts (
  id           bigint generated always as identity primary key,
  dedupe_key   text not null,
  kind         text not null,
  severity     text not null default 'warning' check (severity in ('info', 'warning', 'critical')),
  audience     text not null check (audience in ('staff', 'owner', 'private', 'user')),
  profile_id   uuid references public.profiles(id),
  title        text not null,
  detail       text,
  href         text,
  created_at   timestamptz not null default now(),
  read_by      uuid references public.profiles(id),
  read_at      timestamptz,
  resolved_at  timestamptz,
  constraint user_alerts_have_a_user check ((audience = 'user') = (profile_id is not null))
);
create unique index if not exists alerts_open_key on public.alerts (dedupe_key) where resolved_at is null;
create index if not exists alerts_created_idx on public.alerts (created_at desc);
create index if not exists alerts_profile_idx on public.alerts (profile_id);
create index if not exists alerts_read_by_idx on public.alerts (read_by);

create table if not exists public.outbox_messages (
  id          bigint generated always as identity primary key,
  to_email    text not null,
  subject     text not null,
  body        text,
  kind        text not null,
  secret      boolean not null default false,   -- sign-in codes / signing links: never listed in the app
  status      text not null default 'queued' check (status in ('queued', 'sent', 'simulated', 'failed')),
  attempts    int not null default 0,
  error       text,
  created_at  timestamptz not null default now(),
  sent_at     timestamptz
);
create index if not exists outbox_queue_idx on public.outbox_messages (status, id);

create table if not exists public.job_heartbeats (
  job          text primary key,
  last_ok_at   timestamptz,
  last_run_at  timestamptz not null default now(),
  last_error   text,
  details      jsonb not null default '{}'::jsonb
);

create or replace function public.raise_alert(p_key text, p_kind text, p_severity text, p_audience text, p_profile uuid,
                                              p_title text, p_detail text default null, p_href text default null)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_to record;
begin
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
end $$;

create or replace function public.mark_alert_read(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.alerts set read_by = auth.uid(), read_at = now()
   where id = p_id and read_at is null
     and ((audience = 'user' and profile_id = auth.uid()) or (audience = 'staff' and public.is_staff())
          or (audience = 'owner' and public.is_owner()) or (audience = 'private' and public.is_private_owner()));
end $$;

create or replace function public.record_heartbeat(p_job text, p_ok boolean, p_error text default null, p_details jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  insert into public.job_heartbeats (job, last_ok_at, last_run_at, last_error, details)
  values (p_job, case when p_ok then now() end, now(), case when p_ok then null else p_error end, coalesce(p_details, '{}'))
  on conflict (job) do update set last_run_at = now(), last_ok_at = case when p_ok then now() else job_heartbeats.last_ok_at end,
    last_error = excluded.last_error, details = excluded.details;
end $$;

-- ---------------------------------------------------------------------------
-- Cases
-- ---------------------------------------------------------------------------
create sequence if not exists public.case_number_seq;
create table if not exists public.cases (
  id               uuid primary key default gen_random_uuid(),
  ref              text not null unique default 'C-' || lpad(nextval('public.case_number_seq')::text, 5, '0'),
  kind             text not null default 'support' check (kind in ('support', 'dispute', 'equipment', 'feed', 'reconciliation', 'question')),
  subject          text not null check (length(btrim(subject)) > 1),
  description      text,
  merchant_id      uuid references public.merchants(id),
  terminal_id      uuid references public.terminals(id) on delete set null,
  assigned_to      uuid references public.profiles(id),
  backup_to        uuid references public.profiles(id),
  priority         text not null default 'normal' check (priority in ('low', 'normal', 'high', 'critical')),
  due_at           timestamptz not null,
  status           text not null default 'open' check (status in ('open', 'waiting', 'resolved', 'closed')),
  resolution       text,
  source           text not null default 'manual' check (source in ('manual', 'mailbox', 'monitor', 'partner')),
  thread_key       text unique,
  identity_status  text not null default 'confirmed' check (identity_status in ('confirmed', 'unconfirmed')),
  private          boolean not null default false,
  escalated_at     timestamptz,
  dispute_ref      text,
  dispute_reason   text,
  dispute_amount   numeric(14,2),
  settled_amount   numeric(14,2),
  dispute_outcome  text check (dispute_outcome in ('pending', 'won', 'lost', 'accepted')),
  created_by       uuid references public.profiles(id),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  resolved_at      timestamptz
);
create index if not exists cases_status_due_idx on public.cases (status, due_at);
create index if not exists cases_assigned_idx on public.cases (assigned_to, status);
create index if not exists cases_backup_idx on public.cases (backup_to);
create index if not exists cases_merchant_idx on public.cases (merchant_id);
create index if not exists cases_terminal_idx on public.cases (terminal_id);
create index if not exists cases_created_by_idx on public.cases (created_by);

create table if not exists public.case_events (
  id          bigint generated always as identity primary key,
  case_id     uuid not null references public.cases(id) on delete cascade,
  kind        text not null check (kind in ('created', 'note', 'status', 'assignment', 'deadline', 'escalation', 'message', 'draft')),
  body        text not null,
  actor_id    uuid references public.profiles(id),
  created_at  timestamptz not null default now()
);
create index if not exists case_events_case_idx on public.case_events (case_id, id);
create index if not exists case_events_actor_idx on public.case_events (actor_id);

create or replace function public.person_name(p_id uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(full_name, email) from public.profiles where id = p_id), 'nobody')
$$;

create or replace function public.stamp_case()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_set public.ops_settings; v_terminal_merchant uuid;
begin
  select * into v_set from public.ops_settings where id;
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.created_at := now();
    new.escalated_at := null;
    new.due_at := coalesce(new.due_at, now() + make_interval(hours => v_set.case_default_hours));
    new.assigned_to := coalesce(new.assigned_to, auth.uid(), v_set.case_owner,
                                (select id from public.profiles where role = 'owner' and active order by is_designated_owner desc, created_at limit 1));
    new.backup_to := coalesce(new.backup_to, v_set.backup_person);
    if not public.is_backend() then
      new.source := case when new.source = 'partner' then 'partner' else 'manual' end;
      new.thread_key := null;
    end if;
  else
    if (new.ref, new.created_by, new.created_at, new.source, new.thread_key)
       is distinct from (old.ref, old.created_by, old.created_at, old.source, old.thread_key) then
      raise exception 'The case reference and origin cannot change.' using errcode = 'P0001';
    end if;
    if new.merchant_id is distinct from old.merchant_id and old.merchant_id is not null and not public.is_owner() then
      raise exception 'Only the owner can move a case to another account.' using errcode = 'P0001';
    end if;
  end if;
  if new.terminal_id is not null then
    select merchant_id into v_terminal_merchant from public.terminals where id = new.terminal_id;
    if new.merchant_id is null then new.merchant_id := v_terminal_merchant;
    elsif v_terminal_merchant is distinct from new.merchant_id then
      raise exception 'That terminal belongs to another account.' using errcode = 'P0001';
    end if;
  end if;
  -- Privacy only tightens by itself; the designated owner can lift it.
  new.private := coalesce(new.private, false) or not public.merchant_is_public(new.merchant_id)
                 or (tg_op = 'UPDATE' and old.private and not public.is_private_owner());
  if new.status in ('resolved', 'closed') then
    if length(btrim(coalesce(new.resolution, ''))) < 3 then
      raise exception 'Record how the case was resolved.' using errcode = 'P0001';
    end if;
    new.resolved_at := coalesce(new.resolved_at, now());
  else
    new.resolved_at := null;
  end if;
  -- A new deadline in the future clears the escalation so a later miss escalates again.
  if tg_op = 'UPDATE' and new.due_at > now() and new.due_at is distinct from old.due_at then new.escalated_at := null; end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists stamp_case on public.cases;
create trigger stamp_case before insert or update on public.cases for each row execute function public.stamp_case();

create or replace function public.log_case_event()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.case_events (case_id, kind, body, actor_id)
    values (new.id, 'created', 'Opened and assigned to ' || public.person_name(new.assigned_to), auth.uid());
    return null;
  end if;
  if new.status <> old.status then
    insert into public.case_events (case_id, kind, body, actor_id)
    values (new.id, 'status', old.status || ' → ' || new.status || coalesce(': ' || new.resolution, ''), auth.uid());
  end if;
  if new.assigned_to is distinct from old.assigned_to or new.backup_to is distinct from old.backup_to then
    insert into public.case_events (case_id, kind, body, actor_id)
    values (new.id, 'assignment', format('Owner %s → %s, backup %s', public.person_name(old.assigned_to),
                                         public.person_name(new.assigned_to), public.person_name(new.backup_to)), auth.uid());
  end if;
  if new.due_at <> old.due_at then
    insert into public.case_events (case_id, kind, body, actor_id)
    values (new.id, 'deadline', 'New deadline ' || to_char(new.due_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI') || ' UTC', auth.uid());
  end if;
  return null;
end $$;
drop trigger if exists log_case_event on public.cases;
create trigger log_case_event after insert or update on public.cases for each row execute function public.log_case_event();

create or replace function public.case_visible(p_case_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select public.item_visible(c.private, c.merchant_id) from public.cases c where c.id = p_case_id), false)
$$;

create or replace function public.add_case_note(p_case_id uuid, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.case_visible(p_case_id) then raise exception 'Case not found.'; end if;
  if length(btrim(coalesce(p_body, ''))) < 2 then raise exception 'Write a note first.' using errcode = 'P0001'; end if;
  insert into public.case_events (case_id, kind, body, actor_id) values (p_case_id, 'note', left(btrim(p_body), 4000), auth.uid());
end $$;

-- ---------------------------------------------------------------------------
-- Absence cover
-- ---------------------------------------------------------------------------
create table if not exists public.staff_absences (
  id          bigint generated always as identity primary key,
  profile_id  uuid not null references public.profiles(id),
  backup_to   uuid not null references public.profiles(id),
  starts_on   date not null,
  ends_on     date not null,
  note        text,
  applied_at  timestamptz,
  created_by  uuid references public.profiles(id) default auth.uid(),
  created_at  timestamptz not null default now(),
  check (ends_on >= starts_on), check (backup_to <> profile_id)
);
create index if not exists staff_absences_profile_idx on public.staff_absences (profile_id);
create index if not exists staff_absences_backup_idx on public.staff_absences (backup_to);
create index if not exists staff_absences_created_by_idx on public.staff_absences (created_by);

-- Moves open work. The new person sees only what their own access allows:
-- reassignment never grants anything.
create or replace function public.reassign_work(p_from uuid, p_to uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_tasks int; v_cases int; v_leads int; v_kept int;
begin
  if not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner can reassign someone''s work.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.profiles where id = p_to and active and role in ('owner', 'staff')) then
    raise exception 'Choose an active team member.' using errcode = 'P0001';
  end if;
  update public.tasks t set assigned_to = p_to, backup_to = nullif(t.backup_to, p_to)
   where t.assigned_to = p_from and t.status = 'open'
     and (not t.sanitized or exists (select 1 from public.program_grants g where g.program_id = t.program_id and g.profile_id = p_to and g.revoked_at is null)
          or exists (select 1 from public.profiles p where p.id = p_to and p.is_designated_owner));
  get diagnostics v_tasks = row_count;
  select count(*) into v_kept from public.tasks where assigned_to = p_from and status = 'open';
  update public.cases set assigned_to = p_to, backup_to = nullif(backup_to, p_to) where assigned_to = p_from and status in ('open', 'waiting');
  get diagnostics v_cases = row_count;
  update public.leads set assigned_to = p_to where assigned_to = p_from and stage not in ('declined', 'withdrawn', 'closed', 'first_matched_residual');
  get diagnostics v_leads = row_count;
  if v_kept > 0 then
    perform public.raise_alert('reassign:' || p_from || ':' || current_date, 'reassignment', 'warning', 'private', null,
      v_kept || ' released task(s) need a new assignee', 'The backup has no access to the program, so these stayed where they are.', '/tasks?all=1');
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'reassign', 'profiles', p_from::text,
          jsonb_build_object('to', p_to, 'reason', p_reason, 'tasks', v_tasks, 'cases', v_cases, 'leads', v_leads));
  return jsonb_build_object('tasks', v_tasks, 'cases', v_cases, 'leads', v_leads, 'kept', v_kept);
end $$;

-- ---------------------------------------------------------------------------
-- Meetings, recurring tasks, reminder preferences
-- ---------------------------------------------------------------------------
create table if not exists public.meetings (
  id            uuid primary key default gen_random_uuid(),
  title         text not null check (length(btrim(title)) > 1),
  with_name     text,
  location      text,
  starts_at     timestamptz not null,
  ends_at       timestamptz not null,
  owner_id      uuid not null references public.profiles(id) default auth.uid(),
  merchant_id   uuid references public.merchants(id),
  lead_id       uuid references public.leads(id),
  status        text not null default 'scheduled' check (status in ('scheduled', 'held', 'missed', 'cancelled')),
  outcome       text,
  outcome_at    timestamptz,
  external_id   text unique,
  created_by    uuid references public.profiles(id) default auth.uid(),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index if not exists meetings_owner_idx on public.meetings (owner_id, starts_at);
create index if not exists meetings_merchant_idx on public.meetings (merchant_id);
create index if not exists meetings_lead_idx on public.meetings (lead_id);
create index if not exists meetings_created_by_idx on public.meetings (created_by);
drop trigger if exists touch_meetings on public.meetings;
create trigger touch_meetings before update on public.meetings for each row execute function public.touch_updated_at();

alter table public.tasks add column if not exists recurrence text not null default 'none' check (recurrence in ('none', 'daily', 'weekly', 'monthly'));
alter table public.tasks add column if not exists previous_task_id uuid references public.tasks(id);
create unique index if not exists tasks_previous_idx on public.tasks (previous_task_id) where previous_task_id is not null;

create or replace function public.next_recurring_task()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_next date := coalesce(new.due_on, current_date); v_step interval;
begin
  if new.status = 'done' and old.status <> 'done' and new.recurrence <> 'none' then
    v_step := case new.recurrence when 'daily' then interval '1 day' when 'weekly' then interval '7 days' else interval '1 month' end;
    loop v_next := (v_next + v_step)::date; exit when v_next > current_date; end loop;
    insert into public.tasks (title, details, assigned_to, backup_to, due_on, lead_id, merchant_id, sanitized, program_id, recurrence, previous_task_id)
    values (new.title, new.details, new.assigned_to, new.backup_to, v_next, new.lead_id, new.merchant_id, new.sanitized, new.program_id, new.recurrence, new.id)
    on conflict (previous_task_id) where previous_task_id is not null do nothing;
  end if;
  return null;
end $$;
drop trigger if exists next_recurring_task on public.tasks;
create trigger next_recurring_task after update on public.tasks for each row execute function public.next_recurring_task();

create table if not exists public.reminder_prefs (
  profile_id      uuid primary key references public.profiles(id) on delete cascade default auth.uid(),
  morning_agenda  boolean not null default true,
  end_of_day      boolean not null default false,
  morning_hour    int not null default 8 check (morning_hour between 0 and 23),
  evening_hour    int not null default 17 check (evening_hour between 0 and 23),
  timezone        text not null default 'America/New_York',
  days_ahead      int not null default 3 check (days_ahead between 0 and 30)
);
create table if not exists public.digest_log (
  profile_id uuid not null references public.profiles(id) on delete cascade,
  kind       text not null check (kind in ('morning', 'evening')),
  for_date   date not null,
  created_at timestamptz not null default now(),
  primary key (profile_id, kind, for_date)
);

-- ---------------------------------------------------------------------------
-- Agreements and renewals
-- ---------------------------------------------------------------------------
create table if not exists public.agreements (
  id                   uuid primary key default gen_random_uuid(),
  party                text not null check (party in ('processor', 'iso', 'referral', 'merchant')),
  processor_id         uuid references public.processors(id),
  iso_partner_id       uuid references public.iso_partners(id),
  referral_partner_id  uuid references public.referral_partners(id),
  merchant_id          uuid references public.merchants(id),
  title                text not null check (length(btrim(title)) > 1),
  starts_on            date,
  ends_on              date not null,
  notice_days          int not null default 60 check (notice_days between 0 and 730),
  auto_renews          boolean not null default false,
  status               text not null default 'active' check (status in ('active', 'renewed', 'ended')),
  notes                text,
  created_by           uuid references public.profiles(id) default auth.uid(),
  created_at           timestamptz not null default now(),
  check (num_nonnulls(processor_id, iso_partner_id, referral_partner_id, merchant_id) = 1),
  check ((party = 'processor') = (processor_id is not null)), check ((party = 'iso') = (iso_partner_id is not null)),
  check ((party = 'referral') = (referral_partner_id is not null)), check ((party = 'merchant') = (merchant_id is not null))
);
create index if not exists agreements_ends_idx on public.agreements (status, ends_on);
create index if not exists agreements_processor_idx on public.agreements (processor_id);
create index if not exists agreements_iso_idx on public.agreements (iso_partner_id);
create index if not exists agreements_referral_idx on public.agreements (referral_partner_id);
create index if not exists agreements_merchant_idx on public.agreements (merchant_id);
create index if not exists agreements_created_by_idx on public.agreements (created_by);

-- ---------------------------------------------------------------------------
-- Mailbox monitoring
-- ---------------------------------------------------------------------------
create table if not exists public.mailbox_accounts (
  id                    uuid primary key default gen_random_uuid(),
  address               text not null,
  provider              text not null check (provider in ('gmail', 'microsoft', 'demo')),
  assigned_to           uuid references public.profiles(id),
  backup_to             uuid references public.profiles(id),
  enabled               boolean not null default true,
  checkpoint            text,
  last_polled_at        timestamptz,
  last_success_at       timestamptz,
  consecutive_failures  int not null default 0,
  last_error            text,
  revoked_at            timestamptz,
  created_by            uuid references public.profiles(id) default auth.uid(),
  created_at            timestamptz not null default now()
);
create unique index if not exists mailbox_accounts_address on public.mailbox_accounts (lower(address));
create index if not exists mailbox_accounts_assigned_idx on public.mailbox_accounts (assigned_to);
create index if not exists mailbox_accounts_backup_idx on public.mailbox_accounts (backup_to);
create index if not exists mailbox_accounts_created_by_idx on public.mailbox_accounts (created_by);

create table if not exists public.mailbox_messages (
  id            bigint generated always as identity primary key,
  account_id    uuid not null references public.mailbox_accounts(id),
  message_id    text not null unique,      -- RFC message-ID: the same mail seen in two inboxes is one message
  thread_key    text not null,
  from_email    text not null,
  from_name     text,
  subject       text,
  body          text,
  received_at   timestamptz not null,
  match_status  text not null check (match_status in ('matched', 'ambiguous', 'unverified', 'unknown')),
  merchant_id   uuid references public.merchants(id),
  case_id       uuid references public.cases(id) on delete cascade,
  private       boolean not null default false,
  created_at    timestamptz not null default now()
);
create index if not exists mailbox_messages_account_idx on public.mailbox_messages (account_id);
create index if not exists mailbox_messages_case_idx on public.mailbox_messages (case_id);
create index if not exists mailbox_messages_merchant_idx on public.mailbox_messages (merchant_id);

create or replace function public.ingest_mail(p_account_id uuid, p_messages jsonb, p_checkpoint text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.mailbox_accounts; m jsonb; v_from text; v_mids text[]; v_by_mid uuid[]; v_by_sender uuid[]; v_candidates uuid[];
  v_status text; v_merchant uuid; v_private boolean; v_case public.cases; v_thread text; v_msg bigint;
  v_new int := 0; v_dupes int := 0; v_cases int := 0;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into a from public.mailbox_accounts where id = p_account_id for update;
  if not found or not a.enabled or a.revoked_at is not null then raise exception 'Mailbox is not active.'; end if;

  for m in select * from jsonb_array_elements(coalesce(p_messages, '[]')) loop
    if coalesce(m ->> 'message_id', '') = '' then continue; end if;
    if exists (select 1 from public.mailbox_messages where message_id = m ->> 'message_id') then
      v_dupes := v_dupes + 1; continue;
    end if;
    v_from := lower(btrim(coalesce(m ->> 'from_email', '')));
    v_thread := coalesce(nullif(m ->> 'thread_key', ''), m ->> 'message_id');

    select coalesce(array_agg(distinct x[1]), '{}') into v_mids
      from regexp_matches(coalesce(m ->> 'subject', '') || ' ' || coalesce(m ->> 'body', ''), '\y([0-9]{3,20})\y', 'g') x;
    select coalesce(array_agg(distinct id), '{}') into v_by_mid from public.merchants where mid = any (v_mids) and merged_into is null;
    select coalesce(array_agg(distinct x.id), '{}') into v_by_sender from (
      select id from public.merchants where lower(contact_email) = v_from and merged_into is null
      union select merchant_id from public.merchant_contacts where lower(email) = v_from) x;

    -- Verified = the sender is on file for exactly one account, any MID named is that account's,
    -- and the mail service did not flag the sender address as forged (SPF/DKIM/DMARC).
    if (m ->> 'auth_ok') = 'false' then
      v_merchant := null; v_status := 'unverified';
    elsif cardinality(v_by_mid) = 1 and v_by_mid[1] = any (v_by_sender) then
      v_status := 'matched'; v_merchant := v_by_mid[1];
    elsif cardinality(v_by_mid) = 0 and cardinality(v_by_sender) = 1 then
      v_status := 'matched'; v_merchant := v_by_sender[1];
    else
      v_merchant := null;
      v_status := case when cardinality(v_by_mid) > 1 or cardinality(v_by_sender) > 1 then 'ambiguous'
                       when cardinality(v_by_mid) = 1 then 'unverified' else 'unknown' end;
    end if;
    v_candidates := v_by_mid || v_by_sender;
    v_private := exists (select 1 from unnest(v_candidates) c where not public.merchant_is_public(c));

    insert into public.mailbox_messages (account_id, message_id, thread_key, from_email, from_name, subject, body, received_at, match_status, merchant_id, private)
    values (a.id, m ->> 'message_id', v_thread, v_from, left(m ->> 'from_name', 200), left(m ->> 'subject', 500), left(m ->> 'body', 20000),
            coalesce((m ->> 'received_at')::timestamptz, now()), v_status, v_merchant, v_private)
    on conflict (message_id) do nothing returning id into v_msg;
    if v_msg is null then v_dupes := v_dupes + 1; continue; end if;
    v_new := v_new + 1;

    select * into v_case from public.cases where thread_key = v_thread for update;
    if not found then
      insert into public.cases (kind, subject, merchant_id, assigned_to, backup_to, due_at, source, thread_key, identity_status, private)
      values ('support', coalesce(nullif(btrim(left(m ->> 'subject', 300)), ''), 'Support message'), v_merchant, a.assigned_to, a.backup_to, null, 'mailbox', v_thread,
              case when v_status = 'matched' then 'confirmed' else 'unconfirmed' end, v_private)
      returning * into v_case;
      v_cases := v_cases + 1;
    else
      update public.cases set private = private or v_private,
             status = case when status in ('resolved', 'closed') then 'open' else status end,
             due_at = case when status in ('resolved', 'closed') then now() + make_interval(hours => (select case_default_hours from public.ops_settings where id)) else due_at end,
             merchant_id = case when merchant_id is null and v_status = 'matched' then v_merchant else merchant_id end,
             identity_status = case when v_status = 'matched' and (merchant_id is null or merchant_id = v_merchant) then 'confirmed'
                                    when v_status = 'matched' then 'unconfirmed' else identity_status end
       where id = v_case.id;
    end if;
    update public.mailbox_messages set case_id = v_case.id where id = v_msg;
    insert into public.case_events (case_id, kind, body) values (v_case.id, 'message', 'Message from ' || v_from ||
      case v_status when 'matched' then ' (sender verified)' when 'ambiguous' then ' (more than one possible account: identity check needed)'
                    when 'unverified' then ' (sender is not on file for the MID named: identity check needed)' else ' (sender unknown: identity check needed)' end);
  end loop;

  update public.mailbox_accounts set checkpoint = coalesce(p_checkpoint, checkpoint), last_polled_at = now(), last_success_at = now(),
         consecutive_failures = 0, last_error = null where id = a.id;
  update public.alerts set resolved_at = now() where dedupe_key = 'mailbox:' || a.id and resolved_at is null;
  return jsonb_build_object('new', v_new, 'duplicates', v_dupes, 'cases_opened', v_cases);
end $$;

create or replace function public.mailbox_poll_failed(p_account_id uuid, p_error text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  update public.mailbox_accounts set last_polled_at = now(), consecutive_failures = consecutive_failures + 1, last_error = left(p_error, 500)
   where id = p_account_id;
end $$;

create or replace function public.confirm_case_identity(p_case_id uuid, p_merchant_id uuid, p_note text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.case_visible(p_case_id) then raise exception 'Case not found.'; end if;
  if not public.staff_can_see_merchant(p_merchant_id) or not exists (select 1 from public.merchants where id = p_merchant_id) then
    raise exception 'Account not found.' using errcode = 'P0001';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Record how you confirmed who the sender is.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.cases where id = p_case_id and identity_status = 'confirmed') then
    raise exception 'The identity on this case is already confirmed.' using errcode = 'P0001';
  end if;
  update public.cases set merchant_id = p_merchant_id, identity_status = 'confirmed' where id = p_case_id;
  insert into public.case_events (case_id, kind, body, actor_id) values (p_case_id, 'note', 'Identity confirmed: ' || btrim(p_note), auth.uid());
end $$;

-- ---------------------------------------------------------------------------
-- AI drafts. There is no "sent" state on purpose.
-- ---------------------------------------------------------------------------
create table if not exists public.ai_drafts (
  id             bigint generated always as identity primary key,
  case_id        uuid not null references public.cases(id) on delete cascade,
  provider       text not null,
  model          text,
  facts          jsonb not null default '[]'::jsonb,
  body           text not null,
  status         text not null default 'draft' check (status in ('draft', 'approved', 'rejected')),
  input_tokens   int not null default 0,
  output_tokens  int not null default 0,
  cost_usd       numeric(10,5) not null default 0,
  created_by     uuid references public.profiles(id) default auth.uid(),
  created_at     timestamptz not null default now(),
  decided_by     uuid references public.profiles(id),
  decided_at     timestamptz
);
create index if not exists ai_drafts_case_idx on public.ai_drafts (case_id);
create index if not exists ai_drafts_created_by_idx on public.ai_drafts (created_by);
create index if not exists ai_drafts_decided_by_idx on public.ai_drafts (decided_by);

-- Dated facts a reply may use. Each one carries its source and time. Owner comments,
-- tax/bank records and split terms are never part of it.
create or replace function public.case_facts(p_case_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.cases; v jsonb := '[]'; v_last timestamptz; v_period date; v_vol numeric; v_txn bigint; v_stale boolean; v_days int; v_mer public.merchants;
begin
  if not public.case_visible(p_case_id) then raise exception 'Case not found.'; end if;
  select * into c from public.cases where id = p_case_id;
  if c.identity_status <> 'confirmed' or c.merchant_id is null then
    return jsonb_build_object('blocked', 'Confirm who the sender is before using account data.', 'facts', v);
  end if;
  select ai_max_data_age_days into v_days from public.ops_settings where id;
  select * into v_mer from public.merchants where id = c.merchant_id;
  select i.created_at, l.period, sum(l.volume), sum(l.transactions) into v_last, v_period, v_vol, v_txn
    from public.residual_lines l join public.residual_imports i on i.id = l.import_id
   where l.merchant_id = c.merchant_id and not l.voided and not l.held
   group by i.created_at, l.period order by l.period desc, i.created_at desc limit 1;
  v_stale := v_last is null or v_last < now() - make_interval(days => v_days);
  v := v || jsonb_build_object('label', 'Account status', 'value', v_mer.status, 'source', 'CRM account record', 'as_of', v_mer.updated_at);
  if v_last is not null then
    v := v || jsonb_build_object('label', 'Volume in ' || to_char(v_period, 'Mon YYYY'), 'value', to_char(coalesce(v_vol, 0), 'FM$999,999,999,990.00'),
                                 'source', 'Processor statement import', 'as_of', v_last)
           || jsonb_build_object('label', 'Transactions in ' || to_char(v_period, 'Mon YYYY'), 'value', coalesce(v_txn, 0), 'source', 'Processor statement import', 'as_of', v_last);
  end if;
  if c.dispute_amount is not null and c.settled_amount is not null then
    v := v || jsonb_build_object('label', 'Reported vs settled', 'value', format('%s reported, %s settled, %s variance, cause not verified',
           to_char(c.dispute_amount, 'FM$999,990.00'), to_char(c.settled_amount, 'FM$999,990.00'), to_char(c.dispute_amount - c.settled_amount, 'FM$999,990.00')),
           'source', 'Case ' || c.ref, 'as_of', c.updated_at);
  end if;
  return jsonb_build_object('facts', v, 'stale', v_stale, 'last_import', v_last,
    'blocked', case when v_stale then format('The latest statement data is older than %s days. Import fresh data before drafting an answer.', v_days) end);
end $$;

create or replace function public.decide_draft(p_id bigint, p_approve boolean, p_body text default null)
returns void language plpgsql security definer set search_path = public as $$
declare d public.ai_drafts;
begin
  select * into d from public.ai_drafts where id = p_id for update;
  if not found or not public.case_visible(d.case_id) then raise exception 'Draft not found.'; end if;
  if d.status <> 'draft' then raise exception 'This draft was already decided.' using errcode = 'P0001'; end if;
  update public.ai_drafts set status = case when p_approve then 'approved' else 'rejected' end,
         body = coalesce(nullif(btrim(p_body), ''), body), decided_by = auth.uid(), decided_at = now() where id = p_id;
  insert into public.case_events (case_id, kind, body, actor_id)
  values (d.case_id, 'draft', case when p_approve then 'Draft approved. Copy it and send it yourself: the CRM does not send it.' else 'Draft rejected.' end, auth.uid());
end $$;

-- ---------------------------------------------------------------------------
-- Connections: route, freshness, tested switch
-- ---------------------------------------------------------------------------
alter table public.import_layouts add column if not exists program_id uuid references public.programs(id);
create index if not exists import_layouts_program_idx on public.import_layouts (program_id);

create table if not exists public.connection_routes (
  program_id          uuid primary key references public.programs(id) on delete cascade,
  route               text not null default 'file' check (route in ('file', 'api', 'both')),
  live_status         text not null default 'live' check (live_status in ('live', 'pending', 'prospect')),
  api_status          text not null default 'not_requested' check (api_status in ('not_requested', 'requested', 'confirmed', 'refused')),
  api_approved_by     uuid references public.profiles(id),
  api_approved_at     timestamptz,
  expected_every_days int not null default 40 check (expected_every_days between 1 and 400),
  tested_at           timestamptz,
  tested_by           uuid references public.profiles(id),
  test_evidence       text,
  fallback            text not null default 'Import the monthly file by hand',
  updated_at          timestamptz not null default now()
);
create index if not exists connection_routes_api_by_idx on public.connection_routes (api_approved_by);
create index if not exists connection_routes_tested_by_idx on public.connection_routes (tested_by);
insert into public.connection_routes (program_id) select id from public.programs on conflict do nothing;
create or replace function public.program_default_route()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.connection_routes (program_id, live_status) values (new.id, case when new.is_default then 'live' else 'pending' end) on conflict do nothing;
  return null;
end $$;
drop trigger if exists program_default_route on public.programs;
create trigger program_default_route after insert on public.programs for each row execute function public.program_default_route();

create or replace function public.connection_health()
returns table (program_id uuid, processor_id uuid, processor text, program text, route text, live_status text, api_status text, api_approved_at timestamptz,
               layouts bigint, last_good_at timestamptz, last_period date, due_by timestamptz, stale boolean,
               active_merchants bigint, tested_at timestamptz, test_evidence text, fallback text, expected_every_days int)
language sql stable security definer set search_path = public as $$
  select g.id, p.id, p.name, g.name, r.route, r.live_status, r.api_status, r.api_approved_at,
         (select count(*) from public.import_layouts l where l.processor_id = p.id and l.active and (l.program_id = g.id or l.program_id is null)),
         x.last_at, x.last_period, x.last_at + make_interval(days => r.expected_every_days),
         r.live_status = 'live' and m.n > 0 and (x.last_at is null or x.last_at + make_interval(days => r.expected_every_days) < now()),
         m.n, r.tested_at, r.test_evidence, r.fallback, r.expected_every_days
    from public.programs g
    join public.processors p on p.id = g.processor_id
    join public.connection_routes r on r.program_id = g.id
    left join lateral (select max(i.created_at) last_at, max(i.period) last_period from public.residual_imports i
                        where i.processor_id = p.id and i.voided_at is null
                          and exists (select 1 from public.residual_lines l where l.import_id = i.id and (l.program_id = g.id or l.program_id is null))) x on true
    left join lateral (select count(*) n from public.merchants m where m.program_id = g.id and m.status = 'active' and m.merged_into is null) m on true
   where public.is_private_owner() or public.is_backend()
      or (public.is_staff() and p.visibility = 'open' and not g.owner_only)
   order by p.name, g.name
$$;

create or replace function public.switch_blockers()
returns table (mid text, dba_name text, processor text, program text, reason text)
language sql stable security definer set search_path = public as $$
  select m.mid, m.dba_name, p.name, g.name, case when r.program_id is null then 'no route' else 'route not tested' end
    from public.merchants m
    left join public.programs g on g.id = m.program_id
    left join public.processors p on p.id = m.processor_id
    left join public.connection_routes r on r.program_id = g.id
   where m.status = 'active' and m.merged_into is null and (r.tested_at is null or r.live_status <> 'live')
     and (public.is_private_owner() or public.is_backend() or (public.is_staff() and public.merchant_is_public(m.id)))
   order by p.name, m.mid
$$;

create or replace function public.mark_route_tested(p_program_id uuid, p_evidence text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() or not (public.is_private_owner() or public.program_is_public(p_program_id)) then
    raise exception 'Only the owner can accept a tested route.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_evidence, ''))) < 5 then raise exception 'Note what was tested (file, month, result).' using errcode = 'P0001'; end if;
  update public.connection_routes set tested_at = now(), tested_by = auth.uid(), test_evidence = btrim(p_evidence), live_status = 'live', updated_at = now()
   where program_id = p_program_id;
end $$;

create or replace function public.set_connection_route(p_program_id uuid, p_route text, p_live text, p_api text, p_every int, p_fallback text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() or not (public.is_private_owner() or public.program_is_public(p_program_id)) then
    raise exception 'Only the owner can change a connection.' using errcode = '42501'; end if;
  if p_route in ('api', 'both') and p_api <> 'confirmed' then
    raise exception 'An API route needs confirmed read-only access from the processor first.' using errcode = 'P0001'; end if;
  update public.connection_routes set
         tested_at = case when route <> p_route then null else tested_at end,   -- a new route needs a new test
         route = p_route, live_status = p_live, api_status = p_api, expected_every_days = p_every,
         fallback = coalesce(nullif(btrim(p_fallback), ''), fallback),
         api_approved_by = case when p_route = 'file' then null else coalesce(api_approved_by, auth.uid()) end,
         api_approved_at = case when p_route = 'file' then null else coalesce(api_approved_at, now()) end, updated_at = now()
   where program_id = p_program_id;
end $$;

-- ---------------------------------------------------------------------------
-- Activity: a silent feed first, then merchants against season and group (C3)
-- ---------------------------------------------------------------------------
create or replace function public.activity_review(p_period date default null)
returns table (kind text, processor_id uuid, processor text, merchant_id uuid, mid text, dba_name text, period date,
               volume numeric, baseline numeric, change_pct numeric, note text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare v_period date;
begin
  if not (public.is_staff() or public.is_backend()) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  v_period := date_trunc('month', coalesce(p_period, (select max(l.period) from public.residual_lines l where not l.voided)))::date;
  return query
  with act as (
    select m.id, m.mid, m.dba_name, m.processor_id, p.name pname,
           (select sum(l.volume) from public.residual_lines l where l.merchant_id = m.id and l.period = v_period and not l.voided) vol,
           exists (select 1 from public.residual_lines l where l.merchant_id = m.id and l.period = v_period and not l.voided and coalesce(l.volume, 1) <> 0) active_now,
           (select avg(s.v) from (select sum(l.volume) v from public.residual_lines l where l.merchant_id = m.id and not l.voided
                                     and l.period between v_period - interval '3 months' and v_period - interval '1 day' group by l.period) s) recent,
           (select sum(l.volume) from public.residual_lines l where l.merchant_id = m.id and not l.voided and l.period = (v_period - interval '1 year')::date) last_year
      from public.merchants m join public.processors p on p.id = m.processor_id
     where m.status = 'active' and m.merged_into is null and (m.opened_on is null or m.opened_on < v_period)
       and (public.is_private_owner() or public.is_backend() or public.merchant_is_public(m.id))
  ), grp as (
    select a.processor_id, a.pname, count(*) n, count(*) filter (where not a.active_now) silent,
           sum(a.vol) filter (where a.recent > 0) / nullif(sum(a.recent) filter (where a.recent > 0 and a.active_now), 0) ratio
      from act a group by 1, 2
  )
  select 'feed_incident', g.processor_id, g.pname, null::uuid, null::text, null::text, v_period, null::numeric, null::numeric, null::numeric,
         format('%s of %s accounts show no activity. Check the feed before contacting merchants.', g.silent, g.n)
    from grp g where g.n >= 3 and g.silent >= g.n * 0.6
  union all
  select case when not a.active_now then 'inactive' else 'declining' end, a.processor_id, a.pname, a.id, a.mid, a.dba_name, v_period,
         a.vol, round(b.base, 2), round((coalesce(a.vol, 0) / nullif(b.base, 0) - 1) * 100, 1),
         case when not a.active_now then 'No activity this month' when a.last_year is not null then 'Below the same month last year, after the group trend'
              else 'Below its recent average, after the group trend' end
    from act a join grp g on g.processor_id = a.processor_id
    cross join lateral (select coalesce(a.last_year, a.recent) * coalesce(least(g.ratio, 1), 1) base) b
   where not (g.n >= 3 and g.silent >= g.n * 0.6)
     and (not a.active_now or (b.base > 0 and coalesce(a.vol, 0) < b.base * 0.6));
end $$;

-- ---------------------------------------------------------------------------
-- The monitor: safe to run as often as you like; alerts are raised once and
-- clear by themselves when the cause is gone.
-- ---------------------------------------------------------------------------
create or replace function public.run_monitors()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r record; v_keys text[] := '{}'; k text; v_new int := 0; v_set public.ops_settings; v_aud text; v_escalated int := 0; v_reassigned int := 0;
begin
  if not (public.is_backend() or public.is_owner()) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtext('mb-monitors'));
  select * into v_set from public.ops_settings where id;

  for r in select * from public.staff_absences where applied_at is null and current_date between starts_on and ends_on loop
    perform public.reassign_work(r.profile_id, r.backup_to, 'Absence cover ' || r.starts_on || ' to ' || r.ends_on);
    update public.staff_absences set applied_at = now() where id = r.id;
    v_reassigned := v_reassigned + 1;
  end loop;

  -- Overdue cases: one escalation, to the backup and the owner.
  for r in select c.* from public.cases c where c.status in ('open', 'waiting') and c.due_at < now() loop
    k := 'case-overdue:' || r.id; v_keys := v_keys || k;
    v_aud := case when r.private then 'private' else 'owner' end;
    if r.escalated_at is null then
      update public.cases set escalated_at = now(), priority = case when priority in ('low', 'normal') then 'high' else priority end where id = r.id;
      insert into public.case_events (case_id, kind, body) values (r.id, 'escalation', 'Deadline missed: escalated to the owner and the backup');
      v_escalated := v_escalated + 1;
    end if;
    if public.raise_alert(k, 'case_overdue', 'warning', v_aud, null, r.ref || ' missed its deadline', r.subject, '/cases/' || r.id) then v_new := v_new + 1; end if;
    if r.backup_to is not null and not r.private then
      k := k || ':backup'; v_keys := v_keys || k;
      perform public.raise_alert(k, 'case_overdue', 'warning', 'user', r.backup_to, r.ref || ' is overdue and you are the backup', r.subject, '/cases/' || r.id);
    end if;
  end loop;

  for r in select * from public.tasks where status = 'open' and due_on < current_date and assigned_to is not null loop
    k := 'task-overdue:' || r.id; v_keys := v_keys || k;
    if public.raise_alert(k, 'task_overdue', 'warning', 'user', r.assigned_to, 'Overdue task: ' || r.title, 'Due ' || r.due_on, '/my-day') then v_new := v_new + 1; end if;
  end loop;

  for r in select * from public.meetings where status = 'scheduled' and ends_at < now() - interval '15 minutes' loop
    k := 'meeting-missed:' || r.id; v_keys := v_keys || k;
    if public.raise_alert(k, 'meeting_missed', 'warning', 'user', r.owner_id, 'Was this meeting held? ' || r.title, 'Mark it as held, missed or cancelled.', '/my-day') then v_new := v_new + 1; end if;
  end loop;
  for r in select * from public.meetings where status = 'held' and coalesce(btrim(outcome), '') = '' loop
    k := 'meeting-outcome:' || r.id; v_keys := v_keys || k;
    if public.raise_alert(k, 'meeting_outcome', 'info', 'user', r.owner_id, 'Outcome not recorded: ' || r.title, 'Add what was agreed.', '/my-day') then v_new := v_new + 1; end if;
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
  for r in select d.* from public.vault_documents d where d.expires_on is not null and d.purged_at is null and d.status <> 'rejected' and d.expires_on <= current_date + 30 loop
    k := 'document:' || r.id; v_keys := v_keys || k;
    if public.raise_alert(k, 'document_expiring', 'warning', case when r.private then 'private' else 'owner' end, null,
         'Document ' || r.ref || case when r.expires_on < current_date then ' expired ' else ' expires ' end || r.expires_on, 'Ask for a current copy.', '/vault') then v_new := v_new + 1; end if;
  end loop;

  if v_set.backup_expected and not exists (select 1 from public.job_heartbeats where job = 'backup' and last_ok_at > now() - interval '26 hours') then
    k := 'backup'; v_keys := v_keys || k;
    if public.raise_alert(k, 'backup_missed', 'critical', 'owner', null, 'Nightly backup missed',
         'No successful off-site backup in the last 26 hours. Run scripts/backup/backup.sh by hand and check the job.', '/overview') then v_new := v_new + 1; end if;
  end if;

  update public.alerts set resolved_at = now()
   where resolved_at is null and dedupe_key <> all (v_keys)
     and kind in ('case_overdue', 'task_overdue', 'meeting_missed', 'meeting_outcome', 'mailbox_down', 'feed_stale', 'renewal',
                  'merchant_inactive', 'feed_incident', 'backup_missed', 'document_expiring');

  insert into public.job_heartbeats (job, last_ok_at, last_run_at) values ('monitors', now(), now())
  on conflict (job) do update set last_ok_at = now(), last_run_at = now(), last_error = null;
  return jsonb_build_object('new_alerts', v_new, 'open_conditions', cardinality(v_keys), 'escalated', v_escalated, 'absences_applied', v_reassigned);
end $$;

-- Morning agenda / end-of-day summary, once per person per day, in their time zone.
create or replace function public.queue_digests(p_now timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare r record; v_kind text; v_date date; v_body text; v_n int := 0; v_hits int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  for r in select p.id, p.email, d.*, extract(hour from p_now at time zone d.timezone)::int hr
             from public.reminder_prefs d join public.profiles p on p.id = d.profile_id
            where p.active and p.role in ('owner', 'staff') loop
    v_date := (p_now at time zone r.timezone)::date;
    foreach v_kind in array array['morning', 'evening'] loop
      continue when v_kind = 'morning' and not (r.morning_agenda and r.hr = r.morning_hour);
      continue when v_kind = 'evening' and not (r.end_of_day and r.hr = r.evening_hour);
      insert into public.digest_log (profile_id, kind, for_date) values (r.id, v_kind, v_date) on conflict do nothing;
      get diagnostics v_hits = row_count;
      continue when v_hits = 0;
      -- Private items stay in the CRM: only their number is mentioned.
      if v_kind = 'morning' then
        select concat_ws(E'\n', 'Your agenda for ' || to_char(v_date, 'Mon DD'), '',
          'Meetings:', coalesce((select string_agg('- ' || to_char(m.starts_at at time zone r.timezone, 'HH24:MI') || ' ' || m.title, E'\n' order by m.starts_at)
             from public.meetings m where m.owner_id = r.id and m.status = 'scheduled' and (m.starts_at at time zone r.timezone)::date = v_date and public.merchant_is_public(m.merchant_id)), '- none'), '',
          'Tasks due:', coalesce((select string_agg('- ' || t.title || ' (' || t.due_on || ')', E'\n' order by t.due_on)
             from public.tasks t where t.assigned_to = r.id and t.status = 'open' and t.due_on <= v_date + r.days_ahead and not t.sanitized and public.merchant_is_public(t.merchant_id)), '- none'), '',
          'Open cases: ' || (select count(*) from public.cases c where c.assigned_to = r.id and c.status in ('open', 'waiting'))) into v_body;
      else
        select concat_ws(E'\n', 'Your day, ' || to_char(v_date, 'Mon DD'), '',
          'Tasks completed: ' || (select count(*) from public.tasks t where t.completed_by = r.id and (t.completed_at at time zone r.timezone)::date = v_date),
          'Meetings held: ' || (select count(*) from public.meetings m where m.owner_id = r.id and m.status = 'held' and (m.starts_at at time zone r.timezone)::date = v_date),
          'Still open and due: ' || (select count(*) from public.tasks t where t.assigned_to = r.id and t.status = 'open' and t.due_on <= v_date),
          'Outcomes to record: ' || (select count(*) from public.meetings m where m.owner_id = r.id and m.starts_at < p_now and (m.status = 'scheduled' or (m.status = 'held' and coalesce(btrim(m.outcome), '') = '')))) into v_body;
      end if;
      insert into public.outbox_messages (to_email, subject, body, kind)
      values (r.email, case v_kind when 'morning' then 'Your agenda for today' else 'Your day in Merchant Bloom' end, v_body, 'digest');
      v_n := v_n + 1;
    end loop;
  end loop;
  return v_n;
end $$;

-- ---------------------------------------------------------------------------
-- Layouts per program (18 programs, one layout each)
-- ---------------------------------------------------------------------------
drop index if exists public.import_layouts_one_active;
create unique index if not exists import_layouts_one_active on public.import_layouts (processor_id, coalesce(program_id, '00000000-0000-0000-0000-000000000000'::uuid)) where active;
drop function if exists public.approve_layout(uuid, text[], jsonb, text, text);
CREATE OR REPLACE FUNCTION public.approve_layout(p_processor_id uuid, p_headers text[], p_mapping jsonb, p_amount_unit text, p_note text, p_program_id uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_version int;
  v_headers text[];
begin
  if not public.is_owner() or not (public.is_private_owner() or public.processor_is_open(p_processor_id)) then
    raise exception 'Only the owner can approve a file layout.' using errcode = '42501';
  end if;
  if p_program_id is not null and not exists (select 1 from public.programs where id = p_program_id and processor_id = p_processor_id) then
    raise exception 'Unknown program for this processor.' using errcode = 'P0001';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Record why the new layout is correct.' using errcode = 'P0001';
  end if;
  select array_agg(h order by h) into v_headers from (select distinct lower(btrim(x)) h from unnest(p_headers) x) s;
  select coalesce(max(version), 0) + 1 into v_version from public.import_layouts where processor_id = p_processor_id;
  update public.import_layouts set active = false where processor_id = p_processor_id and program_id is not distinct from p_program_id and active;
  insert into public.import_layouts (processor_id, program_id, version, headers, mapping, amount_unit, created_by, note)
  values (p_processor_id, p_program_id, v_version, v_headers, coalesce(p_mapping, '{}'::jsonb), coalesce(p_amount_unit, 'dollars'),
          auth.uid(), btrim(p_note));
  update public.statement_exceptions set status = 'resolved', resolution = 'layout_approved', note = btrim(p_note),
         resolved_by = auth.uid(), resolved_at = now()
   where processor_id = p_processor_id and kind = 'layout_change' and status = 'open'
     and details -> 'headers' = to_jsonb(v_headers)
     and nullif(details ->> 'program_id', '')::uuid is not distinct from p_program_id;
  return v_version;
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
    source_id text, merchant_id uuid, match_count int, bucket text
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
      coalesce(case when v_mcount = 1 then v_merchant::text end, 'mid:' || v_mid) || '|' || v_type);
  end loop;

  -- 2) Rows with a stable source ID: matched by ID, never by amount or order.
  for r in select * from pg_temp.mb_rows where source_id is not null order by row_no loop
    select l.id, l.mid, l.original_amount into v_line
      from public.residual_lines l
     where l.processor_id = v_proc.id and l.period = v_period and l.source_line_id = r.source_id and not l.voided;
    if not found then
      perform public.post_statement_line(v_import, r.merchant_id, r.mid, r.dba, r.line_type, r.amount, r.volume, r.txns,
                                         r.source_id, r.row_no,
                                         case when r.match_count > 1 then 'ambiguous_account' else 'unknown_account' end);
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
                                           case when b.match_count > 1 then 'ambiguous_account' else 'unknown_account' end);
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

-- ---------------------------------------------------------------------------
-- RLS, audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['ops_settings', 'alerts', 'outbox_messages', 'job_heartbeats', 'cases', 'case_events', 'staff_absences', 'meetings',
                           'reminder_prefs', 'digest_log', 'agreements', 'mailbox_accounts', 'mailbox_messages', 'ai_drafts', 'connection_routes'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  foreach t in array array['ops_settings', 'cases', 'staff_absences', 'meetings', 'agreements', 'mailbox_accounts', 'ai_drafts', 'connection_routes'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function public.write_audit()', t);
  end loop;
end $$;

create policy ops_settings_select on public.ops_settings for select to authenticated using (public.is_staff());
create policy ops_settings_update on public.ops_settings for update to authenticated using (public.is_owner()) with check (public.is_owner());
grant select, update on public.ops_settings to authenticated;

create policy alerts_select on public.alerts for select to authenticated using (
  (audience = 'user' and profile_id = (select auth.uid())) or (audience = 'staff' and public.is_staff())
  or (audience = 'owner' and public.is_owner()) or (audience = 'private' and public.is_private_owner()));
grant select on public.alerts to authenticated;

create policy outbox_select on public.outbox_messages for select to authenticated using (public.is_owner() and not secret);
grant select on public.outbox_messages to authenticated;
create policy heartbeats_select on public.job_heartbeats for select to authenticated using (public.is_staff());
grant select on public.job_heartbeats to authenticated;

create policy cases_select on public.cases for select to authenticated using (public.item_visible(private, merchant_id));
create policy cases_insert on public.cases for insert to authenticated with check (public.item_visible(private, merchant_id));
create policy cases_update on public.cases for update to authenticated using (public.item_visible(private, merchant_id)) with check (public.item_visible(private, merchant_id));
grant select, insert, update on public.cases to authenticated;
grant usage on sequence public.case_number_seq to authenticated, service_role;
create policy case_events_select on public.case_events for select to authenticated using (public.case_visible(case_id));
grant select on public.case_events to authenticated;

create policy absences_select on public.staff_absences for select to authenticated using (public.is_staff());
create policy absences_owner on public.staff_absences for insert to authenticated with check (public.is_owner());
grant select, insert on public.staff_absences to authenticated;

create policy meetings_all on public.meetings for all to authenticated
  using (public.item_visible(false, merchant_id) and (lead_id is null or public.is_private_owner() or public.lead_is_public(lead_id)))
  with check (public.item_visible(false, merchant_id) and (lead_id is null or public.is_private_owner() or public.lead_is_public(lead_id)));
grant select, insert, update on public.meetings to authenticated;

create policy reminder_prefs_own on public.reminder_prefs for all to authenticated
  using (profile_id = (select auth.uid()) and public.is_staff()) with check (profile_id = (select auth.uid()) and public.is_staff());
grant select, insert, update on public.reminder_prefs to authenticated;

create policy agreements_select on public.agreements for select to authenticated using (
  public.is_private_owner() or (public.is_staff() and public.merchant_is_public(merchant_id) and (processor_id is null or public.processor_is_open(processor_id))));
create policy agreements_owner_insert on public.agreements for insert to authenticated with check (
  public.is_private_owner() or (public.is_owner() and public.merchant_is_public(merchant_id) and (processor_id is null or public.processor_is_open(processor_id))));
create policy agreements_owner_update on public.agreements for update to authenticated using (
  public.is_private_owner() or (public.is_owner() and public.merchant_is_public(merchant_id) and (processor_id is null or public.processor_is_open(processor_id))));
grant select, insert, update on public.agreements to authenticated;

create policy mailbox_accounts_select on public.mailbox_accounts for select to authenticated using (public.is_staff());
create policy mailbox_accounts_owner_insert on public.mailbox_accounts for insert to authenticated with check (public.is_owner());
create policy mailbox_accounts_owner_update on public.mailbox_accounts for update to authenticated using (public.is_owner()) with check (public.is_owner());
grant select, insert, update on public.mailbox_accounts to authenticated;
create policy mailbox_messages_select on public.mailbox_messages for select to authenticated using (public.item_visible(private, merchant_id));
grant select on public.mailbox_messages to authenticated;

create policy ai_drafts_select on public.ai_drafts for select to authenticated using (public.case_visible(case_id));
create policy ai_drafts_insert on public.ai_drafts for insert to authenticated with check (public.case_visible(case_id) and status = 'draft' and created_by = (select auth.uid()));
grant select, insert on public.ai_drafts to authenticated;

create policy connection_routes_select on public.connection_routes for select to authenticated using (public.is_private_owner() or (public.is_staff() and public.program_is_public(program_id)));
grant select on public.connection_routes to authenticated;

revoke execute on function public.raise_alert(text, text, text, text, uuid, text, text, text), public.stamp_case(), public.log_case_event(),
  public.next_recurring_task(), public.program_default_route(), public.person_name(uuid),
  public.record_heartbeat(text, boolean, text, jsonb), public.ingest_mail(uuid, jsonb, text), public.mailbox_poll_failed(uuid, text),
  public.queue_digests(timestamptz) from public, anon, authenticated;
grant execute on function public.record_heartbeat(text, boolean, text, jsonb), public.ingest_mail(uuid, jsonb, text),
  public.mailbox_poll_failed(uuid, text), public.queue_digests(timestamptz) to service_role;
do $$
declare f text;
begin
  foreach f in array array['item_visible(boolean, uuid)', 'mark_alert_read(bigint)', 'case_visible(uuid)', 'add_case_note(uuid, text)',
    'reassign_work(uuid, uuid, text)', 'confirm_case_identity(uuid, uuid, text)', 'case_facts(uuid)', 'decide_draft(bigint, boolean, text)',
    'connection_health()', 'switch_blockers()', 'mark_route_tested(uuid, text)', 'set_connection_route(uuid, text, text, text, int, text)',
    'activity_review(date)', 'run_monitors()', 'approve_layout(uuid, text[], jsonb, text, text, uuid)', 'import_statement(text, text, text, date, jsonb, jsonb)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
