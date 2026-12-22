-- =============================================================================
-- The brief's numbered financial scenarios, with the brief's own figures.
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002

begin;
create or replace function tests.steps(p text) returns jsonb language sql as $$ select jsonb_agg(jsonb_build_object('seq', n, 'payee_kind', split_part(x, ':', 1), 'payee_id', gen_random_uuid(), 'basis', split_part(x, ':', 2),
  'pct', case when split_part(x, ':', 2) = 'per_item' then 0 else split_part(x, ':', 3)::numeric end, 'rate', case when split_part(x, ':', 2) = 'per_item' then split_part(x, ':', 3)::numeric end)) from unnest(string_to_array(p, ' ')) with ordinality u(x, n) $$;
grant execute on function tests.steps(text) to authenticated;
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('FixPay', 'open'), ('StdPay', 'open'), ('PoolPay', 'open'), ('DarkPay', 'locked');
select id as fix from public.processors where name = 'FixPay' \gset
select id as std from public.processors where name = 'StdPay' \gset
select id as pool from public.processors where name = 'PoolPay' \gset
select id as dark from public.processors where name = 'DarkPay' \gset
update public.programs set fixed_payout = true where processor_id = :'fix';
insert into public.iso_partners (name, code, default_split_pct) values ('Partner P', 'PPP', 20), ('Partner Q', 'QQQ', 20);
select id as p from public.iso_partners where code = 'PPP' \gset
select id as q from public.iso_partners where code = 'QQQ' \gset
insert into public.referral_partners (name, code) values ('Outside Referrer', 'OUTR');
select id as outr from public.referral_partners where code = 'OUTR' \gset
insert into public.merchants (mid, dba_name, processor, iso_partner_id) values ('880001', 'Deal A', 'FixPay', :'p'), ('880002', 'Deal B', 'FixPay', :'p'), ('880003', 'Deal C', 'FixPay', :'p'),
  ('880011', 'Regular Plus', 'StdPay', :'p'), ('880012', 'Regular Minus', 'StdPay', :'p'), ('880013', 'Dated', 'StdPay', :'p'), ('880014', 'Leaver', 'StdPay', :'p'), ('880015', 'P Two', 'StdPay', :'p'), ('880016', 'Q One', 'StdPay', :'q');
insert into public.merchants (mid, dba_name, processor, house_approved) values ('880021', 'Pool A', 'PoolPay', true), ('880022', 'Pool B', 'PoolPay', true), ('880023', 'Pool C', 'PoolPay', true);
insert into public.programs (processor_id, name) values (:'pool', 'Other program');
insert into public.merchants (mid, dba_name, processor, program_id, house_approved) values ('880024', 'Other Shop', 'PoolPay', (select id from public.programs where processor_id = :'pool' and name = 'Other program'), true);
select id as da from public.merchants where mid = '880001' \gset
select id as db from public.merchants where mid = '880002' \gset
select id as dc from public.merchants where mid = '880003' \gset
select id as dated from public.merchants where mid = '880013' \gset
select id as leaver from public.merchants where mid = '880014' \gset
set local role authenticated; set local request.jwt.claims = :'owner';

set constraints all immediate;
\echo '--- Split arithmetic from pages 5, 12 and 14 ---'
select tests.ok((public.compute_split(5600, tests.steps('iso:per_item:0.40 iso:remainder:25 referral:remainder:10'), 2800) ->> 'retained')::numeric = 3024, '[F06] 5,600: fixed 1,120, ISO 1,120, referral 336, company keeps 3,024');
select tests.ok((public.compute_split(5600, tests.steps('iso:per_item:0.40 iso:remainder:25 referral:after_fixed:10'), 2800) ->> 'retained')::numeric = 2912, '[F06] Referral on the 4,480 pool instead: company keeps 2,912');
select tests.ok((public.compute_split(1000, tests.steps('iso:remainder:25 staff:remainder:10')) -> 'allocations') @> '[{"amount":250},{"amount":75}]', '[N25] 1,000 = 250 partner + 75 staff + 675 company');
select tests.ok((public.compute_split(1000, tests.steps('iso:remainder:20 staff:remainder:5')) ->> 'retained')::numeric = 760
            and (public.compute_split(-1000, tests.steps('iso:remainder:20 staff:remainder:5')) ->> 'retained')::numeric = -800, '[F25] Gain 200/40/760; loss -200/0/-800, nothing taken from staff');

