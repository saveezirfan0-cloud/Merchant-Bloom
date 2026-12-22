-- Statements by processor API: same road as a file, once, and safe when it goes wrong. Synthetic records only; rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set owner1 '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000099","role":"authenticated","aal":"aal2"}'
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values ('00000000-0000-4000-a000-000000000099', 'admin99@example.com', '{"role":"owner","full_name":"Bo Admin"}');
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.processors (name, visibility) values ('Feed Pay', 'open') returning id as proc \gset
select id as prog from public.programs where processor_id = :'proc' \gset
insert into public.programs (processor_id, name, owner_only) values (:'proc', 'Dark program', true) returning id as dark \gset
insert into public.iso_partners (code, name, default_split_pct) values ('FDA', 'Feed Partner', 40) returning id as iso \gset
insert into public.merchants (mid, dba_name, program_id, iso_partner_id, status) select m, 'Feed ' || m, p::uuid, :'iso', 'pending' from (values ('001', :'prog'), ('002', :'prog'), ('D01', :'dark')) x(m, p);
select (date_trunc('month', public.eastern_today()) - interval '1 month')::date as month \gset
select (date_trunc('month', public.eastern_today()) - interval '2 months')::date as before \gset
create function pg_temp.as_(p text) returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', p, true); if p <> '' then perform set_config('role', 'authenticated', true); end if; end $$;
create function pg_temp.conf(p jsonb default '{}') returns jsonb language sql as $$ select '{"enabled":true,"url":"https://api.feedpay.example/residuals","auth":"bearer","body":"json","rows_path":"data","paging":"cursor","page_param":"cursor","cursor_path":"next","period_param":"month","period_format":"YYYY-MM","fields":{"mid":"mid","amount":"net","source_line_id":"id"},"amount_unit":"dollars"}'::jsonb || p $$;
create function pg_temp.rows_(p_rows jsonb, p_heads jsonb default '["id","mid","net"]') returns jsonb language sql as $$ select jsonb_build_object('outcome', 'rows', 'rows', p_rows, 'headers', p_heads, 'sha256', md5(p_rows::text) || md5(p_rows::text), 'original', 'x') $$;
-- One scheduled run from start to end, as the server does it.
create function pg_temp.go(p jsonb) returns jsonb language plpgsql as $$ declare c jsonb; begin update public.processor_feeds set next_try_at = now() - interval '1 minute' where enabled; c := public.feed_claim(); return public.feed_settle((c ->> 'run')::uuid, p); end $$;
create function pg_temp.held(p_program uuid) returns int language sql as $$ select count(*)::int from public.alerts where kind = 'feed_access' and resolved_at is null and right(dedupe_key, 36) = p_program::text $$;
create function pg_temp.lines(p_proc uuid) returns text language sql as $$ select count(*) || '/' || coalesce(sum(original_amount), 0) from public.residual_lines where processor_id = p_proc and not voided $$;

\echo --- Who may set it up, and what is refused ---
select pg_temp.as_(:'owner');
select tests.ok(tests.error_of(format('select public.save_feed(%L, %L)', :'prog', pg_temp.conf())) like '%confirmed access%', 'No schedule before the processor confirmed access');
select public.save_feed(:'prog', pg_temp.conf('{"enabled":false}')) \g /dev/null
select tests.ok(tests.error_of(format('select public.start_feed_run(%L, %L)', :'prog', :'month')) like 'Waiting for the processor%' and tests.error_of(format('select public.feed_test_settings(%L)', :'prog')) like 'Waiting for the processor%', 'Without confirmed access neither a pull nor a test starts');
select public.set_connection_route(:'prog', 'both', 'live', 'confirmed', 35, 'Ask Sam for the monthly file') \g /dev/null
select public.mark_route_tested(:'prog', 'Month matched the file') \g /dev/null
select public.save_feed(:'prog', pg_temp.conf()) \g /dev/null
select tests.ok((select tested_at is not null from public.connection_routes where program_id = :'prog'), 'Turning the schedule on keeps the recorded test');
select public.save_feed(:'prog', pg_temp.conf('{"url":"https://api2.feedpay.example/r"}')) \g /dev/null
select tests.ok((select tested_at is null from public.connection_routes where program_id = :'prog'), 'Another address needs a new test');
select public.save_feed(:'prog', pg_temp.conf()) \g /dev/null
select tests.ok((select bool_and(tests.error_of(format('select public.save_feed(%L, %L)', :'prog', pg_temp.conf(jsonb_build_object('url', u)))) like 'The address must start%')
  from unnest(array['http://api.feedpay.example/', 'https://127.0.0.1/', 'https://169.254.169.254/latest', 'https://localhost/', 'https://[::1]/', 'https://api.feedpay.example:8443/', 'https://a:b@api.feedpay.example/', 'https://api.feedpay.example@evil.example/', 'https://2130706433/']) u), 'Plain http, number addresses, ports and logins in the address are refused');
