-- Who sees which document [DS03] and corrections of a request that is out [DS08]. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000032","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_admin2 00000000-0000-4000-a000-000000000032
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values (:'u_admin2', 'admin3@example.com', '{"role":"owner","full_name":"Ada Admin"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('Sign Open', 'open');
select id as p_open from public.processors where name = 'Sign Open' \gset
select id as g_open from public.programs where processor_id = :'p_open' limit 1 \gset
insert into public.merchants (mid, dba_name, processor_id, program_id, status) values ('SV-1', 'Sign Bakery', :'p_open', :'g_open', 'active') returning id as m1 \gset
insert into public.ds_templates (name, kind, external_id, sensitive, needs_company_signer) values ('SV agreement', 'processing_agreement', 'sv-1', true, true) returning id as t1 \gset
insert into public.ds_templates (name, kind, external_id, sensitive, fields) values ('SV guarantee', 'guarantee', 'sv-2', true, '[{"key":"limit","label":"Limit"}]') returning id as t2 \gset
insert into public.ds_templates (name, kind, external_id, sensitive) values ('SV form', 'custom', 'sv-3', false) returning id as t3 \gset
update public.ds_settings set environment = 'sandbox', enabled = true, account_ref = 'acct-sv', allowance = 100, used = 0, warn_at = 0, period_start = '2032-01-01', overage_approved_until = null;
-- people: [name, role, order, documents]
create function pg_temp.pack(p_docs uuid[], p_people jsonb, p_x jsonb default '{}') returns uuid language sql as $$ select public.ds_save(jsonb_build_object('title', 'SV secret title', 'link_kind', 'merchant', 'link_id', (select id from public.merchants where mid = 'SV-1'), 'expires_on', current_date + 30,
  'documents', (select jsonb_agg(jsonb_build_object('template_id', d, 'title', 'Doc ' || n, 'prefill', jsonb_build_object('limit', 'L' || n)) order by n) from unnest(p_docs) with ordinality u(d, n)),
  'recipients', (select jsonb_agg(jsonb_build_object('name', x ->> 0, 'email', lower(split_part(x ->> 0, ' ', 1)) || '@example.com', 'role', x ->> 1, 'routing', x ->> 2, 'documents', x -> 3)) from jsonb_array_elements(p_people) x)) || p_x) $$;
create function pg_temp.parts(p_id uuid) returns text language sql as $$ select string_agg(p.position || ':' || array_to_string(p.documents, ',') || '/' || (select string_agg(split_part(r.name, ' ', 1), ',' order by r.position) from public.ds_part_people x join public.ds_recipients r on r.envelope_id = x.envelope_id and r.position = x.position where x.part_id = p.id) || case when p.waits_for <> '{}' then ' after ' || array_to_string(p.waits_for, ',') else '' end, ' | ' order by p.position) from public.ds_parts p where p.envelope_id = p_id $$;
create function pg_temp.states(p_id uuid) returns text language sql as $$ select e.status || ' = ' || string_agg(p.status, ',' order by p.position) from public.ds_envelopes e join public.ds_parts p on p.envelope_id = e.id where e.id = p_id group by e.status $$;
create function pg_temp.part(p_id uuid, n int) returns uuid language sql as $$ select id from public.ds_parts where envelope_id = p_id and position = n $$;
-- Approve and reserve, as the designated owner. The steps after it run as the server.
create function pg_temp.go(p_id uuid) returns jsonb language plpgsql as $$ begin
  if public.ds_submit(p_id) = 'pending_approval' then perform public.ds_approve(p_id, public.ds_hash(p_id)); end if;
  return public.ds_begin_send(p_id, public.ds_hash(p_id)); end $$;
create function pg_temp.ev(p_ext text, p_event text, p_who text default null, p_key text default null) returns text language sql as $$ select public.ds_event(p_ext, 'acct-sv', 'sandbox', coalesce(p_key, p_event || ':' || coalesce(p_who, '')), p_event, now(), p_who) $$;
create function pg_temp.vault(p_name text) returns uuid language sql as $$
  with d as (insert into public.vault_documents (kind, file_name, mime, size_bytes, sha256, merchant_id) select 'other', p_name, 'application/pdf', 200, md5(p_name), id from public.merchants where mid = 'SV-1' returning id)
  select id from d $$;
create function pg_temp.used() returns int language sql security definer as $$ select used from public.ds_settings $$;
grant execute on all functions in schema pg_temp to public;
\set two_owners '[["Olga Owner","signer","1",[1,3]],["Pat Partner","guarantor","1",[2]],["Vera Company","company_signer","2",[1,2,3]]]'

\echo --- The split: one envelope for each group of people [DS03] ---
set local role authenticated; set local request.jwt.claims = :'staff';
select pg_temp.pack(array[:'t1', :'t2', :'t3']::uuid[], :'two_owners') as a \gset
select tests.ok(pg_temp.parts(:'a') = '1:1,3/Olga,Vera | 2:2/Pat,Vera' and pg_temp.part(:'a', 1) = :'a', 'Two owners and a countersigner become two envelopes, each with only its own people');
select tests.ok((select documents is null from public.ds_recipients where envelope_id = :'a' and position = 3) and public.ds_problems(:'a') = '{}', 'Someone who sees everything is stored that way, and nothing stands in the way');
select pg_temp.pack(array[:'t1', :'t2']::uuid[], '[["Olga Owner","signer","1"],["Vera Company","company_signer","2"]]') as whole \gset
select tests.ok(pg_temp.parts(:'whole') = '1:1,2/Olga,Vera', 'When everyone sees everything it stays one envelope');
select pg_temp.pack(array[:'t2', :'t3']::uuid[], '[["Olga Owner","signer","1",[1]],["Pat Partner","signer","2",[2]],["Vera Company","company_signer","3"]]') as ord \gset
select tests.ok(pg_temp.parts(:'ord') = '1:1/Olga,Vera | 2:2/Pat,Vera after 1', 'Order between people who share no document: the second envelope waits for the first');
select pg_temp.pack(array[:'t2', :'t3']::uuid[], '[["Olga Owner","signer","1",[1]],["Pat Partner","signer","2",[2]],["Sam Side","signer","1",[2]],["Tom Third","signer","2",[1]]]') as knot \gset
select tests.ok(array_to_string(public.ds_problems(:'knot'), ';') like '%order cannot be kept%' and tests.error_of(format('select public.ds_submit(%L)', :'knot')) like '%order cannot be kept%', 'An order that cannot be kept is refused, not ignored');
select pg_temp.pack(array[:'t1', :'t2']::uuid[], '[["Olga Owner","signer","1",[2]],["Vera Company","company_signer","2",[2]],["Cora Copy","copy","1",[1]],["Nina None","signer","1",[]]]') as bad \gset
select tests.ok((select v like '%Nina None sees none%' and v like '%Doc 1: nobody who signs may see it%' and v like '%Doc 1: the company has to sign%' from array_to_string(public.ds_problems(:'bad'), '; ') v), 'A person without a document, a document without a signer and a missing company signature are named');
select tests.ok(tests.error_of(format($q$select pg_temp.pack(array[%L]::uuid[], '[["Olga Owner","signer","1",[1,4]]]')$q$, :'t3')) like '%documents of this package%', 'A document that is not in the package cannot be chosen');

\echo --- Approval, allowance and sending [DS03, DS06, DS11] ---
select tests.ok(public.ds_submit(:'a') = 'pending_approval', 'The whole package waits for one approval');
select public.ds_hash(:'a') as h \gset
select pg_temp.pack(array[:'t1', :'t2', :'t3']::uuid[], '[["Olga Owner","signer","1"],["Pat Partner","guarantor","1",[2]],["Vera Company","company_signer","2",[1,2,3]]]', jsonb_build_object('id', :'a')) \g /dev/null
select tests.ok(public.ds_hash(:'a') <> :'h' and (select status from public.ds_envelopes where id = :'a') = 'draft', 'Letting someone see one more document is a change that needs a new approval');
select pg_temp.pack(array[:'t1', :'t2', :'t3']::uuid[], :'two_owners', jsonb_build_object('id', :'a')) \g /dev/null
select tests.ok(public.ds_hash(:'a') = :'h', 'The same package has the same fingerprint again');
reset role; update public.ds_settings set allowance = 11, used = 10; set local role authenticated;
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select pg_temp.go(%L)', :'a')) like '%needs 2 envelopes and the allowance has 1 left%', 'Two envelopes do not fit in an allowance of one');
reset role; update public.ds_settings set overage_approved_until = current_date + 1; set local role authenticated;
select pg_temp.go(:'a');
select tests.ok(pg_temp.states(:'a') = 'sending = sending,sending' and pg_temp.used() = 12, 'With the extra approved, both are reserved and both are counted');
reset role; set local request.jwt.claims = '';
update public.ds_settings set allowance = 100, used = 10, overage_approved_until = null;
select tests.ok((select p ->> 'ref' like 'DS-%-2' and p ->> 'title' = 'Doc 2' and p::text not like '%Olga%' and p::text not like '%Doc 1%' and p::text not like '%secret title%' and jsonb_array_length(p -> 'documents') = 1 from (select public.ds_payload(pg_temp.part(:'a', 2)) p) x), 'What goes to one envelope holds nothing of the others, not even in its subject');

\echo --- A half-sent package [DS03, DS07] ---
select public.ds_sent(pg_temp.part(:'a', 1), 'a-1'); select public.ds_sent(pg_temp.part(:'a', 2), null, 'Template not found', true);
select tests.ok(pg_temp.states(:'a') = 'partly_sent = sent,planned' and pg_temp.used() = 9, 'One went out and one was refused: the package says so and one is given back');
update public.ds_envelopes set send_started_at = now() - interval '1 hour' where id = :'a';
select public.run_work_monitors() \g /dev/null
select tests.ok((select count(*) from public.follow_ups where issue_key = 'sign:' || :'a' || ':partly_sent' and status = 'open') = 1, 'A half-sent package becomes one follow-up');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format('select pg_temp.pack(array[%L]::uuid[], %L, jsonb_build_object(%L, %L))', :'t3', '[["Olga Owner","signer","1"]]', 'id', :'a')) like '%already sent%', 'It can no longer be edited');
select public.ds_begin_send(:'a', public.ds_hash(:'a'));
select tests.ok(pg_temp.states(:'a') = 'sending = sent,sending' and pg_temp.used() = 10 and (select external_id from public.ds_parts where id = :'a') = 'a-1', 'Sending the rest reserves only the envelope that is missing');
select tests.ok(public.ds_begin_send(:'a', public.ds_hash(:'a')) ->> 'go' = 'false', 'A second click sends nothing');
reset role; set local request.jwt.claims = '';
select public.ds_sent(pg_temp.part(:'a', 2), null, 'timeout', false);
select tests.ok(pg_temp.states(:'a') = 'sending = sent,sending' and (select status_note from public.ds_envelopes where id = :'a') like 'Envelope 2: No clear answer%', 'An unclear answer keeps that envelope closed and names it');
select public.ds_sent(pg_temp.part(:'a', 2), 'a-2'); select public.ds_sent(pg_temp.part(:'a', 1), 'a-9');
select tests.ok(pg_temp.states(:'a') = 'sent = sent,sent' and (select external_id from public.ds_parts where id = :'a') = 'a-1', 'Found: both are out, and the first is untouched');

