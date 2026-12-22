-- =============================================================================
-- Longer scenarios: several rules at once, as they happen in a real month.
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set iso_a '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set refr '{"sub":"00000000-0000-4000-a000-000000000021","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002

begin;
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('OpenRail', 'open'), ('DarkRail', 'locked');
select id as op from public.processors where name = 'OpenRail' \gset
select id as dk from public.processors where name = 'DarkRail' \gset
select id as alpha from public.iso_partners where code = 'ALPHA' \gset

\echo '--- Same name, two locations [X02] ---'
insert into public.merchants (mid, dba_name, processor, iso_partner_id, status, assigned_to) values ('990001', 'Twin Cafe', 'OpenRail', :'alpha', 'active', :'u_staff');
insert into public.merchants (mid, dba_name, processor, house_approved, status) values ('990002', 'Twin Cafe', 'OpenRail', true, 'active');
insert into public.tasks (title, assigned_to, due_on, merchant_id) select 'Visit Twin Cafe East', :'u_staff', current_date + 3, id from public.merchants where mid = '990001';
set local role authenticated; set local request.jwt.claims = :'iso_a';
select tests.ok((select array_agg(mid) from public.partner_merchants where dba_name = 'Twin Cafe') = '{990001}', '[X02] The partner finds only its own location of the same name');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) = 2 and count(distinct id) = 2 from public.merchants where dba_name = 'Twin Cafe') and (select assigned_to = :'u_staff' and due_on = current_date + 3 from public.tasks where title = 'Visit Twin Cafe East'),
  '[X02] Both locations stay separate records; the next person and deadline are recorded');

\echo '--- 36 months of history [N09] ---'
set local request.jwt.claims = :'owner';
insert into public.migration_batches (name, source) values ('Three years', 'Old tracker');
select id as mb from public.migration_batches where name = 'Three years' \gset
reset role; set local request.jwt.claims = '{}';
select public.import_statement('h' || n || '.csv', md5(n::text) || md5('h' || n), 'OpenRail', (date '2023-01-01' + make_interval(months => n))::date,
  jsonb_build_array(jsonb_build_object('mid', '990001', 'source_line_id', 'HA' || n, 'amount', 100 + n), jsonb_build_object('mid', '990002', 'source_line_id', 'HB' || n, 'amount', 50)), '{}') from generate_series(0, 35) n \g /dev/null
insert into public.migration_items (batch_id, processor_id, period, source_file, source_rows, source_total, import_id)
  select :'mb', :'op', i.period, i.file_name, 2, 150 + substr(i.file_name, 2, length(i.file_name) - 5)::int, i.id from public.residual_imports i where i.processor_id = :'op';
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select count(*) = 36 and bool_and(status = 'matched') and sum(crm_total) = 36 * 150 + 630 from public.migration_inventory(:'mb')), '[N09] 36 months load, stay readable and match their sources');
insert into public.legacy_totals (batch_id, kind, processor_id, period, key, amount) select :'mb', 'mid', :'op', p, k, a from (values (date '2025-11-01', '990001', 134), ('2025-11-01', '990002', 50), ('2025-12-01', '990001', 135), ('2025-12-01', '990002', 49)) v(p, k, a);
insert into public.legacy_totals (batch_id, kind, processor_id, period, key, amount) values (:'mb', 'cash', :'op', '2025-11-01', 'total', 0), (:'mb', 'cash', :'op', '2025-12-01', 'total', 0);
insert into public.legacy_totals (batch_id, kind, period, key, amount) select :'mb', 'partner', p, 'ALPHA', public.payee_earnings('iso', :'alpha', p) from unnest(array[date '2025-11-01', '2025-12-01']) p;
select tests.ok(public.accept_parallel_close(:'mb', '2025-11-01', 'Matches the tracker') = 0 and tests.error_of(format($q$select public.accept_parallel_close(%L, '2025-12-01', 'okay')$q$, :'mb')) like '%1 difference%',
  '[N09] Two months are compared by MID: one matches, the other reports its $1 gap');

