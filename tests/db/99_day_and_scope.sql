-- My day, task series, meetings, alerts, the team view and the smaller scope gaps. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000031","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_admin2 00000000-0000-4000-a000-000000000031
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('Scope Open', 'open'), ('Scope Dark', 'locked');
select id as p_open from public.processors where name = 'Scope Open' \gset
select id as g_open from public.programs where processor_id = :'p_open' limit 1 \gset
insert into public.merchants (mid, dba_name, processor_id, program_id, status) values ('SC-1', 'Scope Bakery', :'p_open', :'g_open', 'active') returning id as m1 \gset
create function pg_temp.alerts(p_like text) returns bigint language sql as $$ select count(*) from public.alerts where dedupe_key like p_like and resolved_at is null $$;
create function pg_temp.next_date(p_start date, p_was date, p_every text) returns date language sql as $$ select public.next_task_date(t) from (select (jsonb_populate_record(null::public.tasks, jsonb_build_object('series_start', p_start, 'original_due_on', p_was, 'recurrence', p_every))).*) t $$;
grant execute on all functions in schema pg_temp to public;

\echo --- A series keeps its own dates [V01, V28] ---
select tests.ok(pg_temp.next_date('2031-01-31', '2031-01-31', 'monthly') = '2031-02-28' and pg_temp.next_date('2031-01-31', '2031-02-28', 'monthly') = '2031-03-31' and pg_temp.next_date('2031-01-31', '2031-12-31', 'monthly') = '2032-01-31', 'A month-end series goes 31 January, 28 February, 31 March');
select tests.ok(pg_temp.next_date('2031-01-01', '2031-01-15', 'weekly') = '2031-01-22' and pg_temp.next_date('2031-01-01', '2031-01-15', 'daily') = '2031-01-16', 'Weekly and daily series step by seven days and by one');
select tests.ok(pg_temp.next_date(current_date - 400, current_date - 400, 'daily') between current_date - 34 and current_date - 30, 'A series forgotten for a year comes back with one month, not four hundred tasks');
set local role authenticated; set local request.jwt.claims = :'staff';
insert into public.tasks (title, assigned_to, due_on, recurrence) values ('Scope daily', :'u_staff', public.eastern_today() - 3, 'daily'), ('Scope weekly', :'u_staff', public.eastern_today() - 7, 'weekly'), ('Scope skip', :'u_staff', public.eastern_today() + 2, 'weekly');
reset role; set local request.jwt.claims = '';
select public.run_work_monitors() \g /dev/null
select public.run_work_monitors() \g /dev/null
select tests.ok((select array_agg(due_on order by due_on) from public.tasks where title = 'Scope daily') = array[public.eastern_today() - 3, public.eastern_today() - 2, public.eastern_today() - 1, public.eastern_today()] and (select bool_and(status = 'open') from public.tasks where title = 'Scope daily'), 'Every missed date is its own task, once, and the first keeps its deadline');
select tests.ok((select count(*) from public.tasks where title = 'Scope weekly') = 2, 'A weekly series has one task per week after a repeated run');
set local role authenticated; set local request.jwt.claims = :'staff';
update public.tasks set status = 'done' where title = 'Scope daily' and due_on = public.eastern_today() - 3;
select tests.ok((select count(*) from public.tasks where title = 'Scope daily') = 4, 'Finishing a late one adds nothing twice');
update public.tasks set status = 'cancelled' where title = 'Scope skip';
select tests.ok((select count(*) from public.tasks where title = 'Scope skip' and status = 'open' and due_on = public.eastern_today() + 9) = 1, 'Cancelling one date leaves the others');
update public.tasks set recurrence = 'none' where title = 'Scope skip' and status = 'open';
update public.tasks set status = 'done' where title = 'Scope skip' and status = 'open';
select tests.ok((select count(*) from public.tasks where title = 'Scope skip') = 2, 'Setting repeats to never ends the series');