\echo --- Complete only when every envelope is [DS03, DS10] ---
select pg_temp.ev('a-1', 'signed', '1', 'same'); select pg_temp.ev('a-2', 'signed', '2', 'same');
select tests.ok(pg_temp.ev('a-1', 'signed', '1', 'same') = 'duplicate' and pg_temp.states(:'a') = 'partly_signed = partly_signed,partly_signed' and (select string_agg(status, ',' order by position) from public.ds_recipients where envelope_id = :'a') = 'signed,signed,waiting', 'The same key counts once in each envelope');
select tests.ok(pg_temp.ev('a-2', 'signed', '1') = 'unknown_recipient' and pg_temp.ev('a-2', 'completed', 'olga@example.com') = 'unknown_recipient', 'Someone outside an envelope never becomes a signer of it');
select pg_temp.ev('a-1', 'signed', '3'); select pg_temp.ev('a-1', 'completed');
select tests.ok(pg_temp.states(:'a') = 'partly_signed = completed,partly_signed' and (select filing = 'none' and completed_at is null from public.ds_envelopes where id = :'a') and (select status from public.ds_recipients where envelope_id = :'a' and position = 3) = 'viewed', 'One envelope complete: the package is still pending, and so is the countersigner');
select pg_temp.vault('sv1') as v1, pg_temp.vault('sv2') as v2, pg_temp.vault('sv3') as v3, pg_temp.vault('svc1') as c1, pg_temp.vault('svc2') as c2 \gset
insert into public.vault_blobs (document_id, key_id, iv, tag, ciphertext) select x, 'k', 'i', 't', 'c' from unnest(array[:'v1', :'v2', :'v3', :'c1', :'c2']::uuid[]) x;
create function pg_temp.f(p_part text, p_pos int, p_doc uuid) returns jsonb language sql as $$ select jsonb_build_object('part', p_part, 'position', p_pos, 'vault_document_id', p_doc, 'sha256', (select sha256 from public.vault_documents where id = p_doc)) $$;
select tests.ok(tests.error_of(format('select public.ds_filed(%L, jsonb_build_array(pg_temp.f(%L, 1, %L), pg_temp.f(%L, 2, %L), pg_temp.f(%L, 0, %L)))', :'a', 'document', :'v1', 'document', :'v2', 'certificate', :'c1')) like '%document is missing%', 'A document of another envelope is not accepted as this one''s');
select public.ds_filed(:'a', jsonb_build_array(pg_temp.f('document', 1, :'v1'), pg_temp.f('document', 3, :'v3'), pg_temp.f('certificate', 0, :'c1')));
select pg_temp.ev('a-2', 'signed', '3'); select pg_temp.ev('a-2', 'completed');
select tests.ok(pg_temp.states(:'a') = 'completed = completed,completed' and (select filing from public.ds_envelopes where id = :'a') = 'waiting' and not exists (select 1 from public.alerts where dedupe_key = 'ds-done:' || :'a'), 'Signed by everyone, one envelope still to be filed');
select public.ds_filed(pg_temp.part(:'a', 2), jsonb_build_array(pg_temp.f('document', 2, :'v2'), pg_temp.f('certificate', 0, :'c2')));
select tests.ok((select filing from public.ds_envelopes where id = :'a') = 'filed' and (select array_agg(vault_document_id order by position) = array[:'v1', :'v2', :'v3']::uuid[] from public.ds_documents where envelope_id = :'a') and (select array_agg(certificate_id order by position) = array[:'c1', :'c2']::uuid[] from public.ds_parts where envelope_id = :'a')
  and (select count(*) from public.alerts where dedupe_key = 'ds-done:' || :'a') = 1, 'Every document and both certificates are filed, then the package is');