\echo '--- An employee on an open and a protected account [F07] ---'
insert into public.merchants (mid, dba_name, processor, house_approved, status) values ('990101', 'Shadow Shop', 'DarkRail', true, 'active');
insert into public.split_rules (name, merchant_id, effective_from) select 'Twin West', id, '2034-01-01' from public.merchants where mid = '990002';
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) select id, 1, 'staff', :'u_staff', 10, 'remainder' from public.split_rules where name = 'Twin West';
select public.import_statement('f7a.csv', repeat('7', 63) || 'a', 'OpenRail', '2034-01-01', '[{"mid":"990002","source_line_id":"S1","amount":100}]', '{"partial":true}'),
       public.import_statement('f7b.csv', repeat('7', 63) || 'b', 'DarkRail', '2034-01-01', '[{"mid":"990101","source_line_id":"S2","amount":1000}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'op', '2034-01-01'), public.publish_period(:'dk', '2034-01-01') \g /dev/null
select public.allocate_period(:'op', '2034-01-01'), public.allocate_period(:'dk', '2034-01-01') \g /dev/null
select public.close_payee_period('staff', :'u_staff', '2034-01-01') \g /dev/null
select tests.ok((select retained from public.owner_profit('2034-01-01', '2034-01-31') where month = '2034-01-01') = 1090, '[F07] The owner sees both: 100 - 10 + 1,000');
set local request.jwt.claims = :'staff';
select tests.ok((select earned from public.my_commissions() where period = '2034-01-01') = 10 and not exists (select 1 from public.merchants where mid = '990101')
            and coalesce((select sum(original_amount) from public.residual_lines where period = '2034-01-01'), 0) = 100, '[F07] The employee sees 10 from the open account, nothing of the protected one and no total that hints at it');

\echo '--- First statement missing: salary runs, commission waits [F28] ---'
set local request.jwt.claims = :'owner';
insert into public.business_expenses (kind, incurred_on, amount, description) select 'salary', d, 900, 'Week salary' from unnest(array[date '2034-02-06', '2034-02-13']) d;
select tests.ok(tests.error_of($q$insert into public.business_expenses (kind, incurred_on, amount, description) values ('salary', '2034-02-13', 900, 'week salary')$q$) is not null
            and (select sum(amount) from public.business_expenses where incurred_on between '2034-02-01' and '2034-02-28') = 1800, '[F28] Salary is recorded once per week, also when the run is repeated');
select tests.ok(public.payee_earnings('staff', :'u_staff', '2034-02-01') = 0 and (public.build_payout_batch('2034-02-01', 'biweekly') ->> 'items')::int is not distinct from 0, '[F28] No statement: nothing to release');
select public.import_statement('f28.csv', repeat('7', 63) || 'c', 'OpenRail', '2034-02-01', '[{"mid":"990002","source_line_id":"S3","amount":200}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'op', '2034-02-01') \g /dev/null
select public.allocate_period(:'op', '2034-02-01'), public.allocate_period(:'op', '2034-02-01') \g /dev/null
select public.close_payee_period('staff', :'u_staff', '2034-02-01') \g /dev/null
create temp table b1 as select public.build_payout_batch('2034-02-01', 'biweekly') r;
create temp table b2 as select public.build_payout_batch('2034-02-01', 'monthly') r;
select tests.ok((select count(*) = 1 and sum(amount) = 20 from public.payout_items where payee_id = :'u_staff' and period = '2034-02-01') and (select (r ->> 'already_in_another_run')::int from b2) >= 1
            and tests.error_of(format('select public.release_payout_item(%s)', (select id from public.payout_items where payee_id = :'u_staff' and period = '2034-02-01'))) like '%approve%', '[F28] When it arrives the 20 appears once across both runs and still needs approval');

\echo '--- One referral on three kinds of account, another company does the service [F29] ---'
reset role; set local request.jwt.claims = '{}';
insert into public.referral_partners (name, code) values ('Three Ways', 'THREE');
select id as three from public.referral_partners where code = 'THREE' \gset
insert into auth.users (id, email, raw_app_meta_data) values ('00000000-0000-4000-a000-000000000021', 'three@example.com', '{"role":"referral","referral_partner_code":"THREE","full_name":"Three Ways"}');
insert into public.programs (processor_id, name) values (:'op', 'Low risk'), (:'op', 'Medium risk');
insert into public.merchants (mid, dba_name, processor, program_id, iso_partner_id, status) select '99020' || n, 'Risk ' || n, 'OpenRail', (select id from public.programs where processor_id = :'op' and name = r), :'alpha', 'active' from (values (1, 'Low risk'), (2, 'Medium risk')) v(n, r);
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select bool_and(owner_only) from public.programs where processor_id = :'op' and name like '% risk'), 'A new program starts hidden until the owner opens it');
update public.programs set owner_only = false where processor_id = :'op' and name like '% risk';
insert into public.split_rules (name, merchant_id, effective_from) select 'R ' || mid, id, '2034-03-01' from public.merchants where mid in ('990201', '990202', '990101');
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) select id, 1, 'referral', :'three', 10, 'original' from public.split_rules where name like 'R 990%';
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) select id, 2, 'iso', :'alpha', 20, 'original' from public.split_rules where name in ('R 990201', 'R 990202');
select public.import_statement('f29.csv', repeat('7', 63) || 'd', 'OpenRail', '2034-03-01', '[{"mid":"990201","source_line_id":"T1","amount":100},{"mid":"990202","source_line_id":"T2","amount":200}]', '{"partial":true}'),
       public.import_statement('f29b.csv', repeat('7', 63) || 'e', 'DarkRail', '2034-03-01', '[{"mid":"990101","source_line_id":"T3","amount":1000}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'op', '2034-03-01'), public.publish_period(:'dk', '2034-03-01') \g /dev/null
select public.allocate_period(:'op', '2034-03-01'), public.allocate_period(:'dk', '2034-03-01') \g /dev/null
select tests.ok(public.payee_earnings('referral', :'three', '2034-03-01') = 130 and public.payee_earnings('iso', :'alpha', '2034-03-01') = 60, '[F29] The referral earns on all three, the service partner only on its two');
set local request.jwt.claims = :'refr';
select tests.ok((select count(*) from public.merchants) + (select count(*) from public.residual_lines) + (select count(*) from public.line_allocations) + (select count(*) from public.processors) = 0, '[F29] The referral partner opens no merchant, statement line or provider');
set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.partner_merchants where mid in ('990201', '990202')) = 2 and not exists (select 1 from public.partner_merchants where mid = '990101') and not exists (select 1 from public.processors where name = 'DarkRail'), '[F29] The service partner sees its two accounts, not the protected one');