\echo --- Priority, reminder and the route [V21, V24] ---
set local request.jwt.claims = :'admin2';
insert into public.tasks (title, assigned_to, due_at, priority, remind_minutes, merchant_id, recurrence) values ('Scope assignment', :'u_staff', now() + interval '3 hours', 'high', 240, :'m1', 'weekly') returning id as t1 \gset
set local request.headers = '{"x-route": "/tasks"}';
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$update public.tasks set priority = 'low' where id = %L$q$, :'t1')) like '%assigned by an administrator%' and tests.error_of(format($q$update public.tasks set remind_minutes = null where id = %L$q$, :'t1')) like '%assigned by an administrator%'
  and tests.error_of(format($q$update public.tasks set recurrence = 'none' where id = %L$q$, :'t1')) like '%assigned by an administrator%' and tests.error_of(format($q$update public.tasks set due_tz = 'America/Denver' where id = %L$q$, :'t1')) like '%assigned by an administrator%', 'The employee cannot change priority, reminder, repeats or time zone');
select public.request_task_change(:'t1', 'extension', 'Need a day', now() + interval '2 days') as rq \gset
set local request.jwt.claims = :'admin2';
update public.tasks set priority = 'urgent' where id = :'t1';
select tests.ok((select note = 'Priority high → urgent' and route = '/tasks' and actor = :'u_admin2' from public.task_events where task_id = :'t1' and event = 'changed'), 'The history names the change, the person and the page it came from');
set local request.headers = '{"host": "x"}';
update public.tasks set remind_minutes = 100 where id = :'t1';
select tests.ok((select route from public.task_events where task_id = :'t1' order by id desc limit 1) = 'direct call', 'A call that skips the app is marked');
select tests.ok(public.decide_task_request(:rq, true) = 'stale', 'A request made before the change is stale');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.alerts where kind = 'task_changed' and profile_id = :'u_staff') = 2, 'The employee hears about each change');
set local request.headers = '';
reset role; set local request.jwt.claims = '';
select public.run_work_monitors() \g /dev/null
select public.run_work_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('task-soon:' || :'t1' || '%') = 0, 'No reminder before its time');
update public.tasks set remind_minutes = 240 where id = :'t1';
select public.run_work_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('task-soon:' || :'t1' || '%') = 1, 'One reminder at the chosen time');
insert into public.tasks (title, assigned_to, due_on, remind_minutes) values ('Scope date only', :'u_staff', public.eastern_today() + 1, 4320) returning id as t_day \gset
select public.run_work_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('task-soon:' || :'t_day' || '%') = 1, 'A reminder also works for a date without an hour');

\echo --- Overdue work reaches the person, the assigner and the designated owner once [V01, V26, V35] ---
update public.tasks set due_at = now() - interval '2 hours' where id = :'t1';
insert into public.tasks (title, assigned_to, due_on) values ('Scope own late', :'u_owner', public.eastern_today() - 1) returning id as t_own \gset
select public.run_monitors() \g /dev/null
select public.run_monitors() \g /dev/null
select tests.ok((select array_agg(profile_id order by profile_id) from public.alerts where dedupe_key like 'task-overdue:' || :'t1' || '%') = array[:'u_owner', :'u_staff', :'u_admin2']::uuid[], 'Employee, assigning administrator and designated owner each get one alert, also after a second run');
select tests.ok(pg_temp.alerts('task-soon:' || :'t1' || '%') = 1 and pg_temp.alerts('task-overdue:' || :'t_own' || '%') = 1, 'One person with two roles gets one alert');
select public.run_work_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('task-soon:' || :'t1' || '%') = 0, 'The reminder ends when the deadline passes');
set local role authenticated; set local request.jwt.claims = :'staff';
select public.request_task_change(:'t1', 'extension', 'Still waiting', now() + interval '2 days') as rq2 \gset
reset role; set local request.jwt.claims = '';
select public.run_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('task-overdue:' || :'t1' || '%') = 3, 'A pending request does not stop the overdue alerts');
set local role authenticated; set local request.jwt.claims = :'admin2';
select public.decide_task_request(:rq2, false, 'Finish it today') \g /dev/null
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.alerts where dedupe_key = 'task-decision:' || :'rq2') = 1, 'and the refusal reaches the employee');

