-- Two-way calendar sync: who may read what, and what the database decides [V04, V25]. The run against a pretend Google and Microsoft is tests/calendar.mts. Synthetic records only; rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set staff2 '{"sub":"00000000-0000-4000-a000-000000000041","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_staff2 00000000-0000-4000-a000-000000000041
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_staff2', 'calendar2@example.com', '{"role":"staff","full_name":"Cleo Calendar"}');
insert into public.module_grants (profile_id, module, action, reason) values (:'u_staff2', 'merchants', 'view', 'Test');
insert into public.processors (name, visibility) values ('Calendar Dark', 'locked');
select id as p_dark from public.processors where name = 'Calendar Dark' \gset
insert into public.programs (processor_id, name) values (:'p_dark', 'Calendar Dark program') on conflict do nothing;
select id as g_dark from public.programs where processor_id = :'p_dark' limit 1 \gset
insert into public.merchants (mid, dba_name, processor_id, program_id, status) values ('CAL-1', 'Dark Diner', :'p_dark', :'g_dark', 'active') returning id as m_dark \gset

\echo --- Keys and calendar tables are closed to the browser ---
select tests.ok(not exists (select 1 from unnest(array['calendar_tokens', 'calendar_oauth', 'calendar_sync_items']) t, unnest(array['anon', 'authenticated']) r, unnest(array['select', 'insert', 'update', 'delete']) a where has_any_column_privilege(r, 'public.' || t, 'select') or has_table_privilege(r, 'public.' || t, a)), 'No browser role can touch the keys, the sign-in states or the list of entries');
select tests.ok((select bool_and(relrowsecurity) from pg_class where relname in ('calendar_connections', 'calendar_tokens', 'calendar_oauth', 'calendar_sync_items')) and not has_table_privilege('authenticated', 'public.calendar_connections', 'update') and not has_column_privilege('authenticated', 'public.calendar_connections', 'cursor', 'select'), 'Row rules are on, and the status is read-only');
select tests.ok(not exists (select 1 from pg_proc p, unnest(array['anon', 'authenticated']) r where p.pronamespace = 'public'::regnamespace and p.proname like 'cal\_%' and has_function_privilege(r, p.oid, 'execute')), 'The steps of the sync can only be called by the server');

\echo --- Connecting works once, in the session that started it ---
select public.cal_oauth_start(:'u_staff', 'session-a', 'state-a', 'google', '{"k":1}');
select tests.ok(public.cal_oauth_take(:'u_staff', 'session-b', 'state-a') is null and public.cal_oauth_take(:'u_staff', 'session-a', 'state-a') is null, 'Another session is refused, and the try is used up');
select public.cal_oauth_start(:'u_staff', 'session-a', 'state-b', 'google', '{"k":1}');
select tests.ok(public.cal_oauth_take(:'u_staff2', 'session-a', 'state-b') is null, 'Another person is refused');
select public.cal_oauth_start(:'u_staff', 'session-a', 'state-c', 'google', '{"k":1}');
select tests.ok(public.cal_oauth_take(:'u_staff', 'session-a', 'state-c') ->> 'provider' = 'google', 'The right session gets through');
select tests.ok(public.cal_oauth_take(:'u_staff', 'session-a', 'state-c') is null, 'only once');
select public.cal_oauth_start(:'u_staff', 'session-a', 'state-d', 'google', '{"k":1}');
update public.calendar_oauth set expires_at = now() - interval '1 second';
select tests.ok(public.cal_oauth_take(:'u_staff', 'session-a', 'state-d') is null, 'and not after ten minutes');