select tests.ok(tests.error_of(format('select public.save_feed(%L, %L)', :'prog', pg_temp.conf('{"url":"https://api.feedpay.example/r?api_key=abc"}'))) like 'Do not put a key%', 'A key in the address is refused');
select tests.ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name in ('processor_feeds', 'feed_runs') and column_name ~ 'secret|token|password|credential'), 'There is no place for a key in the database');
select pg_temp.as_(:'owner1');
select tests.ok(tests.error_of(format('select public.save_feed(%L, %L)', :'prog', pg_temp.conf())) is not null and (select count(*) from public.processor_feeds) = 0, 'The designated owner without the second step can neither read nor change the settings');
select pg_temp.as_(:'admin2');
select tests.ok(tests.error_of(format('select public.save_feed(%L, %L)', :'prog', pg_temp.conf())) like 'Only the designated owner%' and tests.error_of(format('select public.feed_test_settings(%L)', :'prog')) like 'Only the designated owner%' and (select count(*) from public.processor_feeds) = 0, 'Another administrator cannot set up or test');
select pg_temp.as_(:'staff');
select tests.ok(tests.error_of(format('select public.start_feed_run(%L, %L)', :'prog', :'month')) like 'Only the owner%' and tests.error_of('select public.feed_claim()') like '%denied%' and tests.error_of($$select public.feed_settle(gen_random_uuid(), '{}')$$) like '%denied%' and tests.error_of('update public.processor_feeds set url = null') like '%denied%', 'Staff cannot start, claim, finish or change a pull');

\echo --- A file first, then the same month by API ---
select pg_temp.as_(:'staff');
select public.import_statement('month.csv', repeat('1', 64), 'Feed Pay', :'month', '[{"row":2,"mid":"001","source_line_id":"a","amount":100},{"row":3,"mid":"002","source_line_id":"b","amount":50}]', '{"headers":["MID","Line ID","Net Residual"]}') \g /dev/null
select pg_temp.as_('');
select tests.ok(pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"a","amount":100},{"row":3,"mid":"002","source_line_id":"b","amount":50}]')) ->> 'outcome' = 'done' and pg_temp.lines(:'proc') = '2/150.00', '[X13] The month by API after the file: no new line, no double money');
select tests.ok((select count(*) from public.import_layouts where processor_id = :'proc' and active) = 2 and not exists (select 1 from public.statement_exceptions where processor_id = :'proc' and kind in ('layout_change', 'missing_row')), 'The API has its own layout next to the file layout');
select tests.ok(pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"a","amount":100},{"row":3,"mid":"002","source_line_id":"b","amount":50}]')) ->> 'outcome' = 'same' and pg_temp.lines(:'proc') = '2/150.00', '[X13] Replaying the same answer changes nothing');
select pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"a","amount":90},{"row":3,"mid":"002","source_line_id":"b","amount":50},{"row":4,"mid":"001","source_line_id":"c","amount":7}]')) \g /dev/null
select tests.ok(pg_temp.lines(:'proc') = '3/157.00' and (select count(*) = 1 and min(proposed_amount) = 90 from public.correction_requests r join public.residual_lines l on l.id = r.residual_line_id where l.processor_id = :'proc' and r.status = 'pending'), 'An overlapping answer adds the new line once; the changed amount waits for approval');
select tests.ok((select bool_and(published_at is null) from public.residual_lines where processor_id = :'proc') and exists (select 1 from public.residual_lines l join public.residual_imports i on i.id = l.import_id where i.source = 'api' and l.processor_id = :'proc'), 'A line from the API is not published on its own');