\echo --- Meetings: not confirmed, missed, moved, cancelled [V02, V03, V35] ---
reset role; set local request.jwt.claims = '';
update public.ops_settings set meeting_grace_minutes = 60;
set local role authenticated; set local request.jwt.claims = :'admin2';
insert into public.meetings (title, owner_id, starts_at, ends_at) values ('Scope blank', :'u_staff', now() - interval '90 minutes', now() - interval '40 minutes') returning id as mt1 \gset
insert into public.meetings (title, owner_id, starts_at, ends_at) values ('Scope moved', :'u_staff', now() + interval '20 minutes', now() + interval '50 minutes') returning id as mt2 \gset
insert into public.meetings (title, owner_id, starts_at, ends_at, external_id) values ('Dentist', :'u_staff', now() - interval '1 day', now() - interval '23 hours', 'ics:scope');
reset role; set local request.jwt.claims = '';
select public.run_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('meeting-missed:' || :'mt1' || '%') = 0, 'Nothing is asked inside the owner''s grace time');
select tests.ok(pg_temp.alerts('meeting-soon:' || :'mt2' || '%') = 1, 'A meeting is announced half an hour before');
update public.ops_settings set meeting_grace_minutes = 15;
select public.run_monitors() \g /dev/null
select public.run_monitors() \g /dev/null
select tests.ok((select array_agg(profile_id order by profile_id) from public.alerts where dedupe_key like 'meeting-missed:' || :'mt1' || '%') = array[:'u_owner', :'u_staff', :'u_admin2']::uuid[] and (select bool_and(title like 'Was this meeting held?%') from public.alerts where dedupe_key like 'meeting-missed:' || :'mt1' || '%'), 'After it, holder, administrator and designated owner are asked once; nobody is called absent');
select tests.ok((select count(*) from public.alerts where title like '%Dentist%' and profile_id <> :'u_staff') = 0, 'An entry from a personal calendar stays with its person');
set local role authenticated; set local request.jwt.claims = :'staff';
update public.meetings set status = 'missed', outcome = 'The client did not come' where id = :'mt1';
reset role; set local request.jwt.claims = '';
select public.run_monitors() \g /dev/null
select public.run_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('meeting-missed:' || :'mt1' || '%') = 0 and (select array_agg(profile_id order by profile_id) from public.alerts where dedupe_key like 'meeting-absent:' || :'mt1' || '%') = array[:'u_owner', :'u_admin2']::uuid[], 'A confirmed miss is a separate alert for both, once');
select tests.ok((select count(*) from public.alerts where dedupe_key like 'meeting-missed:' || :'mt1' || '%' and resolved_at is not null) = 3, 'and the first alerts stay in the history');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$update public.meetings set status = 'missed', outcome = 'No show' where id = %L$q$, :'mt2')) like '%not started yet%', 'A meeting cannot be missed before it starts');
select tests.ok(tests.error_of(format($q$update public.meetings set starts_at = now() + interval '1 day', ends_at = now() + interval '25 hours' where id = %L$q$, :'mt2')) like '%Say why%', 'Moving a meeting needs a reason');
update public.meetings set starts_at = now() + interval '1 day', ends_at = now() + interval '25 hours', change_reason = 'Client is travelling' where id = :'mt2';
select tests.ok((select first_starts_at < starts_at from public.meetings where id = :'mt2') and pg_temp.alerts('meeting-soon:' || :'mt2' || '%') = 0, 'The first time is kept and the reminder for the old time is gone');
update public.meetings set status = 'cancelled', outcome = 'Called off by the client' where id = :'mt2';
reset role; set local request.jwt.claims = '';
select public.run_monitors() \g /dev/null
select tests.ok(pg_temp.alerts('meeting-%:' || :'mt2' || '%') = 0, 'A cancelled meeting raises nothing');