\echo --- Order across envelopes [DS03] ---
set local role authenticated; set local request.jwt.claims = :'owner';
select pg_temp.used() as u0 \gset
select pg_temp.go(:'ord');
select tests.ok(pg_temp.states(:'ord') = 'sending = sending,waiting' and pg_temp.used() = :u0 + 2, 'The later envelope is held back, and already counted');
reset role; set local request.jwt.claims = '';
select public.ds_sent(:'ord', null, 'Bad request', true);
select tests.ok(pg_temp.states(:'ord') = 'ready = planned,planned' and pg_temp.used() = :u0, 'When the first is refused nothing stays reserved');
set local role authenticated; set local request.jwt.claims = :'owner'; select public.ds_begin_send(:'ord', public.ds_hash(:'ord')); reset role; set local request.jwt.claims = '';
select public.ds_sent(:'ord', 'o-1'); select pg_temp.ev('o-1', 'signed', '1');
select tests.ok(not exists (select public.ds_next()) and pg_temp.states(:'ord') = 'partly_signed = partly_signed,waiting', 'It does not go out while the first is only partly signed');
select pg_temp.ev('o-1', 'signed', '3'); select pg_temp.ev('o-1', 'completed');
select tests.ok((select array_agg(x) from public.ds_next() x) = array[pg_temp.part(:'ord', 2)] and not exists (select public.ds_next()) and pg_temp.used() = :u0 + 2, 'After the first is complete it is taken once, without counting it again');
select public.ds_sent(pg_temp.part(:'ord', 2), 'o-2');
set local role authenticated; set local request.jwt.claims = :'owner';
select pg_temp.pack(array[:'t2', :'t3']::uuid[], '[["Olga Owner","signer","1",[1]],["Pat Partner","signer","2",[2]]]') as late \gset
select pg_temp.go(:'late') \g /dev/null
reset role; set local request.jwt.claims = '';
select public.ds_sent(:'late', 'l-1'); select pg_temp.ev('l-1', 'signed', '1'); select pg_temp.ev('l-1', 'completed'); update public.ds_envelopes set expires_on = current_date - 1 where id = :'late';
select tests.ok(not exists (select public.ds_next()) and pg_temp.states(:'late') = 'expired = completed,expired' and pg_temp.used() = :u0 + 3, 'A turn that comes after the expiry date is not sent and not counted');