\echo --- By API first, then the file ---
select pg_temp.as_(:'owner');
select public.start_feed_run(:'prog', :'before') as run \gset
select pg_temp.as_('');
select public.feed_settle(:'run', pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"p","amount":30},{"row":3,"mid":"002","source_line_id":"q","amount":20}]')) \g /dev/null
select pg_temp.as_(:'staff');
select public.import_statement('before.csv', repeat('2', 64), 'Feed Pay', :'before', '[{"row":2,"mid":"001","amount":30},{"row":3,"mid":"002","amount":20}]', '{"headers":["MID","Line ID","Net Residual"]}') as r \gset
select pg_temp.as_('');
select tests.ok((:'r'::jsonb ->> 'inserted')::int = 0 and (:'r'::jsonb ->> 'duplicates')::int = 2 and (select sum(original_amount) from public.residual_lines where processor_id = :'proc' and period = :'before' and not voided) = 50, '[X13] The file after the API, even without line IDs: nothing twice');
select pg_temp.as_(:'staff');
select public.import_statement('named.csv', repeat('4', 64), 'Feed Pay', :'before', '[{"row":2,"mid":"001","source_line_id":"p","amount":30}]', format('{"headers":["MID","Line ID","Net Residual"],"partial":true,"program_id":"%s","source":"api"}', :'prog')::jsonb) as r \gset
select pg_temp.as_('');
select tests.ok(:'r'::jsonb ->> 'status' = 'ok' and (:'r'::jsonb ->> 'duplicates')::int = 1 and (select source = 'file' from public.residual_imports where file_name = 'named.csv'), 'A file for the same program keeps its own columns, and an upload cannot pass itself off as a pull');

\echo --- A run counts once, also after a restore ---
update public.processor_feeds set next_try_at = now() - interval '1 minute';
select public.feed_claim() ->> 'run' as run \gset
select tests.ok(public.feed_claim() is null, 'Two jobs at the same time: the second gets nothing');
select pg_temp.as_(:'owner');
select tests.ok(tests.error_of(format('select public.start_feed_run(%L, %L)', :'prog', :'month')) like 'A pull is already running%', '"Fetch now" does not run next to the schedule');
select pg_temp.as_('');
-- The copy was made halfway: its time has passed and nobody reports back.
update public.feed_runs set lease_until = now() - interval '1 minute' where id = :'run';
select public.feed_claim() is null as none \gset
select tests.ok(:'none' and (select outcome = 'failed' from public.feed_runs where id = :'run') and (select status = 'failing' and next_try_at > now() from public.processor_feeds where program_id = :'prog') and pg_temp.lines(:'proc') = '5/207.00', 'A pull cut off halfway saved nothing and is closed first; the next try waits');
select tests.ok((public.feed_settle(:'run', pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"late","amount":999}]')) ->> 'again')::boolean and pg_temp.lines(:'proc') = '5/207.00', 'An answer that comes in after that is not saved');
select pg_temp.go(pg_temp.rows_('[]')) \g /dev/null
select tests.ok(public.feed_claim() is null and (select status = 'ok' and next_try_at > now() from public.processor_feeds where program_id = :'prog'), 'After a finished pull the job does not fetch again until it is due');

\echo --- Access expired [V10] ---
select last_ok_at as good from public.processor_feeds where program_id = :'prog' \gset
select count(*) as mails from public.outbox_messages \gset
select pg_temp.go('{"outcome":"expired","message":"The processor refused our access (401)."}') \g /dev/null
select tests.ok((select status = 'expired' and last_ok_at = :'good' and next_try_at > now() + interval '23 hours' from public.processor_feeds where program_id = :'prog') and public.feed_claim() is null, 'Refused access: marked, the last good pull stays, and it is not tried again before tomorrow');
select tests.ok((select count(*) = 1 and bool_and(audience = 'owner' and detail like '%Until it works: Ask Sam for the monthly file%') from public.alerts where kind = 'feed_access' and resolved_at is null), 'One alert to the owner, with the written fallback');
select pg_temp.go('{"outcome":"expired","message":"The processor refused our access (401)."}') \g /dev/null
select tests.ok((select count(*) from public.alerts where kind = 'feed_access') = 1 and (select count(*) from public.outbox_messages) - :mails = (select count(distinct email) from public.profiles where active and email <> '' and (role = 'owner' or id = (select backup_person from public.ops_settings where id))), 'The retry the next day does not alert or mail again');
select pg_temp.as_(:'staff');
select public.import_statement('fallback.csv', repeat('3', 64), 'Feed Pay', :'month', '[{"row":2,"mid":"002","source_line_id":"z","amount":5}]', '{"headers":["MID","Line ID","Net Residual"],"partial":true}') ->> 'inserted' as n \gset
select pg_temp.as_(:'owner');
select public.start_feed_run(:'prog', :'month') as run \gset
select pg_temp.as_('');
select public.feed_settle(:'run', pg_temp.rows_('[]')) \g /dev/null
select tests.ok(:n = 1 and pg_temp.held(:'prog') = 0 and (select status from public.processor_feeds where program_id = :'prog') = 'ok', 'The file still works meanwhile; "Fetch now" tries at once and success closes the alert');

\echo --- Too many calls [V10] ---
select pg_temp.go('{"outcome":"limited","message":"The processor asked us to slow down (429).","retry_after":7200}') \g /dev/null
select tests.ok((select status = 'limited' and next_try_at = now() + interval '2 hours' from public.processor_feeds where program_id = :'prog') and pg_temp.held(:'prog') = 0, 'The wait the processor asks for is kept, without an alert');
select pg_temp.as_(:'owner');
select public.save_feed(:'prog', pg_temp.conf()) \g /dev/null
select tests.ok(tests.error_of(format('select public.start_feed_run(%L, %L)', :'prog', :'month')) like 'The processor asked us to wait%' and tests.error_of(format('select public.feed_test_settings(%L)', :'prog')) like 'The processor asked us to wait%', 'Neither a click nor saving the settings gets around the wait');
select pg_temp.as_('');
select pg_temp.go('{"outcome":"limited","message":"429"}') \g /dev/null
select tests.ok((select next_try_at = now() + interval '30 minutes' from public.processor_feeds where program_id = :'prog'), 'Without a given time the wait doubles');
update public.processor_feeds set failing_since = now() - interval '25 hours' where program_id = :'prog';
select pg_temp.go('{"outcome":"failed","message":"The processor did not answer."}') \g /dev/null
select tests.ok(pg_temp.held(:'prog') = 1, 'After a day without an answer there is one alert');
select pg_temp.go(pg_temp.rows_('[]')) \g /dev/null

\echo --- Changed layout and unreadable rows [V10] ---
create temp table was as select pg_temp.lines(:'proc') v;
select tests.ok(pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"n","amount":11}]', '["id","mid","net","bonus"]')) ->> 'outcome' = 'held', 'A new field holds the pull');
select pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"n","amount":12}]', '["id","mid","net","bonus"]')) \g /dev/null
select tests.ok(pg_temp.lines(:'proc') = (select v from was) and (select count(*) from public.statement_exceptions where processor_id = :'proc' and kind = 'layout_change' and status = 'open') = 1 and pg_temp.held(:'prog') = 1, 'Nothing is saved, and trying again asks one question and gives one alert');
select pg_temp.as_(:'owner');
select public.approve_layout(:'proc', '{id,mid,net,bonus}', '{}', 'dollars', 'Bonus is extra', :'prog', 'api') \g /dev/null
select pg_temp.as_('');
select tests.ok((select next_try_at <= now() from public.processor_feeds where program_id = :'prog') and not exists (select 1 from public.statement_exceptions where processor_id = :'proc' and kind = 'layout_change' and status = 'open')
  and (select headers from public.import_layouts where processor_id = :'proc' and program_id is null and source = 'file' and active) = '{"line id",mid,"net residual"}', 'After approval the next pull runs at once; the file layout is untouched');