\echo --- Delivery is recorded apart from reading [V33, V34] ---
update public.alerts set read_at = now() where read_at is null;
insert into public.alerts (dedupe_key, kind, severity, audience, profile_id, title, created_at) select 'burst' || n, 'task_assigned', 'info', 'user', :'u_staff', 'Burst ' || n, now() - interval '20 minutes' from generate_series(1, 5) n;
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.claim_alerts()) = 3 and (select count(*) from public.claim_alerts()) = 2 and (select count(*) from public.claim_alerts()) = 0, 'A burst of five is shown in turns: none is lost and none comes twice');
select tests.ok((select count(*) from public.alert_deliveries where status = 'unknown') = 5 and (select count(*) from public.alerts where dedupe_key like 'burst%' and read_at is null) = 5, 'Handing over is not proof of delivery, and not reading');
update public.alert_deliveries set status = 'shown' where alert_id in (select id from public.alerts where dedupe_key in ('burst1', 'burst2'));
select tests.ok(tests.blocked($q$update public.alert_deliveries set status = 'sent'$q$) and tests.blocked(format($q$insert into public.alert_deliveries (alert_id, profile_id, channel) select id, %L, 'desktop' from public.alerts limit 1$q$, :'u_owner')), 'Nobody records a delivery for someone else, or an e-mail by hand');
set local request.jwt.claims = :'admin2';
select tests.ok((select count(*) from public.alert_deliveries) = 0 and (select count(*) from public.claim_alerts() c join public.alerts a on a.id = c.id where a.dedupe_key like 'burst%') = 0, 'Another person gets neither the alerts nor the record');
reset role; set local request.jwt.claims = '';
select count(*) as mail0 from public.outbox_messages \gset
select tests.ok(public.queue_alert_mail() = 0, 'No e-mail while the owner has not approved it');
update public.ops_settings set alert_email = true;
select tests.ok(public.queue_alert_mail() = 1 and public.queue_alert_mail() = 0, 'Then one e-mail for everything not shown, once');
select tests.ok((select count(*) from public.outbox_messages) = :mail0 + 1 and (select body !~ 'Burst' and subject !~ 'Burst' from public.outbox_messages order by id desc limit 1) and (select count(*) from public.alert_deliveries where channel = 'email') = 3, 'It names nothing and covers only the three not confirmed on screen');
update public.outbox_messages set status = 'failed' where id = (select max(id) from public.outbox_messages);
select public.queue_alert_mail() \g /dev/null
select tests.ok((select count(*) from public.alert_deliveries where channel = 'email' and status = 'failed') = 3, 'A failed e-mail is on record');
update public.ops_settings set alert_email = false;

