-- Two-way calendar sync with Google Calendar or Microsoft 365 [V04, V25]. Each person connects their own account.
-- The CRM keeps its own calendar in that account and reads only that one. The CRM schedule always wins: a moved or deleted event is a question for the person, never a change.

create table public.calendar_connections (
  id uuid primary key default gen_random_uuid(), profile_id uuid not null references public.profiles(id) on delete cascade,
  provider text not null check (provider in ('google', 'microsoft')), account_key text not null, account_email text,
  status text not null default 'connected' check (status in ('connected', 'reconnect', 'disconnected')),
  calendar_ref text, cursor text, window_end timestamptz, full_since timestamptz, full_read boolean not null default false,
  last_sync_at timestamptz, last_error text, fails int not null default 0, next_run_at timestamptz not null default now(), lease_until timestamptz,
  created_at timestamptz not null default now(),
  -- The same account connected again continues where it stopped, so nothing is written twice.
  unique (profile_id, provider, account_key)
);
create unique index calendar_connections_one on public.calendar_connections (profile_id) where status <> 'disconnected';
-- Encrypted on the server. No browser role can read this table.
create table public.calendar_tokens (connection_id uuid primary key references public.calendar_connections(id) on delete cascade, blob jsonb not null, updated_at timestamptz not null default now());
create table public.calendar_oauth (
  state_hash text primary key, profile_id uuid not null references public.profiles(id) on delete cascade, session_hash text not null, provider text not null, verifier jsonb not null,
  expires_at timestamptz not null default now() + interval '10 minutes'
);
-- One row for each meeting or task that has an event. sent_* is what the event last got from us, remote_* is where the person moved it to.
create table public.calendar_sync_items (
  id bigint generated always as identity primary key, connection_id uuid not null references public.calendar_connections(id) on delete cascade,
  kind text not null check (kind in ('meeting', 'task')), record_id uuid not null, gen int not null default 1, attempted_at timestamptz,
  event_id text, old_event_id text, etag text, import_key text, seen_at timestamptz not null default now(),
  sent_text text, sent_start timestamptz, sent_end timestamptz, sent_all_day boolean,
  tries int not null default 0, fail_hash text, last_error text,
  conflict text check (conflict in ('moved', 'deleted')), conflict_at timestamptz, remote_start timestamptz, remote_end timestamptz, remote_all_day boolean,
  unique (connection_id, kind, record_id)
);
create index calendar_sync_items_event on public.calendar_sync_items (connection_id, event_id);
create index calendar_sync_items_import on public.calendar_sync_items (import_key) where import_key is not null;

alter table public.calendar_connections enable row level security;
alter table public.calendar_tokens enable row level security;
alter table public.calendar_oauth enable row level security;
alter table public.calendar_sync_items enable row level security;
revoke all on public.calendar_connections, public.calendar_tokens, public.calendar_oauth, public.calendar_sync_items from public, anon, authenticated;
grant all on public.calendar_connections, public.calendar_tokens, public.calendar_oauth, public.calendar_sync_items to service_role;
grant select (id, profile_id, provider, account_email, status, last_sync_at, last_error) on public.calendar_connections to authenticated;
create policy calendar_connections_own on public.calendar_connections for select to authenticated using (profile_id = (select auth.uid()) and (select public.my_role()) in ('owner', 'staff'));

-- ---------------------------------------------------------------- who, and what belongs in their calendar
create or replace function public.cal_eligible(p_profile uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p where p.id = p_profile and p.active and (p.role = 'owner' or (p.role = 'staff' and exists (
    select 1 from public.module_grants g where g.profile_id = p.id and g.revoked_at is null and (g.expires_at is null or g.expires_at > now())))))
