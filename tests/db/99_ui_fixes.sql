-- One device, one register entry. Rolled back.
\set ON_ERROR_STOP on
\pset tuples_only on
begin;
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set add 'insert into public.terminals (serial, status) values (%L, ''stock'')'

\echo --- Serial numbers ---
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format(:'add', 'UI-Fix-100')) is null, 'Staff can register a new device');
select tests.ok(tests.error_of(format(:'add', 'UI-Fix-100')) like '%terminals_serial_idx%', 'The same serial number is refused');
select tests.ok(tests.error_of(format(:'add', 'ui-fix-100')) like '%terminals_serial_idx%', 'Small letters do not make it another device');
select tests.ok(tests.error_of(format(:'add', 'UI-Fix-101')) is null, 'A different serial number is fine');

\echo --- The migration stops when the register already holds one twice ---
reset role; set local request.jwt.claims = '';
drop index public.terminals_serial_idx;
insert into public.terminals (serial, status) values ('ui-fix-100', 'stock');
\set migration `cat supabase/migrations/20261224000006_ui_fixes.sql`
select tests.ok(tests.error_of(:'migration') like '%ui-fix-100 (2 times)%', 'It names the serial number');
update public.terminals set serial = 'ui-fix-102' where serial = 'ui-fix-100';
select tests.ok(tests.error_of(:'migration') is null, 'With the copy gone it runs');
select tests.ok(exists (select 1 from pg_indexes where indexname = 'terminals_serial_idx' and indexdef like 'CREATE UNIQUE%'), 'and the rule is back');
rollback;