\echo --- A record that becomes private later takes its alerts along ---
insert into public.cases (kind, subject, merchant_id, due_at, assigned_to, backup_to) values ('support', 'Scope Bakery question', :'m1', now() - interval '1 hour', :'u_staff', :'u_admin2') returning id as c1 \gset
insert into public.tasks (title, assigned_to, due_on, merchant_id) values ('Scope Bakery call', :'u_staff', public.eastern_today() - 1, :'m1') returning id as t4 \gset
select public.run_monitors() \g /dev/null
set local role authenticated; set local request.jwt.claims = :'admin2';
select tests.ok((select count(*) from public.alerts where href = '/cases/' || :'c1') = 2, 'While the account is open, the administrator sees the case alerts');
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = true where id = :'m1';
set local role authenticated; set local request.jwt.claims = :'admin2';
select tests.ok((select count(*) from public.alerts where href in ('/cases/' || :'c1', '/tasks/' || :'t4', '/tasks/' || :'t1')) = 0, 'Once it is restricted they are gone at once, history included');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.alerts where href in ('/cases/' || :'c1', '/tasks/' || :'t4', '/tasks/' || :'t1')) = 0, 'also for the employee');
reset role; set local request.jwt.claims = '';
select public.run_monitors() \g /dev/null
select tests.ok((select bool_and(audience = 'private') from public.alerts where dedupe_key = 'case-overdue:' || :'c1') and (select count(*) from public.alerts where href in ('/cases/' || :'c1', '/tasks/' || :'t4') and resolved_at is null and audience <> 'private') = 0 and pg_temp.alerts('task-overdue:' || :'t4' || ':owner') = 1, 'New alerts about it go to the designated owner only');
insert into public.cases (kind, subject, merchant_id, due_at, assigned_to, backup_to) values ('support', 'Scope Bakery second', :'m1', now() - interval '1 hour', :'u_staff', :'u_admin2') returning id as c2 \gset
insert into public.tasks (title, assigned_to, due_on, merchant_id) values ('Scope Bakery second', :'u_staff', public.eastern_today() - 1, :'m1') returning id as t5 \gset
select public.run_monitors() \g /dev/null
select tests.ok((select count(*) from public.alerts where href in ('/cases/' || :'c2', '/tasks/' || :'t5')) = 2 and (select bool_and(audience = 'private') from public.alerts where href in ('/cases/' || :'c2', '/tasks/' || :'t5')), 'A new alert about a restricted account is private from the start');
insert into public.alerts (dedupe_key, kind, severity, audience, title) values ('feed:hidden:none', 'feed_stale', 'warning', 'private', 'Dark statement is late');
set local role authenticated; set local request.jwt.claims = :'admin2';
select public.run_monitors() \g /dev/null
set local request.jwt.claims = :'owner';
select tests.ok((select count(*) from public.alerts where dedupe_key = 'feed:hidden:none' and resolved_at is null) = 1 and (select count(*) from public.alerts where dedupe_key = 'case-overdue:' || :'c2' and resolved_at is null) = 1, 'A run by another administrator leaves private alerts open');
select public.run_monitors() \g /dev/null
select tests.ok((select count(*) from public.alerts where dedupe_key = 'feed:hidden:none' and resolved_at is null) = 0, 'The designated owner''s own run clears what is over');
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = false where id = :'m1';

\echo --- The team view matches its lists [V05, V35] ---
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of('select * from public.team_workload()') like '%Only the owner%' and tests.error_of('select * from public.processor_states()') like '%Only the owner%', 'Employees cannot open the team view or the processor counts');
set local request.jwt.claims = :'owner';
select tests.ok((select sum(open_tasks) from public.team_workload()) = (select count(*) from public.tasks where status = 'open') and (select sum(overdue) from public.team_workload()) = (select count(*) from public.tasks t where public.task_overdue(t)), 'Team totals equal the task list');
select tests.ok((select w.overdue = (select count(*) from public.tasks t where t.assigned_to = :'u_staff' and public.task_overdue(t)) and w.oldest_days >= 7 and w.done >= 2 and w.done_late >= 1 and w.cancelled >= 1 and w.cases = (select count(*) from public.cases where assigned_to = :'u_staff' and status in ('open', 'waiting')) from public.team_workload() w where w.profile_id = :'u_staff'), 'Each person shows overdue work, its age, late completions and cases');
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = true where id = :'m1';
set local role authenticated; set local request.jwt.claims = :'admin2';
select tests.ok((select sum(open_tasks) from public.team_workload()) = (select count(*) from public.tasks where status = 'open') and (select count(*) from public.tasks where id = :'t5') = 0, 'Another administrator''s totals leave out private work, as the list does');
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = false where id = :'m1';