$$;
-- Anything about a private record leaves here as "Meeting" or "Task", without a place or a link, also for its owner.
create or replace function public.cal_want(p_profile uuid) returns table (kind text, record_id uuid, title text, location text, href text, starts timestamptz, ends timestamptz, all_day boolean, tz text, text_hash text)
language sql stable security definer set search_path = public as $$
  select w.kind, w.id, w.title, w.location, w.href, w.starts, w.ends, w.all_day, w.tz, md5(jsonb_build_array(w.title, w.location, w.href)::text) from (
    select 'meeting' kind, m.id, case when p.pub then m.title else 'Meeting' end title, case when p.pub then m.location end location, case when p.pub then '/meetings?id=' || m.id end href,
           m.starts_at starts, m.ends_at ends, false all_day, 'America/New_York' tz
      from public.meetings m, lateral (select public.record_is_public('/meetings?id=' || m.id) pub) p
     where m.owner_id = p_profile and m.status <> 'cancelled' and m.external_id is null
       and (m.ends_at > now() - interval '30 days' or exists (select 1 from public.calendar_sync_items i where i.record_id = m.id))
    union all
    select 'task', t.id, case when p.pub then 'Task: ' || t.title else 'Task' end, null, case when p.pub then '/tasks/' || t.id end,
           coalesce(t.due_at - interval '30 minutes', t.due_on::timestamp at time zone 'UTC'), coalesce(t.due_at, (t.due_on + 1)::timestamp at time zone 'UTC'), t.due_at is null, t.due_tz
      from public.tasks t, lateral (select public.record_is_public('/tasks/' || t.id) pub) p
     where t.assigned_to = p_profile and t.status = 'open' and (t.due_on is not null or t.due_at is not null)) w
$$;