select tests.ok((public.compute_split(5600, tests.steps('iso:per_item:0.40 iso:remainder:25'), 2800) ->> 'retained')::numeric = 3360, '[F21] Owner''s own account, no referral due: company keeps 3,360');
select tests.ok(public.compute_split(100, tests.steps('iso:original:60 staff:original:50')) @> '{"retained":-10,"over_allocated":true}', '[N14] 110 against 100 shows the loss of 10');

\echo '--- Fixed-payout program: no staff commission, one referrer, recorded terms ---'
insert into public.split_rules (name, merchant_id, effective_from) values ('Deal A', :'da', '2026-01-01'), ('Deal B', :'db', '2026-01-01');
select id as ra from public.split_rules where name = 'Deal A' \gset
select id as rb from public.split_rules where name = 'Deal B' \gset
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, rate, as_referrer) values
  (:'ra', 1, 'iso', :'p', 0, 'per_item', 0.40, false), (:'ra', 2, 'iso', :'p', 25, 'remainder', null, false), (:'ra', 3, 'referral', :'outr', 10, 'remainder', null, false),
  (:'rb', 1, 'iso', :'p', 0, 'per_item', 0.40, false), (:'rb', 2, 'iso', :'p', 25, 'remainder', null, false), (:'rb', 3, 'staff', :'u_staff', 10, 'remainder', null, true);
select tests.ok(tests.error_of(format('insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) values (%L, 4, ''staff'', %L, 5, ''remainder'')', :'rb', :'u_staff')) like '%no staff commission%', '[F19] A staff commission on a fixed-payout deal is refused');
select tests.ok(tests.error_of(format('insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, as_referrer) values (%L, 4, ''staff'', %L, 5, ''remainder'', true)', :'ra', :'u_staff')) like '%one referrer%', '[F08] No second referral payment on one account');
select tests.ok(tests.error_of(format('insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from) values ((select program_id from public.merchants where id = %L), ''staff'', %L, 0.1, ''2026-01-01'')', :'da', :'u_staff')) like '%no staff commission%', '[F15] No per-item staff rate in that program either');
update public.merchants set originated_by = :'u_staff' where id in (:'db', :'dc');
select public.import_statement('fx.csv', repeat('c', 63) || '1', 'FixPay', '2032-01-01', '[{"mid":"880001","source_line_id":"F1","amount":5600,"transactions":2800},{"mid":"880002","source_line_id":"F2","amount":5600,"transactions":2800},{"mid":"880003","source_line_id":"F3","amount":5600,"transactions":2800}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'fix', '2032-01-01') \g /dev/null
select public.allocate_period(:'fix', '2032-01-01') \g /dev/null
select public.allocate_period(:'fix', '2032-01-01') \g /dev/null
select tests.ok(public.payee_earnings('referral', :'outr', '2032-01-01') = 336 and public.payee_earnings('staff', :'u_staff', '2032-01-01') = 336, '[F08] Deal A pays the outside referrer 336; deal B pays the employee as referrer 336; a second run adds nothing');
select tests.ok((select count(*) from public.statement_exceptions where kind = 'missing_terms' and mid = '880003' and status = 'open') = 1 and public.payee_earnings('iso', :'p', '2032-01-01') = 4480, '[F20] An employee account without referral terms is held, and pays nobody meanwhile');
insert into public.business_expenses (kind, incurred_on, amount, description) values ('salary', '2032-01-10', 900, 'Week salary');
select tests.ok((select net from public.owner_profit('2032-01-01', '2032-01-31') where month = '2032-01-01') = 5148, '[F08] 3,024 + 3,024 - 900 salary = 5,148');
insert into public.split_rules (name, merchant_id, effective_from) values ('Deal C', :'dc', '2026-01-01');
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, as_referrer) select id, 1, 'staff', :'u_staff', 12, 'original', true from public.split_rules where name = 'Deal C';
select public.resolve_exception((select id from public.statement_exceptions where kind = 'missing_terms' and mid = '880003'), 'recheck', 'Terms signed') \g /dev/null
select public.allocate_period(:'fix', '2032-01-01') \g /dev/null
select tests.ok(public.payee_earnings('staff', :'u_staff', '2032-01-01') = 336 + 672, '[F24] Once the terms are recorded, recheck and apply pays that deal at its own rate');