\echo --- Correcting a pending request [DS08] ---
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.ds_change(%L, '{"kind":"person"}')$q$, :'ord')) like '%do not have permission%', 'Staff need the right to send');
reset role; insert into public.module_grants (profile_id, module, action, reason) values (:'u_staff', 'documents', 'send', 'Test'); set local role authenticated;
create function pg_temp.fix(p_id uuid, p_pos int, p_name text, p_email text) returns jsonb language sql as $$ select public.ds_change(p_id, jsonb_build_object('kind', 'person', 'position', p_pos, 'name', p_name, 'email', p_email, 'reason', 'Typo in the address')) $$;
select tests.ok(tests.error_of(format($q$select pg_temp.fix(%L, 1, 'Olga O', 'olga2@example.com')$q$, :'ord')) like '%already signed%', 'Someone who has signed cannot be changed');
select tests.ok(tests.error_of(format($q$select pg_temp.fix(%L, 2, 'Pat P', 'patexample.com')$q$, :'ord')) like '%valid email%' and tests.error_of(format($q$select pg_temp.fix(%L, 2, 'Pat P', 'vera@example.com')$q$, :'ord')) like '%share one email%' and tests.error_of(format($q$select public.ds_change(%L, '{"kind":"person","position":2,"name":"Pat P","email":"p@example.com"}')$q$, :'ord')) like '%reason%', 'A bad address, someone else''s address or no reason is refused');
select tests.ok(tests.error_of(format($q$select pg_temp.fix(%L, 3, 'V V', 'v@example.com')$q$, :'a')) like '%completed agreement stays%' and tests.error_of(format($q$select public.ds_change(%L, '{"kind":"expiry","expires_on":"2040-01-01","reason":"Longer please"}')$q$, :'a')) like '%completed agreement stays%', 'A completed agreement cannot be corrected');
select pg_temp.fix(:'ord', 2, 'Pat Partner', 'patrick@example.com') as c \gset
select (:'c')::jsonb ->> 'id' as cid \gset
select tests.ok((:'c')::jsonb ->> 'go' = 'false' and (select email from public.ds_recipients where envelope_id = :'ord' and position = 2) = 'pat@example.com', 'On an agreement that needed approval the correction waits for approval too, and nothing changes yet');
select tests.ok(tests.error_of(format('select public.ds_decide_change(%s, true)', :'cid')) like '%designated owner%' and tests.error_of(format($q$select pg_temp.fix(%L, 3, 'Vera C', 'vera@example.com')$q$, :'ord')) like '%still open%', 'Staff cannot approve it, and a second correction has to wait');
set local request.jwt.claims = :'admin2';
select tests.ok(tests.error_of(format('select public.ds_decide_change(%s, true)', :'cid')) like '%designated owner%', 'Another administrator cannot approve it either');
set local request.jwt.claims = :'owner';
select tests.ok(public.ds_decide_change(:cid, true) ->> 'go' = 'true' and tests.error_of(format('select public.ds_decide_change(%s, true)', :'cid')) like '%already decided%', 'The designated owner approves it, once');
select tests.ok(tests.error_of(format('select public.ds_change_done(%s, %L)', :'cid', '{2}')) is not null and tests.error_of('select public.ds_next()') is not null, 'The steps of the server are not callable from a browser');
reset role; set local request.jwt.claims = '';
select public.ds_change_done(:cid, '{}', 'socket closed', false);
select tests.ok((select status = 'sending' and note like 'No clear answer%' from public.ds_changes where id = :cid) and (select email from public.ds_recipients where envelope_id = :'ord' and position = 2) = 'pat@example.com', 'An unclear answer leaves the correction open and the old address in place');
update public.ds_changes set started_at = now() - interval '1 hour' where id = :cid; select public.run_work_monitors() \g /dev/null
select tests.ok((select count(*) from public.follow_ups where issue_key = 'sign:' || :'ord' || ':unclear' and status = 'open') = 1, 'and after half an hour it is a follow-up');
select pg_temp.ev('o-2', 'undelivered', '2');
select public.ds_change_done(:cid, '{2}');
select tests.ok((select email = 'patrick@example.com' and status = 'sent' from public.ds_recipients where envelope_id = :'ord' and position = 2) and pg_temp.states(:'ord') = 'partly_signed = completed,sent', 'Confirmed: the new address counts and the undelivered mark is gone');
select pg_temp.ev('o-2', 'delivered', '2');
select tests.ok((select recipient from public.ds_events where envelope_id = :'ord' and part = 2 and event = 'delivered') = 'patrick@example.com' and (select recipient from public.ds_events where envelope_id = :'ord' and part = 2 and event = 'undelivered') = 'pat@example.com', 'The history keeps what happened under which address');
select tests.ok((select string_agg(event, ',' order by id) from public.ds_events where envelope_id = :'ord' and event like 'correct%') = 'correction_requested,correction_approved,corrected' and (select detail like '%pat@example.com becomes%Reason: Typo%' and actor = :'u_staff' from public.ds_events where envelope_id = :'ord' and event = 'correction_requested'), 'Who asked, why, who approved and when it was done are in the history');
set local role authenticated; set local request.jwt.claims = :'staff';
select pg_temp.fix(:'ord', 2, 'Pat P', 'patrick@example.com') ->> 'id' as cid2 \gset
select tests.ok(public.ds_decide_change(:cid2, false) ->> 'go' = 'false' and (select name from public.ds_recipients where envelope_id = :'ord' and position = 2) = 'Pat Partner', 'The person who asked can take it back');