select public.cal_connect(:'u_staff', 'google', 'acc-1', 'pat@example.com', '{"secret":"x"}') as c1 \gset
select public.cal_connect(:'u_staff2', 'microsoft', 'acc-2', 'cleo@example.com', '{"secret":"y"}') as c2 \gset
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select array_agg(id) from (select id from public.calendar_connections) x) = array[:'c1']::uuid[], 'A person sees their own connection only');
set local request.jwt.claims = :'owner';
select tests.ok((select count(id) from public.calendar_connections) = 0, 'also not the owner');
reset role; set local request.jwt.claims = '';
select tests.ok((select count(*) from public.audit_log where table_name = 'calendar_connections' and action = 'calendar_connected') = 2 and not exists (select 1 from public.audit_log where table_name = 'calendar_connections' and new_data::text like '%secret%'), 'Connecting is in the history, without the key');
select public.cal_connect(:'u_staff', 'microsoft', 'acc-3', null, '{}') as c3 \gset
select tests.ok((select status from public.calendar_connections where id = :'c1') = 'disconnected' and not exists (select 1 from public.calendar_tokens where connection_id = :'c1'), 'A second account replaces the first');
select tests.ok(public.cal_connect(:'u_staff', 'google', 'acc-1', null, '{}') = :'c1', 'The same account continues where it stopped');

\echo --- What leaves the CRM ---
insert into public.tasks (title, assigned_to, due_at, due_tz) values ('Before', :'u_staff', '2031-03-08 09:00 America/New_York', 'America/New_York'), ('After', :'u_staff', '2031-03-09 09:00 America/New_York', 'America/New_York'), ('Fall', :'u_staff', '2031-11-02 09:00 America/New_York', 'America/New_York');
insert into public.tasks (title, assigned_to, due_on, merchant_id) values ('Dark errand', :'u_staff', '2031-05-01', :'m_dark');
insert into public.tasks (title, details, assigned_to, due_on, sanitized, program_id) values ('Released errand', 'x', :'u_staff', '2031-05-02', true, :'g_dark');
insert into public.meetings (title, location, starts_at, ends_at, owner_id, merchant_id) values ('Dark visit', 'Dark street', '2031-05-03 15:00+00', '2031-05-03 16:00+00', :'u_owner', :'m_dark');
insert into public.meetings (title, starts_at, ends_at, owner_id, external_id) values ('Own dentist', '2031-05-04 15:00+00', '2031-05-04 16:00+00', :'u_staff', 'ics:cal-test');
select tests.ok((select array_agg(ends at time zone 'UTC' order by ends) from public.cal_want(:'u_staff') where title in ('Task: Before', 'Task: After', 'Task: Fall')) = array['2031-03-08 14:00', '2031-03-09 13:00', '2031-11-02 14:00']::timestamp[], '[V04] Nine in the morning in New York is right before and after both clock changes');
select tests.ok((select count(*) from public.cal_want(:'u_staff') where starts in ('2031-05-01 00:00+00', '2031-05-02 00:00+00') and all_day and title = 'Task' and href is null and location is null) = 2, 'Private and released tasks are only "Task"');
select tests.ok((select title = 'Meeting' and location is null and href is null from public.cal_want(:'u_owner') where starts = '2031-05-03 15:00+00'), 'A private meeting is only "Meeting", also in the owner''s own calendar');
select tests.ok(not exists (select 1 from public.cal_want(:'u_staff') where title like '%dentist%'), 'An entry read from the person''s calendar is not sent back');