\echo --- A statement from an unknown processor [N23] ---
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.import_statement('nova.csv', 'scope-sha', 'Nova Pay', '2031-01-01', '[{"row":1,"mid":"N-1","dba":"Nova Shop","net":"10"}]', '{"headers":["MID","Net"]}')$q$)) like 'Unknown processor%', 'The file is refused');
select public.report_refused_file('nova.csv', array['MID', 'Net'], 'Nova Pay');
select public.report_refused_file('nova.csv', array['MID', 'Net'], 'Nova Pay');
select public.report_refused_file('x.csv', array['MID'], 'Scope Open');
select public.report_refused_file('dark.csv', array['MID'], 'Scope Dark');
select tests.ok((select count(*) from public.refused_files) = 0 and (select count(*) from public.alerts where kind = 'refused_file') = 0, 'The sender sees neither the record nor the alert');
set local request.jwt.claims = :'admin2';
select tests.ok((select count(*) from public.refused_files) = 0 and tests.error_of('select public.close_refused_file(1)') like '%Only the designated owner%', 'nor does another administrator');
set local request.jwt.claims = :'owner';
select tests.ok((select count(*) from public.refused_files where file_name = 'nova.csv' and headers = '{MID,Net}' and sender = :'u_staff') = 1 and (select count(*) from public.refused_files) = 2, 'The designated owner sees name, columns and sender once; a registered open processor is not reported, a hidden one is');
select tests.ok((select count(*) from public.alerts where kind = 'refused_file' and resolved_at is null) = 2, 'and is alerted');
select tests.ok((select string_agg(to_jsonb(f)::text, '') from public.refused_files f) !~ 'Nova Shop|N-1', 'No row of the file is kept');
select public.close_refused_file(id) from public.refused_files where file_name = 'nova.csv';
select tests.ok((select count(*) from public.alerts where kind = 'refused_file' and resolved_at is null) = 1, 'Closing it clears its alert');

\echo --- Processor counts, each state on its own [U62-19] ---
select tests.ok((select coalesce(sum(applications), 0) from public.processor_states()) = (select count(*) from public.application_list where bucket not in ('preparing', 'received_not_submitted', 'declined', 'withdrawn_before', 'withdrawn_after')), 'Counts per state equal the application list');
rollback;
\echo Day and scope tests passed

-- Rules that already worked and had no test of their own.
\set isoa '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set u_isoa 00000000-0000-4000-a000-000000000003
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';

\echo --- An ISO is switched off with its statement open [X03] ---
set local role authenticated; set local request.jwt.claims = :'isoa';
select merchant_id as im from public.residual_lines where merchant_id is not null limit 1 \gset
select tests.ok((select count(*) from public.residual_lines) > 0 and (select count(*) from public.residuals_view) > 0, 'The statement is open');
reset role; set local request.jwt.claims = '';
insert into public.vault_documents (kind, merchant_id, file_name, mime, size_bytes, sha256, status) values ('agreement', :'im', 'x.pdf', 'application/pdf', 1, 'scope-x03', 'verified') returning id as vd \gset
select count(*) as kept from public.residual_lines \gset
update public.profiles set active = false where id = :'u_isoa';
set local role authenticated; set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.residual_lines) = 0 and (select count(*) from public.residuals_view) = 0 and (select count(*) from public.merchants) = 0, 'The next page, search or download reads nothing');
select tests.ok(not public.open_vault_document(:'vd') and tests.error_of('select count(*) from public.vault_blobs') like '%permission denied%', 'nor does a document preview');
reset role; set local request.jwt.claims = '';
select tests.ok((select count(*) from public.residual_lines) = :kept, 'What was earned stays on record');
update public.profiles set active = true where id = :'u_isoa';