-- A package that needs no approval, half sent and then corrected.
select pg_temp.pack(array[:'t3', :'t3']::uuid[], '[["Olga Owner","signer","1",[1]],["Pat Partner","signer","1",[2]]]') as q \gset
select pg_temp.go(:'q') \g /dev/null
reset role; set local request.jwt.claims = '';
select public.ds_sent(:'q', 'q-1'); select public.ds_sent(pg_temp.part(:'q', 2), null, 'Refused', true);
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(public.ds_change(:'q', jsonb_build_object('kind', 'expiry', 'expires_on', current_date + 60, 'reason', 'Client is away')) ->> 'go' = 'true', 'Without an approval rule someone who may send can correct it directly');
select tests.ok(tests.error_of(format('select public.ds_begin_send(%L, public.ds_hash(%L))', :'q', :'q')) like '%correction is still open%', 'The rest waits until the correction is settled');
reset role; set local request.jwt.claims = '';
select public.ds_change_done((select max(id) from public.ds_changes where envelope_id = :'q'), '{1}');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select expires_on = current_date + 60 from public.ds_envelopes where id = :'q') and public.ds_begin_send(:'q', public.ds_hash(:'q')) ->> 'go' = 'true', 'Then the rest goes out with the new date');

\echo --- Voiding a half-signed package [DS08] ---
reset role; set local request.jwt.claims = '';
select public.ds_sent(pg_temp.part(:'q', 2), 'q-2'); select pg_temp.ev('q-1', 'signed', '1'); select pg_temp.ev('q-1', 'completed');
set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.ds_authorize(%L, 'void', 'Wrong terms')$q$, :'q')) like '%designated owner%', 'Staff cannot void');
select pg_temp.pack(array[:'t3']::uuid[], '[["Pat Partner","signer","1"]]', jsonb_build_object('replaces_id', :'q')) as q2 \gset
select tests.ok(tests.error_of(format('select pg_temp.go(%L)', :'q2')) like '%Void it first%', 'A corrected package cannot go out while the old one can still be signed');
set local request.jwt.claims = :'owner';
select tests.ok((select jsonb_array_length(x -> 'parts') = 1 and x -> 'parts' -> 0 ->> 'external_id' = 'q-2' from (select public.ds_authorize(:'q', 'void', 'Wrong terms') x) y), 'Only the envelope that is still open is voided');
select tests.ok(pg_temp.states(:'q') = 'partly_signed = completed,sent' and tests.error_of(format($q$select public.ds_authorize(%L, 'resend', null)$q$, :'q')) is not null and tests.error_of(format($q$select public.ds_change(%L, '{"kind":"expiry","expires_on":"2040-01-01","reason":"Longer please"}')$q$, :'q')) is not null, 'Until DocuSign confirms it counts as open, but it is not reminded or corrected any more');
reset role; set local request.jwt.claims = '';
select pg_temp.ev('q-2', 'voided'); select public.ds_filed(:'q', jsonb_build_array(pg_temp.f('document', 1, :'v1'), pg_temp.f('certificate', 0, :'c1')));
select tests.ok(pg_temp.states(:'q') = 'voided = completed,voided' and (select filing from public.ds_parts where id = :'q') = 'filed' and pg_temp.ev('q-1', 'voided') = 'recorded' and (select status from public.ds_parts where id = :'q') = 'completed', 'What was signed by everyone stays signed and is filed; the package is voided');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format($q$select public.ds_authorize(%L, 'void', 'Once more')$q$, :'q')) like '%completed agreement stays%', 'There is nothing left to void');
select tests.ok(pg_temp.go(:'q2') ->> 'go' = 'true', 'Now the corrected package can go out');