select tests.ok(pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"n","amount":12}]', '["id","mid","net","bonus"]')) ->> 'outcome' = 'done' and pg_temp.held(:'prog') = 0, 'And the rows come in');
select pg_temp.go('{"outcome":"held","message":"1 value(s) cannot be read (row 4: no MID). Nothing was saved."}') \g /dev/null
select tests.ok((select status = 'held' and problem like '%row 4%' from public.processor_feeds where program_id = :'prog') and pg_temp.held(:'prog') = 1, 'Rows that cannot be read hold the pull with the reason');
select pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"002","source_line_id":"n","amount":12}]', '["id","mid","net","bonus"]')) \g /dev/null
select tests.ok(exists (select 1 from public.alerts where dedupe_key = 'feed-rejected:' || :'prog' and resolved_at is null and title like '%left out 1 row%'), 'A row the import rejects is not silent');

\echo --- The owner stays in charge ---
update public.residual_imports set voided_at = now(), void_reason = 'test' where processor_id = :'proc' and source = 'api' and period = :'month';
update public.processor_feeds set next_try_at = now() - interval '1 minute';
select tests.ok(public.feed_claim() is null, 'A voided pull is not brought back by the schedule');
select pg_temp.as_(:'owner');
select public.start_feed_run(:'prog', :'month') as run \gset
select public.save_feed(:'prog', pg_temp.conf('{"fields":{"mid":"mid","amount":"gross"}}')) \g /dev/null
select pg_temp.as_('');
select tests.ok(public.feed_settle(:'run', pg_temp.rows_('[{"row":2,"mid":"001","amount":1}]')) ->> 'outcome' = 'dropped', 'Settings changed during a pull: its answer is not used');
insert into public.period_locks (period, note) values (:'month', 'Closed');
select pg_temp.as_(:'owner');
select tests.ok(tests.error_of(format('select public.start_feed_run(%L, %L)', :'prog', :'month')) like '%is closed.', 'A closed month is not fetched');
select pg_temp.as_('');
delete from public.period_locks where period = :'month';
update public.residual_imports set voided_at = null, void_reason = null where processor_id = :'proc' and source = 'api';
update public.processor_feeds set next_try_at = now() - interval '1 minute';
set local role service_role; set local request.jwt.claims = '{"role":"service_role"}';
select public.feed_claim() ->> 'run' as run \gset
select public.feed_payload(:'run') ->> 'url' as url \gset
select public.feed_settle(:'run', pg_temp.rows_('[{"row":2,"mid":"001","source_line_id":"srv","amount":1}]', '["id","mid","net","bonus"]')) \g /dev/null
select pg_temp.as_('');
select tests.ok(:'url' like 'https://%' and (select outcome = 'done' and message like '%1 new line(s)%question(s) under Exceptions.' from public.feed_runs where id = :'run') and exists (select 1 from public.residual_lines where processor_id = :'proc' and original_amount = 1 and published_at is null), 'The server''s own role can do a whole pull, and it is not published');
update public.processor_feeds set enabled = false where program_id = :'prog';