\echo --- A moved or deleted entry is a question, never a change ---
insert into public.tasks (title, assigned_to, due_at) values ('Calendar duty', :'u_staff', now() + interval '3 days') returning id as t1 \gset
update public.tasks set protected = true, assigned_by = :'u_owner', work_state = 'assigned' where id = :'t1';
insert into public.meetings (title, starts_at, ends_at, owner_id) values ('Calendar talk', now() + interval '4 days', now() + interval '4 days 1 hour', :'u_staff') returning id as mt1 \gset
select public.cal_plan(:'c1') \g /dev/null
update public.calendar_sync_items i set event_id = 'ev-' || w.kind, etag = '1', sent_text = w.text_hash, sent_start = w.starts, sent_end = w.ends, sent_all_day = w.all_day from public.cal_want(:'u_staff') w where i.connection_id = :'c1' and w.record_id = i.record_id and i.record_id in (:'t1', :'mt1');
select to_jsonb(t) as t_before from public.tasks t where id = :'t1' \gset
select public.cal_incoming(:'c1', jsonb_build_array(jsonb_build_object('event_id', 'ev-task', 'etag', '2', 'deleted', false, 'starts', now() + interval '9 days', 'ends', now() + interval '10 days', 'all_day', false), jsonb_build_object('event_id', 'ev-meeting', 'deleted', true), jsonb_build_object('event_id', 'their-own', 'etag', '1', 'deleted', false, 'starts', now(), 'ends', now(), 'all_day', false)));
select public.cal_incoming(:'c1', jsonb_build_array(jsonb_build_object('event_id', 'ev-task', 'etag', '3', 'deleted', false, 'starts', now() + interval '9 days', 'ends', now() + interval '10 days', 'all_day', false)));
select tests.ok((select to_jsonb(t) from public.tasks t where id = :'t1') = :'t_before'::jsonb and (select status from public.meetings where id = :'mt1') = 'scheduled', '[V25] The protected task and the meeting are exactly as before');
select tests.ok((select count(*) from public.calendar_sync_items where conflict is not null) = 2 and (select count(*) from public.task_events where task_id = :'t1' and event = 'calendar_moved') = 1, '[V25] One question each; the history of the task says it once');
select tests.ok(not exists (select 1 from public.calendar_sync_items where event_id = 'their-own'), 'Nothing is kept about the person''s other entries');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select array_agg(title || ' ' || what || ' ' || movable order by title) from public.calendar_conflicts()) = array['Calendar duty moved false', 'Calendar talk deleted false'], 'The person sees both, and a task cannot take the calendar time');
select item as i1 from public.calendar_conflicts() where kind = 'task' \gset
select tests.ok(tests.error_of(format($q$update public.tasks set due_at = now() + interval '9 days' where id = %L$q$, :'t1')) like '%assigned by an administrator%', '[V25] The rules for changing a deadline are the same as before');
set local request.jwt.claims = :'staff2';
select tests.ok((select count(*) from public.calendar_conflicts()) = 0 and tests.error_of(format('select public.keep_crm_time(%s)', :i1)) like '%already handled%', 'Nobody else sees or decides them');
reset role; set local request.jwt.claims = '';
update public.tasks set due_at = now() - interval '1 hour' where id = :'t1';
select public.run_monitors() \g /dev/null
select tests.ok(exists (select 1 from public.alerts where dedupe_key = 'task-overdue:' || :'t1' and profile_id = :'u_staff' and resolved_at is null) and exists (select 1 from public.alerts where dedupe_key like 'task-overdue:' || :'t1' || ':%' and resolved_at is null), '[V25] The missed deadline still reaches the person and the owner on time');

\echo --- Access ends ---
update public.module_grants set revoked_at = now() where profile_id = :'u_staff2';
select tests.ok(public.cal_claim(:'u_staff2') is null, 'An employee without any permission left gets nothing sent');
insert into public.module_grants (profile_id, module, action, reason) values (:'u_staff2', 'cases', 'view', 'Test');
select tests.ok(public.cal_claim(:'u_staff2') ->> 'id' = :'c2' and public.cal_claim(:'u_staff2') is null, 'Two runs never work on one person at the same time');
set local role authenticated; set local request.jwt.claims = :'owner';
select public.offboard_user(:'u_staff2', :'u_staff', 'Left the company') \g /dev/null
reset role; set local request.jwt.claims = '';
select tests.ok((select status from public.calendar_connections where id = :'c2') = 'disconnected' and not exists (select 1 from public.calendar_tokens where connection_id = :'c2') and public.cal_plan(:'c2') = '[]', 'Offboarding deletes the key and stops the sync, also a run that had started');
select tests.ok(tests.error_of(format($q$select public.cal_connect(%L, 'google', 'x', null, '{}')$q$, :'u_staff2')) like '%Not allowed%', 'and it cannot be connected again');
set local role authenticated; set local request.jwt.claims = :'staff';
select public.disconnect_calendar();
select tests.ok(not exists (select 1 from public.calendar_connections where status <> 'disconnected') and (select count(*) from public.calendar_conflicts()) = 0, 'Disconnecting ends it for the person');
reset role;
rollback;