select pg_temp.pack(array[:'t2', :'t3', :'t1']::uuid[], '[["Olga Owner","signer","1",[1]],["Pat Partner","signer","2",[2]],["Vera Company","company_signer","1",[3]],["Sam Side","signer","1",[3]]]') as w \gset
select pg_temp.used() as u1 \gset
select pg_temp.go(:'w') \g /dev/null
select tests.ok(pg_temp.states(:'w') = 'sending = sending,waiting,sending' and pg_temp.used() = :u1 + 3, 'Three envelopes, one waiting for its turn');
reset role; set local request.jwt.claims = ''; select public.ds_sent(:'w', 'w-1'); set local role authenticated; set local request.jwt.claims = :'owner';
select public.ds_authorize(:'w', 'void', 'Wrong terms') \g /dev/null
select tests.ok(pg_temp.states(:'w') = 'voided = sent,voided,sending' and pg_temp.used() = :u1 + 2, 'Voiding stops the waiting one at once and gives it back');
reset role; set local request.jwt.claims = '';
select public.ds_sent(pg_temp.part(:'w', 3), null, 'DocuSign has no record of this send.', true); select public.ds_next();
select tests.ok(pg_temp.states(:'w') = 'voided = sent,voided,voided' and pg_temp.used() = :u1 + 1, 'The unclear one turns out not to have gone: it is not sent again');