\echo '--- Dated earnings: split by date, hold what has no date ---'
insert into public.split_rules (name, merchant_id, effective_from, effective_to) values ('First half', :'dated', '2026-01-01', '2032-01-15'), ('Second half', :'dated', '2032-01-16', null);
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) select id, 1, 'iso', :'q', case name when 'First half' then 40 else 30 end, 'remainder' from public.split_rules where name in ('First half', 'Second half');
insert into public.split_rules (name, merchant_id, effective_from) values ('Leaver', :'leaver', '2026-01-01');
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, ends_at) select id, 1, 'staff', :'u_staff', 5, 'remainder', '2032-01-20 12:00 America/New_York' from public.split_rules where name = 'Leaver';
select public.import_statement('dt.csv', repeat('c', 63) || '2', 'StdPay', '2032-01-01', '[{"mid":"880013","source_line_id":"D1","amount":100,"earned_at":"2032-01-10"},{"mid":"880013","source_line_id":"D2","amount":200,"earned_at":"01/20/2032"},
  {"mid":"880014","source_line_id":"L1","amount":100,"earned_at":"2032-01-20 11:59"},{"mid":"880014","source_line_id":"L2","amount":200,"earned_at":"2032-01-20 12:00"},{"mid":"880014","source_line_id":"L3","amount":50,"earned_at":"2032-01-20"},
  {"mid":"880013","source_line_id":"D3","amount":300},{"mid":"880013","source_line_id":"D4","amount":300,"earned_at":"2032-02-01"},
  {"mid":"880011","source_line_id":"R1","amount":1000},{"mid":"880012","source_line_id":"R2","amount":-1000}]', '{"partial":true}') as r \gset imp_
select tests.ok((:'imp_r'::jsonb ->> 'errors')::int = 1, 'A date outside the statement month is reported, not guessed');
select public.publish_period(:'std', '2032-01-01') \g /dev/null
select public.allocate_period(:'std', '2032-01-01') \g /dev/null
select tests.ok(public.payee_earnings('iso', :'q', '2032-01-01') = 100, '[X09] 100 at 40% + 200 at 30% = 100 earned with dates');
select tests.ok((select count(*) from public.statement_exceptions where kind = 'partial_month' and period = '2032-01-01' and status = 'open') = 2, '[X09] The undated line, and the day-only line on the leaving day, wait for review');
select tests.ok((select sum(a.amount) from public.line_allocations a join public.residual_lines l on l.id = a.residual_line_id where l.mid = '880014') = 5, '[F27] 5 earned before noon, zero from noon');
select tests.ok(not exists (select 1 from public.residual_lines l where l.source_line_id in ('D3', 'L3') and not l.held), 'A line a rule holds no longer pays the default split');

insert into public.split_rules (name, merchant_id, effective_from, effective_to) values ('Fixed 0.40', :'dated', '2032-02-01', '2032-02-10'), ('Fixed 0.60', :'dated', '2032-02-11', null);
select public.import_statement('rt.csv', repeat('c', 63) || '9', 'StdPay', '2032-02-01', '[{"mid":"880013","source_line_id":"G1","amount":2000,"transactions":1000,"earned_at":"2032-02-05"},{"mid":"880013","source_line_id":"G2","amount":3600,"transactions":1800,"earned_at":"2032-02-20"}]', '{"partial":true}') \g /dev/null
update public.split_rules set effective_to = '2032-01-31' where name = 'Second half';
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis, rate) select id, 1, 'iso', :'q', 0, 'per_item', right(name, 4)::numeric from public.split_rules where name like 'Fixed 0.%';
select public.publish_period(:'std', '2032-02-01'), public.allocate_period(:'std', '2032-02-01'), public.allocate_period(:'std', '2032-02-01') \g /dev/null
select tests.ok(public.payee_earnings('iso', :'q', '2032-02-01') = 1480, '[F14] 1,000 at 0.40 + 1,800 at 0.60 = 1,480 fixed, 4,120 left of 5,600; a second run adds nothing');

insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from, effective_to) select program_id, 'iso', :'q', 0.40, '2032-01-01', '2032-01-31' from public.merchants where mid = '880016';
insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from) select program_id, 'iso', :'q', 0.60, '2032-02-01' from public.merchants where mid = '880016';
select public.import_items(:'std', '[{"item":"R1","mid":"880016","status":"success","date":"2032-01-15"},{"item":"R1","mid":"880016","status":"reversed","date":"2032-02-15"}]') \g /dev/null
select tests.ok((select array_agg(amount order by amount) from public.item_payouts where payee_id = :'q') = '{-0.40,0.40}', '[F17] Reversed after the rate rose to 0.60: the original 0.40 is taken back once');

\echo '--- Partner losses: recovered from all their accounts, one partner at a time ---'
select public.import_statement('ls.csv', repeat('c', 63) || '3', 'StdPay', '2032-03-01', '[{"mid":"880012","source_line_id":"M1","amount":-1000}]', '{"partial":true}') \g /dev/null
select public.import_statement('l2.csv', repeat('c', 63) || '4', 'StdPay', '2032-04-01', '[{"mid":"880011","source_line_id":"A1","amount":350},{"mid":"880015","source_line_id":"A2","amount":900},{"mid":"880016","source_line_id":"A3","amount":450}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'std', '2032-03-01'), public.publish_period(:'std', '2032-04-01') \g /dev/null
select public.set_opening_balance('iso', x, '2032-03-01', 0) from unnest(array[:'p', :'q']::uuid[]) x \g /dev/null
select tests.ok(public.close_payee_period('iso', :'p', '2032-03-01') @> '{"earnings":-200,"payable":0,"carried_out":200}', '[F30] Loss share 200 is registered, nothing is debited');
select tests.ok(public.close_payee_period('iso', :'p', '2032-04-01') @> '{"earnings":250,"recovered":200,"carried_out":0,"payable":50}', '[F30] 70 + 180 earned: 200 recovered, 50 payable');
select tests.ok(public.close_payee_period('iso', :'q', '2032-04-01') @> '{"earnings":90,"recovered":0,"payable":90}', '[F30] The other partner is untouched: 90');
select tests.ok(tests.error_of(format('select public.close_payee_period(''iso'', %L, ''2032-04-01'')', :'p')) like '%already closed%', '[F32] The same recovery cannot run twice');
select public.import_statement('l3.csv', repeat('c', 63) || '5', 'StdPay', '2032-05-01', '[{"mid":"880012","source_line_id":"B1","amount":-1000}]', '{"partial":true}'), public.import_statement('l4.csv', repeat('c', 63) || '6', 'StdPay', '2032-06-01', '[{"mid":"880011","source_line_id":"C1","amount":350}]', '{"partial":true}'),
       public.import_statement('l5.csv', repeat('c', 63) || '7', 'StdPay', '2032-07-01', '[{"mid":"880011","source_line_id":"E1","amount":500}]', '{"partial":true}'), public.import_statement('l6.csv', repeat('c', 63) || '8', 'StdPay', '2032-08-01', '[{"mid":"880011","source_line_id":"G1","amount":250}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'std', g::date) from generate_series(date '2032-05-01', '2032-08-01', '1 month') g \g /dev/null
select public.close_payee_period('iso', :'p', '2032-05-01') \g /dev/null
select tests.ok(public.close_payee_period('iso', :'p', '2032-06-01') @> '{"earnings":70,"recovered":70,"carried_out":130,"payable":0}', '[F31] Only 70 earned: pay zero, 130 still owed');
select tests.ok(public.close_payee_period('iso', :'p', '2032-07-01') @> '{"recovered":100,"carried_out":30,"payable":0}' and public.close_payee_period('iso', :'p', '2032-08-01') @> '{"recovered":30,"carried_out":0,"payable":20}', '[N11] Then 100 earned leaves 30; then 50 earned pays 20');

\echo '--- A program that needs its own terms inherits nothing ---'
insert into public.programs (processor_id, name, needs_terms) values (:'std', 'ACH', true);
insert into public.merchants (mid, dba_name, processor, program_id, iso_partner_id) values ('880018', 'Bank Debit Shop', 'StdPay', (select id from public.programs where processor_id = :'std' and name = 'ACH'), :'q');
insert into public.split_rules (name, iso_partner_id, effective_from) values ('Partner wide', :'q', '2032-09-01');
insert into public.split_rule_steps (rule_id, seq, payee_kind, payee_id, pct, basis) select id, 1, 'iso', :'q', 35, 'remainder' from public.split_rules where name = 'Partner wide';
select public.import_statement('ach.csv', repeat('c', 62) || '10', 'StdPay', '2032-09-01', '[{"mid":"880018","source_line_id":"H1","amount":100},{"mid":"880016","source_line_id":"H2","amount":100}]', '{"partial":true}') \g /dev/null
select public.publish_period(:'std', '2032-09-01') \g /dev/null
select tests.ok(tests.error_of(format('select public.close_payee_period(''iso'', %L, ''2032-09-01'')', :'q')) like 'Apply the split rules%', '[N34] The statement cannot close before the rules are applied');
select public.allocate_period(:'std', '2032-09-01') \g /dev/null
select tests.ok(public.payee_earnings('iso', :'q', '2032-09-01') = 35 and exists (select 1 from public.statement_exceptions where kind = 'missing_terms' and mid = '880018' and status = 'open'),
  '[N34] Bank debit without its own terms is held: no partner-wide rule and no default split; the card account is paid');

\echo '--- Pooled cost, owner savings, unconfirmed method ---'
\set bands '[{"upto":1000,"rate":1.20},{"upto":2000,"rate":1.10},{"upto":null,"rate":1.00}]'
select program_id as prog from public.merchants where mid = '880021' \gset
insert into public.pricing_schedules (name, processor_id, program_id, mode, bands, reference_rate, effective_from) values ('Pool A terms', :'pool', :'prog', 'marginal', :'bands', 1.20, '2026-01-01'), ('Pool all volume', :'pool', :'prog', 'all_volume', :'bands', null, '2026-01-01'), ('Pool unknown', :'pool', :'prog', 'unconfirmed', '[]', null, '2026-01-01');
select id as sch from public.pricing_schedules where name = 'Pool A terms' \gset
select public.import_statement('po.csv', repeat('d', 63) || '1', 'PoolPay', '2032-01-01', '[{"mid":"880021","source_line_id":"P1","amount":10,"transactions":900},{"mid":"880022","source_line_id":"P2","amount":10,"transactions":800},{"mid":"880023","source_line_id":"P3","amount":10,"transactions":700},{"mid":"880024","source_line_id":"P4","amount":10,"transactions":250}]', '{"partial":true}'),
       public.import_statement('p2.csv', repeat('d', 63) || '2', 'PoolPay', '2032-02-01', '[{"mid":"880021","source_line_id":"P5","amount":10,"transactions":1001}]', '{"partial":true}') \g /dev/null
select tests.ok((select units = 2400 and cost = 2700 and savings = 180 from public.pooled_costs('2032-01-01', '2032-01-31') where schedule_id = :'sch'), '[F01] 900 + 800 + 700 pooled, the other program''s 250 left out: cost 2,700, saving 180');
select tests.ok((select array_agg(cost order by units desc) from public.pool_by_merchant(:'sch', '2032-01-01')) = '{1012.50,900.00,787.50}', '[F03] Shared by count: 1,012.50 / 900 / 787.50');
select tests.ok((select sum(units) = 3401 and sum(cost) = 3901.10 from public.pooled_costs('2032-01-01', '2032-02-28') where schedule_id = :'sch'), '[F11] January and February: 3,401 items, 3,901.10. Bands restart each month');
select tests.ok(public.schedule_cost(:'sch', 1001) = 1201.10 and public.tier_cost_all_volume(1001, :'bands') = 1101.10 and public.tier_cost_all_volume(1000, :'bands') = 1200, '[F18] 1,201.10 under the agreed terms; all-volume 1,101.10 is a preview (1,200 at 1,000 items)');
select tests.ok(public.schedule_cost(:'sch', 2400) - public.schedule_cost(:'sch', 2399) = 1, '[F12] Correcting 2,400 to 2,399 lowers the cost by 1');
select tests.ok((select cost from public.pooled_costs('2032-01-01', '2032-01-31') where schedule = 'Pool all volume') = 2400, '[N24] The same volume under all-volume terms costs 2,400; contracts are never pooled together');
select tests.ok((select cost is null and note like 'On hold%' from public.pooled_costs('2032-01-01', '2032-01-31') where schedule = 'Pool unknown') and tests.error_of('select public.schedule_cost((select id from public.pricing_schedules where name = ''Pool unknown''), 1001)') like '%not confirmed%', '[N36] An unconfirmed tier method holds the result');
select tests.ok(public.reference_split(:'sch', 2400, 5000, 20) @> '{"actual_net":2300,"basis":2120,"partner":424,"company":1876,"savings":180}', '[F22] Partner 424 on the reference basis, company 1,876 including the 180 saving, total 2,300');

\echo '--- Contract check: expected, statement, deposit ---'
insert into public.merchants (mid, dba_name, processor, house_approved) values ('880031', 'Upstream', 'DarkPay', true);
select public.import_statement('up.csv', repeat('e', 63) || '1', 'DarkPay', '2032-01-01', '[{"mid":"880031","source_line_id":"U1","amount":4760}]', '{"partial":true}'), public.import_statement('u2.csv', repeat('e', 63) || '2', 'DarkPay', '2032-02-01', '[{"mid":"880031","source_line_id":"U2","amount":5500}]', '{"partial":true}'),
       public.import_statement('u3.csv', repeat('e', 63) || '3', 'DarkPay', '2032-03-01', '[{"mid":"880031","source_line_id":"U3","amount":5600}]', '{"partial":true}') \g /dev/null
select public.import_deposits('DarkPay', '[{"reference":"DK3","amount":5650,"period":"2032-03-01","received_on":"2032-04-05"}]') \g /dev/null
select tests.ok((select status = 'unverified' and expected is null and total_gap is null from public.contract_check('2032-03-01') where processor = 'DarkPay'), '[F10] Statement and deposit alone stay unverified');
select public.save_expectation(:'dark', '2032-01-01', 9000, 1000, 70, 85, 'Fee report Jan'), public.save_expectation(:'dark', '2032-02-01', 9000, 1000, 70, 85, 'Fee report Feb'), public.save_expectation(:'dark', '2032-03-01', 9000, 1000, 70, 85, 'Fee report Mar') \g /dev/null
select tests.ok((select parent_share = 6800 and expected = 5600 and override = 1200 and calculation_gap = 840 from public.contract_check('2032-01-01') where processor = 'DarkPay'), '[F05] Base 8,000: parent 6,800, ours 5,600, override 1,200; a 4,760 statement is 840 short');
select tests.ok((select calculation_gap = 100 and deposited is null and cash_gap is null and total_gap is null and status = 'gap' from public.contract_check('2032-02-01') where processor = 'DarkPay'), '[N27] No deposit yet: unknown, not zero');
select public.import_deposits('DarkPay', '[{"reference":"DK1","amount":5000,"period":"2032-02-01","received_on":"2032-03-05"},{"reference":"DK2","amount":450,"period":"2032-02-01","received_on":"2032-03-06"}]') \g /dev/null
select tests.ok((select calculation_gap = 100 and cash_gap = 50 and total_gap = 150 from public.contract_check('2032-02-01') where processor = 'DarkPay'), '[F09] 100 calculation gap + 50 cash gap = 150');
select tests.ok((select cash_gap = -50 and status = 'gap' from public.contract_check('2032-03-01') where processor = 'DarkPay'), '[F10] With independent evidence, 50 too much cash is flagged');
select public.build_payout_batch('2032-02-01') \g /dev/null
select tests.ok(tests.error_of('select public.approve_payout_batch((select id from public.payout_batches where period = ''2032-02-01''))') like '%open gap%', '[F09] An open gap blocks payout approval');
select public.settle_contract_gap((select expectation_id from public.contract_check('2032-02-01') where processor = 'DarkPay'), 'Paid with March, checked with the payer') \g /dev/null
select tests.ok(tests.error_of('select public.approve_payout_batch((select id from public.payout_batches where period = ''2032-02-01''))') is null, 'A settled gap no longer blocks it');
set local request.jwt.claims = '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}';
select tests.ok(not exists (select 1 from public.contract_check('2032-01-01') where processor = 'DarkPay'), 'Without two-factor the private provider is absent');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of('select * from public.contract_check(''2032-01-01'')') is not null and tests.error_of('select * from public.pooled_costs(''2032-01-01'', ''2032-01-31'')') is not null and (select count(*) from public.contract_expectations) = 0
            and not exists (select 1 from public.pricing_schedules_view where name = 'Pool A terms'), '[F23] Staff cannot read contract terms, pooled volume, real tiers or savings');
select tests.ok(tests.error_of(format('update public.merchants set originated_by = %L where mid = ''880011''', :'u_staff')) like 'Only the owner%', 'Staff cannot name themselves as the referrer');

\echo '--- Statement total: one file per program, latest file each ---'
set local request.jwt.claims = :'owner';
select tests.ok((public.reconciliation(:'pool', '2032-01-01') ->> 'statement')::numeric = 40, 'One statement: its control total');
reset role;
insert into public.import_layouts (processor_id, program_id, version, headers) values (:'pool', (select id from public.programs where processor_id = :'pool' and name = 'Other program'), 90, '{x}');
insert into public.residual_imports (file_name, file_sha256, processor, processor_id, period, layout_id, control_total)
  select 'second.csv', repeat('f', 64), 'PoolPay', :'pool', '2032-01-01', id, 15 from public.import_layouts where version = 90;
set local role authenticated;
select tests.ok((public.reconciliation(:'pool', '2032-01-01') ->> 'statement')::numeric = 55, 'A second program''s file adds to the first instead of replacing it');

\echo '--- C1: accepted schedule against the first bills ---'
insert into public.comparisons (name, inputs, results) values ('Quote', '{}', '{}');
insert into public.bill_checks (comparison_id, schedule_name, period, volumes, expected, billed, bill_ref) select id, 'Schedule A', '2032-01-01', '{}', 300, 340, 'January bill, page 2' from public.comparisons where name = 'Quote';
select tests.ok((select difference = 40 from public.bill_checks), '[X17] Expected 300, billed 340: 40 above the quote, linked to the bill');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.bill_checks) = 0, 'Staff do not see bill checks');

