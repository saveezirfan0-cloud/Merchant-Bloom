-- Security fixes from the app review. Rolled back.
\set ON_ERROR_STOP on
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\pset tuples_only on
begin;
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set second '{"sub":"00000000-0000-4000-a000-0000000000f9","role":"authenticated","aal":"aal2"}'
insert into auth.users (id, email, raw_app_meta_data) values ('00000000-0000-4000-a000-0000000000f9', 'second.owner@example.com', '{"role":"owner"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';

\echo --- Reset links ---
select $$insert into public.invitations (kind, email, profile_id, token_hash, expires_at) values ('reset', 'x@example.com', %L, repeat('%s', 64), now() + interval '2 hours')$$ as link \gset
set local role authenticated; set local request.jwt.claims = :'second';
select tests.ok(public.is_owner() and not public.is_designated_owner(), 'The second owner is an ordinary owner');
select tests.ok(tests.error_of(format(:'link', :'u_owner', 'a')) like '%row-level security%', 'An ordinary owner cannot make a reset link for the designated owner');
select tests.ok(tests.error_of(format(:'link', :'u_staff', 'b')) is null, 'An ordinary owner can still make one for staff');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format(:'link', :'u_owner', 'c')) is null, 'The designated owner can make their own');

\echo --- Drafts and their cost ---
reset role; set local request.jwt.claims = '';
insert into public.cases (kind, subject, assigned_to, due_at) values ('support', 'Cost test', :'u_staff', now() + interval '1 day') returning id as c \gset
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(public.case_visible(:'c') and tests.blocked(format($$insert into public.ai_drafts (case_id, provider, body, cost_usd) values (%L, 'anthropic', 'x', 99999)$$, :'c')), 'Staff cannot write a draft or its cost');
reset role; set local request.jwt.claims = '';
select tests.ok(tests.error_of(format($$insert into public.ai_drafts (case_id, provider, body, cost_usd) values (%L, 'anthropic', 'x', -1)$$, :'c')) like '%ai_drafts_cost_check%', 'A cost below zero is refused even from the server');

\echo --- Sealing stops after five tries ---
insert into public.agreement_templates (name, version, body) values ('Seal test', 1, 'A plain agreement text for the seal test.') returning id as tpl \gset
insert into public.signing_envelopes (template_id, template_version, title, merchant_id, body, body_sha256, signer_name, signer_email, signer_legal_name, status)
  select :'tpl', 1, 'Seal test', (select id from public.merchants order by mid limit 1), 'A plain agreement text for the seal test.', repeat('a', 64), 'Erin East', 'erin@example.com', 'East Deli LLC', 'signed' returning id as env \gset
select tests.ok((select bool_and(public.begin_seal(:'env')) from generate_series(1, 5)) and not exists (select 1 from public.alerts where dedupe_key = 'seal:' || :'env'), 'Five tries, no alert yet');
select tests.ok(not public.begin_seal(:'env') and not public.begin_seal(:'env'), 'No sixth try');
select tests.ok((select count(*) from public.alerts where dedupe_key = 'seal:' || :'env' and audience in ('owner', 'private') and resolved_at is null) = 1, 'The owner is told once');
update public.signing_envelopes set status = 'voided' where id = :'env';
select tests.ok(not exists (select 1 from public.alerts where dedupe_key = 'seal:' || :'env' and resolved_at is null), 'Voiding or sealing it clears the alert');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.blocked(format('select public.begin_seal(%L)', :'env')), 'Only the server counts tries');

\echo --- A message set aside ---
reset role; set local request.jwt.claims = '';
insert into public.mailbox_accounts (address, provider) values ('fix@example.com', 'gmail') returning id as box \gset
select public.ingest_mail(:'box', '[{"message_id":"gmail:1","thread_key":"gmail:1","from_email":"unknown","subject":"A message could not be read","auth_ok":false,"unread":true}]', null) \g /dev/null
select tests.ok((select match_status = 'unverified' and merchant_id is null and case_id is not null from public.mailbox_messages where message_id = 'gmail:1') and (select checkpoint is null from public.mailbox_accounts where id = :'box'), 'It opens a case for a person and leaves the checkpoint alone');
rollback;