\echo --- Packages from before [DS03] ---
insert into public.ds_envelopes (environment, title, link_kind, link_id, expires_on, status, external_id, filing, sensitive) select 'sandbox', 'Old ' || s, 'merchant', :'m1', current_date + 9, s, case when s <> 'ready' and s <> 'sending' then 'old-' || s end, case when s = 'completed' then 'filed' else 'none' end, false
  from unnest(array['ready', 'sending', 'partly_signed', 'completed', 'voided']) s;
insert into public.ds_documents (envelope_id, position, template_id, title) select id, 1, :'t3', 'D' from public.ds_envelopes where title like 'Old %';
insert into public.ds_recipients (envelope_id, position, name, email, status) select id, 1, 'Olga Owner', 'olga@example.com', case when status in ('partly_signed', 'completed') then 'signed' else 'waiting' end from public.ds_envelopes where title like 'Old %'
  union all select id, 2, 'Pat Partner', 'pat@example.com', case when status = 'completed' then 'signed' else 'waiting' end from public.ds_envelopes where title like 'Old %';
insert into public.ds_events (envelope_id, event_key, event, happened_at) select id, 'old-key', 'signed', now() from public.ds_envelopes where title = 'Old partly_signed';
delete from public.ds_parts where envelope_id not in (select id from public.ds_envelopes where title like 'Old %'); delete from public.ds_changes; delete from public.ds_envelopes where title not like 'Old %' and id not in (select envelope_id from public.ds_events) and id not in (select replaces_id from public.ds_envelopes where replaces_id is not null);
-- The very statement of the migration, run on packages as the live system has them.
\set block `sed -n '/^-- Existing packages/,/^end \$\$;/p' supabase/migrations/20261225000002_signing_views.sql`
:block
select tests.ok((select string_agg(p.status || ':' || p.filing || ':' || (p.id = e.id) || ':' || coalesce(p.external_id, '-'), ' ' order by e.status) from public.ds_envelopes e join public.ds_parts p on p.envelope_id = e.id where e.title like 'Old %')
  = 'completed:filed:true:old-completed partly_signed:none:true:old-partly_signed planned:none:true:- sending:none:true:- voided:none:true:old-voided', 'Every package from before is one envelope with its old id and state');