-- The same list in a scratch table, worked out once for each call.
create or replace function public.cal_load(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  create temp table if not exists cal_w (kind text, record_id uuid, title text, location text, href text, starts timestamptz, ends timestamptz, all_day boolean, tz text, text_hash text) on commit drop;
  truncate cal_w;
  insert into cal_w select w.* from public.calendar_connections c, lateral public.cal_want(c.profile_id) w where c.id = p_id;
end $$;

-- ---------------------------------------------------------------- connecting and disconnecting
create or replace function public.cal_oauth_start(p_profile uuid, p_session text, p_state text, p_provider text, p_verifier jsonb) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.cal_eligible(p_profile) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  delete from public.calendar_oauth where profile_id = p_profile or expires_at < now();
  insert into public.calendar_oauth (state_hash, profile_id, session_hash, provider, verifier) values (p_state, p_profile, p_session, p_provider, p_verifier);
end $$;
-- Works once, for ten minutes, and only in the session that started it.
create or replace function public.cal_oauth_take(p_profile uuid, p_session text, p_state text) returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.calendar_oauth;
begin
  delete from public.calendar_oauth where state_hash = p_state returning * into v;
  if v.state_hash is null or v.profile_id <> p_profile or v.session_hash <> p_session or v.expires_at < now() then return null; end if;
  return jsonb_build_object('provider', v.provider, 'verifier', v.verifier);
end $$;
create or replace function public.cal_stop(p_profile uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
    select auth.uid(), (select email from public.profiles where id = auth.uid()), 'calendar_disconnected', 'calendar_connections', id::text, jsonb_build_object('provider', provider, 'profile_id', profile_id)
      from public.calendar_connections where profile_id = p_profile and status <> 'disconnected';
  delete from public.calendar_tokens t using public.calendar_connections c where c.id = t.connection_id and c.profile_id = p_profile;
  update public.calendar_connections set status = 'disconnected', last_error = null, fails = 0 where profile_id = p_profile and status <> 'disconnected';
  delete from public.calendar_oauth where profile_id = p_profile;
  update public.alerts set resolved_at = now() where kind = 'calendar_access' and profile_id = p_profile and resolved_at is null;
end $$;
create or replace function public.cal_connect(p_profile uuid, p_provider text, p_account text, p_email text, p_blob jsonb) returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  perform 1 from public.profiles where id = p_profile for update;
  if not public.cal_eligible(p_profile) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.cal_stop(p_profile);
  insert into public.calendar_connections (profile_id, provider, account_key, account_email) values (p_profile, p_provider, p_account, p_email)
  on conflict (profile_id, provider, account_key) do update set status = 'connected', account_email = excluded.account_email, last_error = null, fails = 0, next_run_at = now() returning id into v;
  insert into public.calendar_tokens (connection_id, blob) values (v, p_blob);
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
    select p_profile, email, 'calendar_connected', 'calendar_connections', v::text, jsonb_build_object('provider', p_provider, 'profile_id', p_profile) from public.profiles where id = p_profile;
  -- What was refused before gets a new chance.
  update public.calendar_sync_items set tries = 0, fail_hash = null, last_error = null where connection_id = v;
  return v;
end $$;
create or replace function public.disconnect_calendar() returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.cal_stop(auth.uid());
end $$;
-- Offboarding, a switched-off login or another role ends the sync and deletes the token, whichever way it happens.
create or replace function public.stop_calendar_of_leaver() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not new.active or new.role is null or new.role not in ('owner', 'staff') then perform public.cal_stop(new.id); end if;
  return null;
end $$;
create trigger stop_calendar_of_leaver after update of active, role on public.profiles for each row execute function public.stop_calendar_of_leaver();

-- ---------------------------------------------------------------- one run for one person
create or replace function public.cal_claim(p_profile uuid default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare v public.calendar_connections;
begin
  -- "Sync now" may come before the next turn, but not into a pause the calendar service asked for.
  select * into v from public.calendar_connections c where c.status = 'connected' and (c.lease_until is null or c.lease_until < now()) and public.cal_eligible(c.profile_id)
     and (c.next_run_at <= now() or (p_profile is not null and c.fails = 0)) and (p_profile is null or c.profile_id = p_profile) and exists (select 1 from public.calendar_tokens t where t.connection_id = c.id)
   order by c.next_run_at limit 1 for update skip locked;
  if v.id is null then return null; end if;
  update public.calendar_connections set lease_until = now() + interval '2 minutes' where id = v.id;
  return jsonb_build_object('id', v.id, 'profile_id', v.profile_id, 'provider', v.provider, 'calendar_ref', v.calendar_ref, 'cursor', v.cursor, 'window_end', v.window_end,
    'blob', (select blob from public.calendar_tokens where connection_id = v.id));
end $$;
create or replace function public.cal_token(p_id uuid, p_blob jsonb) returns void language sql security definer set search_path = public as $$
  update public.calendar_tokens set blob = p_blob, updated_at = now() where connection_id = p_id
$$;
create or replace function public.cal_calendar(p_id uuid, p_ref text) returns void language sql security definer set search_path = public as $$
  update public.calendar_connections set calendar_ref = p_ref where id = p_id
$$;

-- What the calendar reports. Our own writes come back too and are recognised by their version.
create or replace function public.cal_incoming(p_id uuid, p_events jsonb, p_cursor text default null, p_first boolean default false, p_more boolean default false, p_window timestamptz default null) returns void language plpgsql security definer set search_path = public as $$
declare e record; i public.calendar_sync_items; w record; v_new text;
begin
  perform public.cal_load(p_id);
  if p_first then update public.calendar_connections set full_since = now(), full_read = false, window_end = p_window where id = p_id; end if;
  for e in select * from jsonb_to_recordset(p_events) x(event_id text, etag text, deleted boolean, starts timestamptz, ends timestamptz, all_day boolean) loop
    select * into i from public.calendar_sync_items where connection_id = p_id and event_id = e.event_id for update;
    continue when not found;   -- not an event of ours: nothing about it is kept
    select * into w from cal_w x where x.kind = i.kind and x.record_id = i.record_id;
    if w.kind is null then
      if e.deleted then delete from public.calendar_sync_items where id = i.id; else update public.calendar_sync_items set etag = e.etag, seen_at = clock_timestamp() where id = i.id; end if;
      continue;
    end if;
    v_new := null;
    if e.deleted then
      if i.conflict is distinct from 'deleted' then v_new := 'deleted'; end if;
      update public.calendar_sync_items set seen_at = clock_timestamp(), conflict = 'deleted', conflict_at = case when v_new is null then conflict_at else now() end, remote_start = null, remote_end = null, remote_all_day = null where id = i.id;
    elsif e.etag is not distinct from i.etag and i.conflict is distinct from 'deleted' then
      update public.calendar_sync_items set seen_at = clock_timestamp() where id = i.id;
    elsif (e.starts, e.ends, e.all_day) is not distinct from (w.starts, w.ends, w.all_day) or (e.starts, e.ends, e.all_day) is not distinct from (i.sent_start, i.sent_end, i.sent_all_day) then
      -- The event shows our time (again), or something else about it changed.
      update public.calendar_sync_items set seen_at = clock_timestamp(), etag = e.etag, conflict = null, conflict_at = null, remote_start = null, remote_end = null, remote_all_day = null, sent_start = e.starts, sent_end = e.ends, sent_all_day = e.all_day where id = i.id;
    elsif (e.starts, e.ends, e.all_day) is not distinct from (i.remote_start, i.remote_end, i.remote_all_day) then
      update public.calendar_sync_items set seen_at = clock_timestamp(), etag = e.etag where id = i.id;   -- the same move, reported before
    else
      if i.conflict is null then v_new := 'moved'; end if;
      update public.calendar_sync_items set seen_at = clock_timestamp(), etag = e.etag, conflict = 'moved', conflict_at = coalesce(case when conflict = 'moved' then conflict_at end, now()), remote_start = e.starts, remote_end = e.ends, remote_all_day = e.all_day where id = i.id;
    end if;
    if v_new is not null and i.kind = 'task' then
      insert into public.task_events (task_id, event, note) values (i.record_id, 'calendar_' || v_new, 'In the calendar of the person assigned. The deadline stays as it is.');
    end if;
  end loop;
  if p_cursor is not null then update public.calendar_connections set cursor = p_cursor, full_read = full_read or not p_more where id = p_id; end if;
end $$;
-- After reading everything again: events of ours that did not come by. Each one is looked up before it counts as deleted.
create or replace function public.cal_missing(p_id uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb; c public.calendar_connections;
begin
  select * into c from public.calendar_connections where id = p_id;
  if c.full_since is null or not c.full_read then return '[]'; end if;
  select coalesce(jsonb_agg(x.event_id), '[]') into v from (select event_id from public.calendar_sync_items where connection_id = p_id and event_id is not null and conflict is distinct from 'deleted' and seen_at < c.full_since order by seen_at limit 20) x;
  if v = '[]' then update public.calendar_connections set full_since = null where id = p_id; end if;
  return v;
end $$;

-- The next changes to write, a few at a time: first what must go, then what changed, then what is new.
create or replace function public.cal_plan(p_id uuid, p_limit int default 20) returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.calendar_connections; v jsonb;
begin
  select * into c from public.calendar_connections where id = p_id and status = 'connected';
  if c.id is null or not public.cal_eligible(c.profile_id) then return '[]'; end if;
  perform public.cal_load(p_id);
  -- The CRM now has the time the person chose, so there is nothing left to ask.
  update public.calendar_sync_items i set conflict = null, conflict_at = null, sent_start = remote_start, sent_end = remote_end, sent_all_day = remote_all_day, remote_start = null, remote_end = null, remote_all_day = null
    from cal_w w where i.connection_id = p_id and w.kind = i.kind and w.record_id = i.record_id and i.conflict = 'moved' and (i.remote_start, i.remote_end, i.remote_all_day) is not distinct from (w.starts, w.ends, w.all_day);
  delete from public.calendar_sync_items i where i.connection_id = p_id and not exists (select 1 from cal_w w where w.kind = i.kind and w.record_id = i.record_id)
     and (i.conflict = 'deleted' or (i.event_id is null and i.attempted_at is null and i.old_event_id is null));
  insert into public.calendar_sync_items (connection_id, kind, record_id)
    select p_id, w.kind, w.record_id from cal_w w where w.ends > now() - interval '1 day' and w.starts < now() + interval '180 days' on conflict do nothing;
  with todo as (
    select i.*, w.title, w.location, w.href, w.starts, w.ends, w.all_day, w.tz, w.text_hash, i.conflict is null times,
           case when w.kind is null then 'delete' when i.event_id is null then 'create' else 'update' end op,
           case when w.kind is null then 'delete' else md5(jsonb_build_array(w.text_hash, w.starts, w.ends, w.all_day)::text) end hash
      from public.calendar_sync_items i left join cal_w w on w.kind = i.kind and w.record_id = i.record_id where i.connection_id = p_id),
  pick as (
    select * from todo t where (t.op <> 'update' or (t.conflict is distinct from 'deleted' and (t.sent_text is distinct from t.text_hash or (t.conflict is null and (t.sent_start, t.sent_end, t.sent_all_day) is distinct from (t.starts, t.ends, t.all_day)))))
       and not (t.tries >= 2 and t.fail_hash is not distinct from t.hash)
     order by array_position(array['delete', 'update', 'create'], t.op), t.starts, t.id limit p_limit),
  mark as (update public.calendar_sync_items i set attempted_at = now() from pick p where p.id = i.id and p.op = 'create' returning i.id)
  select coalesce(jsonb_agg(jsonb_build_object('item', p.id, 'op', p.op, 'marker', 'mbcrm' || encode(sha256(convert_to(concat_ws('|', p.connection_id, p.kind, p.record_id, p.gen), 'UTF8')), 'hex'),
    'event_id', p.event_id, 'old_event_id', p.old_event_id, 'etag', p.etag, 'tried', p.attempted_at is not null, 'kind', p.kind, 'title', p.title, 'location', p.location, 'href', p.href,
    'starts', p.starts, 'ends', p.ends, 'all_day', p.all_day, 'tz', p.tz, 'text_hash', p.text_hash, 'times', p.times, 'hash', p.hash)
    order by array_position(array['delete', 'update', 'create'], p.op), p.starts, p.id), '[]') into v from pick p;
  return v;
end $$;
-- Without p_text the event was found again after an unclear answer: its words are written once more.
create or replace function public.cal_saved(p_item bigint, p_event text, p_etag text, p_import text, p_text text, p_starts timestamptz, p_ends timestamptz, p_all_day boolean, p_times boolean default true) returns void language plpgsql security definer set search_path = public as $$
begin
  update public.calendar_sync_items set event_id = p_event, old_event_id = null, etag = p_etag, import_key = coalesce(p_import, import_key), sent_text = p_text, seen_at = clock_timestamp(), tries = 0, fail_hash = null, last_error = null,
         sent_start = case when p_times then p_starts else sent_start end, sent_end = case when p_times then p_ends else sent_end end, sent_all_day = case when p_times then p_all_day else sent_all_day end,
         remote_start = case when not p_times then remote_start end, remote_end = case when not p_times then remote_end end, remote_all_day = case when not p_times then remote_all_day end
   where id = p_item;
  -- The person also reads this calendar by address and got our own event back as a meeting.
  delete from public.meetings m using public.calendar_sync_items i, public.calendar_connections c
   where i.id = p_item and c.id = i.connection_id and m.external_id = i.import_key and m.owner_id = c.profile_id and m.status = 'scheduled' and m.outcome is null and m.merchant_id is null and m.lead_id is null;
end $$;
create or replace function public.cal_removed(p_item bigint) returns void language sql security definer set search_path = public as $$ delete from public.calendar_sync_items where id = p_item $$;
create or replace function public.cal_failed(p_item bigint, p_hash text, p_error text) returns void language sql security definer set search_path = public as $$
  update public.calendar_sync_items set tries = case when fail_hash is not distinct from p_hash then tries + 1 else 1 end, fail_hash = p_hash, last_error = left(p_error, 300) where id = p_item
$$;
create or replace function public.cal_finish(p_id uuid, p_result text, p_error text default null, p_wait int default 0) returns void language plpgsql security definer set search_path = public as $$
declare c public.calendar_connections; v_name text;
begin
  select * into c from public.calendar_connections where id = p_id for update;
  if c.id is null then return; end if;
  update public.calendar_connections set lease_until = null where id = p_id;
  if c.status <> 'connected' then return; end if;
  if p_result = 'ok' then
    update public.calendar_connections set last_sync_at = now(), last_error = null, fails = 0, next_run_at = now() + make_interval(secs => p_wait) where id = p_id;
  elsif p_result = 'wait' then
    update public.calendar_connections set last_error = left(p_error, 300), fails = c.fails + 1, next_run_at = now() + make_interval(secs => greatest(p_wait, least(300 * 2 ^ least(c.fails, 10), 21600))::int) where id = p_id;
  elsif p_result in ('revoked', 'calendar_gone') then
    v_name := case c.provider when 'google' then 'Google' else 'Microsoft' end;
    delete from public.calendar_tokens where connection_id = p_id;
    update public.calendar_connections set status = 'reconnect', last_error = case p_result when 'revoked' then v_name || ' no longer lets the CRM in.' else 'The CRM calendar was deleted in ' || v_name || '.' end where id = p_id;
    if p_result = 'calendar_gone' then
      update public.calendar_connections set calendar_ref = null, cursor = null, full_since = null where id = p_id;
      delete from public.calendar_sync_items where connection_id = p_id and event_id is null and attempted_at is null;
      update public.calendar_sync_items set gen = gen + 1, event_id = null, old_event_id = null, etag = null, attempted_at = null, conflict = null, conflict_at = null, remote_start = null, remote_end = null, remote_all_day = null where connection_id = p_id;
    end if;
    perform public.raise_alert('calendar-access:' || c.profile_id, 'calendar_access', 'warning', 'user', c.profile_id, 'Your calendar is no longer connected', 'Your CRM meetings and tasks are safe. Connect the calendar again on My day.', '/my-day');
  end if;
end $$;

-- ---------------------------------------------------------------- the person decides
create or replace function public.calendar_conflicts() returns table (item bigint, kind text, record_id uuid, what text, title text, crm_start timestamptz, crm_end timestamptz, crm_all_day boolean, cal_start timestamptz, cal_end timestamptz, cal_all_day boolean, movable boolean)
language sql stable security definer set search_path = public as $$
  with mine as materialized (select * from public.cal_want(auth.uid()))
  select i.id, i.kind, i.record_id, i.conflict,
         case when not (public.is_private_owner() or public.record_open_to(case i.kind when 'meeting' then '/meetings?id=' else '/tasks/' end || i.record_id, c.profile_id)) then initcap(i.kind) else coalesce(m.title, t.title) end,
         w.starts, w.ends, w.all_day, i.remote_start, i.remote_end, i.remote_all_day,
         i.conflict = 'moved' and i.kind = 'meeting' and m.status = 'scheduled' and not i.remote_all_day and i.remote_start > now() and i.remote_end > i.remote_start and (public.is_private_owner() or public.record_is_public('/meetings?id=' || i.record_id))
    from public.calendar_connections c join public.calendar_sync_items i on i.connection_id = c.id join mine w on w.kind = i.kind and w.record_id = i.record_id
    left join public.meetings m on i.kind = 'meeting' and m.id = i.record_id left join public.tasks t on i.kind = 'task' and t.id = i.record_id
   where c.profile_id = auth.uid() and public.my_role() in ('owner', 'staff') and public.mfa_satisfied() and c.status <> 'disconnected' and i.conflict is not null
     and (i.kind = 'task' or w.ends > now() - interval '1 day') and (i.remote_start, i.remote_end, i.remote_all_day) is distinct from (w.starts, w.ends, w.all_day)
   order by w.starts
$$;
create or replace function public.calendar_refused() returns bigint language sql stable security definer set search_path = public as $$
  select count(*) from public.calendar_sync_items i join public.calendar_connections c on c.id = i.connection_id where c.profile_id = auth.uid() and c.status <> 'disconnected' and i.tries >= 2
$$;
-- The event gets the CRM time at the next run. A deleted event comes back as a new one.
create or replace function public.keep_crm_time(p_item bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  update public.calendar_sync_items i set conflict = null, conflict_at = null, sent_start = null, tries = 0, fail_hash = null,
         gen = i.gen + (i.conflict = 'deleted')::int, attempted_at = case when i.conflict = 'moved' then i.attempted_at end,
         old_event_id = case when i.conflict = 'deleted' then i.event_id end, event_id = case when i.conflict = 'moved' then i.event_id end, etag = case when i.conflict = 'moved' then i.etag end
    from public.calendar_connections c where i.id = p_item and c.id = i.connection_id and c.profile_id = auth.uid() and public.my_role() in ('owner', 'staff') and public.mfa_satisfied() and i.conflict is not null;
  if not found then raise exception 'This was already handled.' using errcode = 'P0001'; end if;
end $$;

-- An event the CRM wrote is not read back in as a second meeting.
create or replace function public.skip_own_calendar_event() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.calendar_sync_items where import_key = new.external_id) then return null; end if;
  return new;
end $$;
create trigger skip_own_calendar_event before insert on public.meetings for each row when (new.external_id is not null) execute function public.skip_own_calendar_event();

do $$ declare f text; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('cal_eligible', 'cal_want', 'cal_load', 'cal_oauth_start', 'cal_oauth_take', 'cal_stop', 'cal_connect', 'cal_claim', 'cal_token', 'cal_calendar',
    'cal_incoming', 'cal_missing', 'cal_plan', 'cal_saved', 'cal_removed', 'cal_failed', 'cal_finish', 'stop_calendar_of_leaver', 'skip_own_calendar_event', 'disconnect_calendar', 'calendar_conflicts', 'calendar_refused', 'keep_crm_time') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if f ~ '^cal_' then execute format('grant execute on function %s to service_role', f); end if;
  end loop;
end $$;
grant execute on function public.disconnect_calendar(), public.calendar_conflicts(), public.calendar_refused(), public.keep_crm_time(bigint) to authenticated;