\echo '--- Status belongs to a program, not a provider [N33] ---'
set local request.jwt.claims = :'owner';
insert into public.programs (processor_id, name) values (:'op', 'Pending ACH');
insert into public.processors (name, visibility) values ('Prospect Pay', 'locked');
select public.set_connection_route((select id from public.programs where processor_id = :'op' and is_default), 'file', 'live', 'not_requested', 31, null) \g /dev/null
select public.set_connection_route((select g.id from public.programs g join public.processors p on p.id = g.processor_id where p.name = 'Prospect Pay'), 'file', 'prospect', 'not_requested', 31, null) \g /dev/null
select tests.ok((select string_agg(live_status, ',' order by processor, program) from public.connection_health() where program = 'Pending ACH' or processor = 'Prospect Pay' or program_id = (select id from public.programs where processor_id = :'op' and is_default)) in ('pending,live,prospect', 'live,pending,prospect')
            and not exists (select 1 from public.residual_lines l join public.programs g on g.id = l.program_id where g.name = 'Pending ACH'), '[N33] Card is live, bank debit pending, the other provider a prospect; no bank-debit income is assumed');

\echo '--- A feed and a person away at once [X26] ---'
create temp table routed as select id, processor_id, program_id from public.merchants;
create temp table sent as select count(*) n from public.outbox_messages where status = 'sent';
insert into public.staff_absences (profile_id, backup_to, starts_on, ends_on) values (:'u_staff', :'u_owner', current_date, current_date + 5);
select public.set_connection_route((select id from public.programs where processor_id = :'op' and is_default), 'file', 'pending', 'not_requested', 31, 'Download the file by hand') \g /dev/null
select tests.ok((select count(*) >= 2 and bool_and(alternate is not null) filter (where assignee is not null) and bool_or(fallback = 'Download the file by hand') from public.continuity_impact(:'op', :'u_staff')), '[X26] Affected accounts are listed with a named alternate and the manual way');
select public.run_monitors() \g /dev/null
select tests.ok(not exists (select 1 from routed r join public.merchants m using (id) where (m.processor_id, m.program_id) is distinct from (r.processor_id, r.program_id)) and (select count(*) from public.outbox_messages where status = 'sent') = (select n from sent), '[X26] Nothing is rerouted and nothing is sent outside');
rollback;
\echo 'Scenarios passed'