\echo '--- C3: one quiet feed is one incident, then the merchants themselves ---'
reset role; set local request.jwt.claims = '{}';
insert into public.merchants (mid, dba_name, processor, status, house_approved) select 'Q' || lpad(n::text, 3, '0'), 'Quiet ' || n, 'FeedPay', 'active', true from generate_series(1, 20) n;
select id as feed from public.processors where name = 'FeedPay' \gset
update public.processors set visibility = 'open' where id = :'feed';
select public.import_statement('feed1.csv', repeat('e', 64), 'FeedPay', '2033-01-01', (select jsonb_agg(jsonb_build_object('mid', 'Q' || lpad(n::text, 3, '0'), 'source_line_id', 'J' || n, 'amount', 10, 'volume', 1000)) from generate_series(1, 20) n), '{}') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select count(*) = 1 and bool_and(kind = 'feed_incident') and max(note) like '20 of 20%' from public.activity_review('2033-02-01') where processor_id = :'feed'), '[X19] Twenty quiet accounts on one feed: one feed incident, no merchant alerts');
reset role; set local request.jwt.claims = '{}';
select public.import_statement('feed2.csv', repeat('d', 64), 'FeedPay', '2033-02-01', (select jsonb_agg(jsonb_build_object('mid', 'Q' || lpad(n::text, 3, '0'), 'source_line_id', 'F' || n, 'amount', 10, 'volume', 1000)) from generate_series(1, 19) n), '{}') \g /dev/null
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select count(*) = 1 and bool_and(kind = 'inactive' and mid = 'Q020') from public.activity_review('2033-02-01') where processor_id = :'feed'), '[X19] Once the feed is back, only the one merchant that is really quiet is listed');

\echo '--- Leaving: access ends, commission stops, signed shares continue ---'
set local request.jwt.claims = :'owner';
reset role; update public.split_rule_steps set ends_at = null where payee_kind = 'staff'; set local role authenticated;
select public.offboard_user(:'u_staff', :'u_owner', 'Resigned') \g /dev/null
select tests.ok((select bool_and((ends_at is not null) = (not as_referrer)) from public.split_rule_steps where payee_kind = 'staff' and payee_id = :'u_staff'), '[N13] Commission steps end with the job; signed referral shares do not');
select tests.ok(public.payee_earnings('staff', :'u_staff', '2032-01-01') = 336 + 672 + 5, '[N13] What was earned stays on record');
rollback;
\echo 'Acceptance figures passed'