\echo --- A private program ---
select pg_temp.as_(:'owner');
select public.set_connection_route(:'dark', 'api', 'live', 'confirmed', 35, 'Own login') \g /dev/null
select public.save_feed(:'dark', pg_temp.conf('{"url":"https://dark.example/r"}')) \g /dev/null
select pg_temp.as_('');
select pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"D01","source_line_id":"d1","amount":400},{"row":3,"mid":"D99","source_line_id":"d2","dba_name":"Dark unknown","amount":60}]')) \g /dev/null
select pg_temp.go(pg_temp.rows_('[{"row":2,"mid":"D01","source_line_id":"d1","amount":400}]', '["dark_field","id","mid","net"]')) \g /dev/null
select tests.ok((select status from public.processor_feeds where program_id = :'dark') = 'held' and (select count(*) = 1 and bool_and(audience = 'private') from public.alerts where kind = 'feed_access' and resolved_at is null and right(dedupe_key, 36) = :'dark')
  and not exists (select 1 from public.outbox_messages where concat(subject, body) ilike '%dark%'), 'Its alert goes to the designated owner only and no mail names it');
select pg_temp.as_(:'staff');
select tests.ok((select count(*) from public.feed_status() where program_id = :'prog') = 1 and not exists (select 1 from public.feed_status() where program_id = :'dark') and (select count(*) from public.processor_feeds) + (select count(*) from public.feed_runs) = 0, 'Staff see the state of open programs only, and no settings');
select tests.ok(not exists (select 1 from public.residual_imports where program_id = :'dark') and not exists (select 1 from public.residual_lines where mid in ('D01', 'D99')) and not exists (select 1 from public.import_layouts where program_id = :'dark')
  and not exists (select 1 from public.statement_exceptions where mid = 'D99' or details::text like '%dark_field%') and not exists (select 1 from public.alerts where concat(title, detail) ilike '%dark%'), 'No import, line, layout, question or alert of the private program reaches staff');
select tests.ok(not exists (select 1 from public.audit_log where concat(old_data, new_data) ~ 'dark_field|dark\.example|D99' or (new_data ->> 'program_id' = :'dark')), 'Nor does its history');
select pg_temp.as_(:'admin2');
select tests.ok(not exists (select 1 from public.feed_status() where program_id = :'dark') and tests.error_of(format('select public.start_feed_run(%L, %L)', :'dark', :'month')) like 'Only the owner%' and tests.error_of(format($q$select public.approve_layout(%L, '{x}', '{}', 'dollars', 'Guess', %L, 'api')$q$, :'proc', :'dark')) like 'Only the owner%', 'Another administrator cannot see, start or approve it');
select pg_temp.as_('');
update public.programs set owner_only = false where id = :'dark';
update public.processor_feeds set next_try_at = now() - interval '1 minute' where program_id = :'dark';
select public.feed_settle((public.feed_claim() ->> 'run')::uuid, '{"outcome":"expired","message":"401"}') \g /dev/null
update public.programs set owner_only = true where id = :'dark';
select public.feed_claim() \g /dev/null
select tests.ok((select bool_and(audience = 'private') from public.alerts where kind = 'feed_access' and right(dedupe_key, 36) = :'dark'), 'A program that becomes private takes its earlier alerts along');
rollback;
