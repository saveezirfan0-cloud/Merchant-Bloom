-- V6.6.1 sessions: an ended session loses access at once, through the API as well. Rolled back.
\set ON_ERROR_STOP on
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_isoa 00000000-0000-4000-a000-000000000003
\pset tuples_only on
begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
select extract(epoch from now() - interval '10 minutes')::bigint as old_iat, extract(epoch from now() + interval '1 minute')::bigint as new_iat \gset
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
select json_build_object('sub', :'u_staff', 'role', 'authenticated', 'aal', 'aal2', 'iat', :old_iat) as staff_old, json_build_object('sub', :'u_staff', 'role', 'authenticated', 'aal', 'aal2', 'iat', :new_iat) as staff_new,
       json_build_object('sub', :'u_isoa', 'role', 'authenticated', 'aal', 'aal2', 'iat', :old_iat) as iso_old \gset
\echo --- Ending sessions [U62-17] ---
set local role authenticated; set local request.jwt.claims = :'staff_old';
select tests.ok(public.is_staff() and (select count(*) from public.merchants) > 0, 'Staff work normally before');
select tests.error_of($$select public.end_sessions('00000000-0000-4000-a000-000000000003', 'no reason to')$$) as e \gset
select tests.ok(:'e' like '%Only the owner%', 'Staff cannot sign anyone out');
set local request.jwt.claims = :'iso_old';
select tests.ok((select count(*) from public.partner_merchants) > 0, 'The ISO sees its accounts before');
set local request.jwt.claims = :'owner';
select public.end_sessions(:'u_staff', 'Lost laptop');
select public.end_sessions(:'u_isoa', 'Lost laptop');
set local request.jwt.claims = :'staff_old';
select tests.ok(not public.is_staff() and (select count(*) from public.merchants) = 0 and (select count(*) from public.contacts) = 0, 'The old staff token reads nothing');
set local request.jwt.claims = :'iso_old';
select tests.ok((select count(*) from public.partner_merchants) = 0 and (select count(*) from public.residual_lines) = 0 and (select count(*) from public.iso_partners) = 0, 'The old ISO token reads nothing');
set local request.jwt.claims = :'staff_new';
select tests.ok(public.is_staff() and (select count(*) from public.merchants) > 0, 'Signing in again works');
\echo --- Only the owners own close action can close a partner [U60-07] ---
select id as iso from public.iso_partners order by name limit 1 \gset
insert into public.partner_details (partner_id, partner_kind, phone) values (:'iso', 'iso', '555-0100');
update public.partner_details set phone = '555-0101' where partner_id = :'iso';
select tests.error_of($$update public.partner_details set closed_on = current_date$$) as e \gset
select tests.ok(:'e' like '%permission denied%', 'Staff can edit the address but not the closing date');
reset role;
select tests.ok((select count(*) = 2 from public.audit_log where action = 'sessions_ended'), 'Both are in the audit log');
rollback;