select tests.ok(pg_temp.ev('old-partly_signed', 'signed', '2', 'old-key') = 'duplicate', 'A message that was counted before the change is not counted again');
select pg_temp.ev('old-partly_signed', 'signed', 'pat@example.com'); select pg_temp.ev('old-partly_signed', 'completed');
select public.ds_sent((select id from public.ds_envelopes where title = 'Old sending'), 'old-found');
select tests.ok((select string_agg(status, ',' order by title) from public.ds_envelopes where title in ('Old partly_signed', 'Old sending')) = 'completed,sent', 'One that was half signed completes, and one that was unclear is settled');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok(public.ds_begin_send(id, public.ds_hash(id)) ->> 'go' = 'true', 'and one that was ready is sent') from public.ds_envelopes where title = 'Old ready';

\echo --- Who may see the new records ---
reset role; update public.module_grants set revoked_at = now() where profile_id = :'u_staff' and module = 'documents' and revoked_at is null; set local role authenticated; set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.ds_parts) + (select count(*) from public.ds_part_people) + (select count(*) from public.ds_changes) = 0, 'Without the documents module none of it is visible');
reset role; insert into public.module_grants (profile_id, module, action, reason) values (:'u_staff', 'documents', 'view', 'Test'); update public.ds_envelopes set private = true where title = 'Old ready'; set local role authenticated;
select tests.ok((select count(*) from public.ds_parts p join public.ds_part_people x on x.part_id = p.id) > 0 and not exists (select 1 from public.ds_parts p where p.id not in (select id from public.ds_envelopes)) , 'With it, only the envelopes of packages the person can see');
select tests.ok(tests.error_of('update public.ds_parts set status = ''completed''') is not null and tests.error_of('update public.ds_changes set status = ''done''') is not null and tests.error_of(format('select public.ds_split(%L)', :'a')) is not null, 'Nobody writes to them directly');
rollback;
\echo Signing views passed