\echo --- Protected names, full lock and unlock [N30, N38, N39] ---
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.processors (name, visibility) values ('Scope Quiet', 'selective') returning id as q \gset
insert into public.programs (processor_id, name, category) values (:'q', 'Quiet Two', 'standard'), (:'q', 'Quiet Three', 'standard'), (:'q', 'Quiet Four', 'standard');
select id as qp from public.programs where processor_id = :'q' and is_default \gset
select public.grant_program_access(:'qp', :'u_staff') \g /dev/null
insert into public.tasks (title, assigned_to, sanitized, program_id) values ('Collect a signature', :'u_staff', true, :'qp');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.tasks where sanitized) = 1 and (select count(*) from public.programs where processor_id = :'q') = 0 and (select count(*) from public.processors where id = :'q') = 0, 'With four programs under one protected name, the worker sees one neutral task and no program');
set local request.jwt.claims = :'owner';
update public.processors set name = 'Scope Quiet B' where id = :'q'; update public.processors set name = 'Scope Quiet C' where id = :'q';
insert into public.processors (name) values ('Scope Quiet Next');
select tests.ok((select count(*) from public.processor_name_history where processor_id = :'q') = 2 and (select count(*) from public.programs where processor_id = :'q') = 4, 'Renamed twice: same ID, all programs, both old names on record');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.processors where name like 'Scope Quiet%') = 0 and (select count(*) from public.processor_name_history where processor_id = :'q') = 0, 'Neither the old, the new nor the next name reaches staff');
set local request.jwt.claims = :'owner';
update public.processors set visibility = 'locked' where id = :'q'; update public.processors set visibility = 'selective' where id = :'q';
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.tasks where sanitized) = 0, 'Unlocking after a full lock does not bring old grants back');

\echo --- A personal note stays out of everything else [N32] ---
reset role; set local request.jwt.claims = '';
insert into public.cases (kind, subject, merchant_id, due_at, assigned_to) values ('support', 'Scope note case', :'im', now() - interval '1 hour', :'u_staff') returning id as c3 \gset
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.owner_comments (entity_type, entity_id, body) values ('merchant', :'im', 'zebra-lantern private thought');
reset role; set local request.jwt.claims = '';
select public.run_monitors(), public.run_work_monitors(), public.queue_digests() \g /dev/null
create temp table leaks (t text);
do $$ declare r record; n bigint; begin
  for r in select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname not in ('owner_comments', 'owner_comment_versions', 'audit_log') loop
    execute format('select count(*) from public.%I x where x::text like ''%%zebra-lantern%%''', r.relname) into n; if n > 0 then insert into leaks values (r.relname); end if;
  end loop; end $$;
select tests.ok((select count(*) from leaks) = 0, 'No alert, digest, task, draft or message contains it');
set local role authenticated; set local request.jwt.claims = :'admin2';
select tests.ok((select count(*) from public.owner_comments) + (select count(*) from public.owner_comment_versions) = 0 and (select count(*) from public.audit_log where new_data::text like '%zebra-lantern%') = 0, 'and another administrator finds it neither in the notes nor in the log');

\echo --- The assigning administrator leaves while a request waits [V29] ---
insert into public.tasks (title, assigned_to, due_at) values ('Scope orphan', :'u_staff', now() + interval '1 day') returning id as t9 \gset
set local request.jwt.claims = :'staff';
select public.request_task_change(:'t9', 'extension', 'Need time', now() + interval '5 days') as rq9 \gset
reset role; update public.profiles set active = false where id = :'u_admin2'; set local role authenticated;
set local request.jwt.claims = :'admin2';
select tests.ok(tests.error_of(format('select public.decide_task_request(%s, true)', :rq9)) is not null, 'The former administrator can no longer decide');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format('select public.decide_task_request(%s, true)', :rq9)) is not null, 'nor can the employee');
set local request.jwt.claims = :'owner';
select public.decide_task_request(:rq9, true) \g /dev/null
select tests.ok((select due_on > original_due_on and protected from public.tasks where id = :'t9'), 'The designated owner can, and the task stays protected');

\echo --- Signing: troubles, renewal, resend, allowance [DS08, DS09, DS11, DS12] ---
reset role; set local request.jwt.claims = '';
update public.merchants set restricted = false where id = :'im';
insert into public.ds_templates (name, kind, external_id, sensitive) values ('Scope form', 'custom', 'scope-ext', false) returning id as tpl \gset
create function pg_temp.env(p_title text, p_status text, p_sent timestamptz default null, p_renews date default null) returns uuid language sql as $$
  insert into public.ds_envelopes (environment, title, link_kind, link_id, expires_on, status, assigned_to, sent_at, completed_at, renews_on, external_id, sensitive)
  select (select environment from public.ds_settings), p_title, 'merchant', (select merchant_id from public.cases where subject = 'Scope note case'), current_date + 20, p_status, '00000000-0000-4000-a000-000000000002', p_sent, case when p_status = 'completed' then p_sent end, p_renews, case when p_sent is not null then 'x-' || p_title end, false returning id $$;
select pg_temp.env('exp', 'expired', now()) as e_exp, pg_temp.env('und', 'undelivered', now()) as e_und, pg_temp.env('sta', 'sent', now() - interval '30 days') as e_sta, pg_temp.env('ren', 'completed', now() - interval '300 days', current_date + 5) as e_ren, pg_temp.env('one', 'ready') as e_one, pg_temp.env('two', 'ready') as e_two \gset
insert into public.ds_documents (envelope_id, position, template_id, title) select e, 1, :'tpl', 'D' from unnest(array[:'e_one', :'e_two']::uuid[]) e;
insert into public.ds_recipients (envelope_id, position, name, email) select e, 1, 'Olga Owner', 'olga@example.com' from unnest(array[:'e_one', :'e_two']::uuid[]) e;
insert into public.ds_parts (id, envelope_id, position, documents, status, external_id, sent_at, completed_at) select id, id, 1, '{1}', status, external_id, sent_at, completed_at from public.ds_envelopes where external_id like 'x-%';
select public.run_work_monitors() \g /dev/null
select public.run_work_monitors() \g /dev/null
select tests.ok((select count(*) from public.follow_ups f join public.tasks t on t.id = f.task_id and t.protected where f.issue_key in ('sign:' || :'e_exp' || ':expired', 'sign:' || :'e_und' || ':undelivered', 'sign:' || :'e_sta' || ':stalled')) = 3, 'Expired, not delivered and stalled are one protected task each, also after a second run');
select tests.ok((select count(*) from public.follow_ups f join public.tasks t on t.id = f.task_id where f.issue_key = 'renew:' || :'e_ren' and t.assigned_to = :'u_staff') = 1, 'A renewal is one task for the assigned person');
set local role authenticated; set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.ds_envelopes) = 0, 'A partner cannot open the package');
set local request.jwt.claims = :'owner';
select tests.ok(public.ds_authorize(:'e_sta', 'resend', null) ->> 'external_id' = 'x-sta' and tests.error_of(format($q$select public.ds_authorize(%L, 'resend', null)$q$, :'e_sta')) like '%just done%', 'A reminder goes out once');
select tests.ok((select count(*) from public.ds_events where envelope_id = :'e_sta' and event = 'resend_requested' and actor = :'u_owner') = 1, 'and the history names who asked');
select tests.ok(tests.error_of(format($q$select public.ds_authorize(%L, 'resend', null)$q$, :'e_ren')) like '%completed agreement stays%', 'A completed agreement is left alone');
reset role; set local request.jwt.claims = '';
update public.ds_settings set enabled = true, account_ref = 'acct-scope', allowance = 3, used = 1, warn_at = 1, period_start = '2031-01-01', overage_approved_until = null;
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(public.ds_begin_send(:'e_one', public.ds_hash(:'e_one')) = '{"go": true}' and public.ds_begin_send(:'e_one', public.ds_hash(:'e_one')) ->> 'go' = 'false', 'One package goes out once');
select tests.ok((select count(*) from public.alerts where dedupe_key = 'ds-allowance:2031-01-01' and detail like '1 envelopes left%') = 1 and (select used from public.ds_settings) = 2, 'The owner is warned while one is left');
reset role; set local request.jwt.claims = '';
select public.ds_sent(:'e_one', null, 'Too many requests', true);
select tests.ok((select status from public.ds_envelopes where id = :'e_one') = 'ready' and (select used from public.ds_settings) = 1, 'Refused for too many requests: nothing sent, nothing used, ready to try again');
rollback;
\echo Scope gaps passed
