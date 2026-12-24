-- V6.6.1 directory, agent tree, permissions and protected assignments. Synthetic records only; everything is rolled back.
\set ON_ERROR_STOP on
\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set owner1 '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set isoa '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set isob '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\set admin2 '{"sub":"00000000-0000-4000-a000-000000000031","role":"authenticated","aal":"aal2"}'
\set newbie '{"sub":"00000000-0000-4000-a000-000000000032","role":"authenticated","aal":"aal2"}'
\set u_owner 00000000-0000-4000-a000-000000000001
\set u_staff 00000000-0000-4000-a000-000000000002
\set u_admin2 00000000-0000-4000-a000-000000000031
\set u_newbie 00000000-0000-4000-a000-000000000032
\pset tuples_only on
begin;
insert into auth.users (id, email, raw_app_meta_data) values
  (:'u_admin2', 'admin2@example.com', '{"role":"owner","full_name":"Ada Admin"}'),
  (:'u_newbie', 'newbie@example.com', '{"role":"staff","full_name":"Nia New"}');
update public.profiles set is_designated_owner = true where id = :'u_owner';
insert into public.processors (name, visibility) values ('V66 Open', 'open'), ('V66 Other', 'open'), ('V66 Hidden', 'locked');
select id as p_open from public.processors where name = 'V66 Open' \gset
select id as p_other from public.processors where name = 'V66 Other' \gset
select id as p_hidden from public.processors where name = 'V66 Hidden' \gset
insert into public.programs (processor_id, name, owner_only) values (:'p_open', 'V66 Second', false) returning id as g_second \gset
insert into public.iso_partners (name, code, default_split_pct) values ('V66 Sub', 'V66SUB', 40) returning id as sub \gset
insert into public.iso_partners (name, code, default_split_pct) values ('V66 Third', 'V66THR', 40) returning id as third \gset
insert into public.referral_partners (name, code) values ('V66 Ref', 'V66REF') returning id as ref \gset
select iso_partner_id as alpha from public.profiles where id = '00000000-0000-4000-a000-000000000003' \gset
select iso_partner_id as beta from public.profiles where id = '00000000-0000-4000-a000-000000000004' \gset

\echo --- Groups, entities, locations, accounts [U58-01, U60-03, U65-01, U63-06] ---
set local role authenticated; set local request.jwt.claims = :'owner';
insert into public.merchant_groups (name) values ('V66 Group') returning id as grp \gset
insert into public.legal_entities (legal_name) values ('V66 East LLC') returning id as east \gset
insert into public.legal_entities (legal_name) values ('V66 West LLC') returning id as west \gset
select public.set_relationship('entity_group', :'east', :'grp', '2026-01-01', 'Common ownership');
select public.set_relationship('entity_group', :'west', :'grp', '2026-01-01', 'Common ownership');
select public.create_site(:'east', '{"name":"Main St","street":"1 Main St","city":"Albany","state":"ny","postal_code":"12207","effective_from":"2026-01-01"}') ->> 'id' as s1 \gset
select public.create_site(:'west', '{"name":"Hill Rd","street":"9 Hill Rd","city":"Albany","postal_code":"12208","effective_from":"2026-01-01"}') ->> 'id' as s2 \gset
insert into public.merchants (mid, dba_name, processor_id, legal_entity_id, site_id, iso_partner_id, status) values ('001', 'V66 Corner Cafe', :'p_open', :'east', :'s1', :'alpha', 'active') returning id as m1 \gset
insert into public.merchants (mid, dba_name, processor_id, program_id, legal_entity_id, site_id, iso_partner_id, status) values ('001', 'V66 Corner Cafe 2', :'p_open', :'g_second', :'east', :'s1', :'alpha', 'active') returning id as m2 \gset
insert into public.merchants (mid, dba_name, processor_id, legal_entity_id, site_id, iso_partner_id, status) values ('001', 'V66 Corner Café Hill', :'p_other', :'west', :'s2', :'beta', 'active') returning id as m3 \gset
select tests.ok(:'m1' <> :'m2' and :'m2' <> :'m3', 'The same MID under three processor/program keys is three accounts');
select tests.ok(tests.error_of(format($q$insert into public.merchants (mid, dba_name, processor_id) values ('001', 'Again', %L)$q$, :'p_open')) like '%duplicate%', 'The same MID twice in one program is held');
insert into public.merchants (mid, dba_name, processor_id) values ('1', 'V66 One', :'p_open') returning id as m_one \gset
select tests.ok((select mid from public.merchants where id = :'m1') = '001' and :'m_one' <> :'m1', 'Leading zeros survive and 1 is not 001');
select tests.ok((select count(*) from public.relationship_periods where kind = 'entity_group' and parent_id = :'grp') = 2, 'The group holds two separate legal entities');
select tests.ok((select count(distinct m.id) from public.merchants m join public.relationship_periods r on r.child_id = m.legal_entity_id and r.kind = 'entity_group' and r.parent_id = :'grp') = 3, 'Consolidation counts each account once');

\echo --- Moving a location, duplicate import, merging [U58-03, U60-04] ---
select tests.ok((public.create_site(:'east', '{"name":"main st","street":"1 Main St.","city":"Albany","postal_code":"12207"}') ->> 'existing')::boolean, 'The same location imported again is the same record');
select tests.ok(tests.error_of(format($q$select public.create_site(%L, '{"name":"Kiosk","street":"1 Main St","postal_code":"12207"}')$q$, :'west')) like '%already uses this address%', 'A second location at one address asks first');
select public.create_site(:'west', '{"name":"Kiosk","street":"1 Main St","postal_code":"12207"}', true) ->> 'id' as s3 \gset
select tests.ok(:'s3' <> :'s1', 'Confirmed as separate, it is kept apart');
select public.set_relationship('site_entity', :'s1', :'west', '2026-06-01', 'Sold to West') as moved \gset
reset role;
select tests.ok(public.related_parent('site_entity', :'s1', '2026-05-31') = :'east' and public.related_parent('site_entity', :'s1', '2026-06-01') = :'west', 'Each date finds the right legal entity');
set local role authenticated; set local request.jwt.claims = :'owner';
select tests.ok((select legal_entity_id from public.merchants where id = :'m1') = :'east' and (select count(*) from public.relationship_periods where kind = 'site_entity' and child_id = :'s1') = 2, 'The account keeps its contract and its ID; the old period is kept');
select tests.ok(public.set_relationship('site_entity', :'s1', :'west', '2026-07-01', 'Sent again') = :'moved', 'Sending the same move twice changes nothing');
select tests.ok(tests.error_of(format($q$select public.set_relationship('site_entity', %L, %L, '2026-02-01', 'Backdated')$q$, :'s1', :'east')) like '%must take effect after%', 'A move cannot rewrite the earlier period');
select public.merge_sites(:'s2', :'s3', 'Same place');
select tests.ok((select merged_into from public.sites where id = :'s3') = :'s2', 'A merged location points at the one that stays');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.set_relationship('site_entity', %L, %L, '2026-08-01', 'Staff try')$q$, :'s1', :'east')) like '%Only the owner%', 'Moving a location needs the owner');

\echo --- Shared contacts give no access; private side stays private [U58-02, U60-04, U62-09] ---
set local request.jwt.claims = :'owner';
insert into public.legal_entities (legal_name) values ('V66 Secret LLC') returning id as secret \gset
insert into public.merchants (mid, dba_name, processor_id, legal_entity_id, status) values ('H-1', 'V66 Secret Shop', :'p_hidden', :'secret', 'active') returning id as mh \gset
insert into public.merchants (mid, dba_name, processor_id, legal_entity_id, status) values ('H-2', 'V66 East Secret', :'p_hidden', :'east', 'active');
select public.set_relationship('entity_group', :'secret', :'grp', '2026-01-01', 'Same owner');
insert into public.contacts (full_name, email) values ('Pat Shared', 'pat@example.com') returning id as pat \gset
insert into public.contact_links (contact_id, link_kind, link_id, role) values (:'pat', 'merchant', :'m1', 'owner'), (:'pat', 'merchant', :'m3', 'manager'), (:'pat', 'merchant', :'mh', 'owner');
insert into public.contacts (full_name) values ('Quin Hidden') returning id as quin \gset
insert into public.contact_links (contact_id, link_kind, link_id, role) values (:'quin', 'merchant', :'mh', 'owner');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.contact_links where contact_id = :'pat') = 2, 'Staff see the shared contact''s public links only');
select tests.ok((select count(*) from public.contacts where id = :'quin') = 0, 'A contact known only from a private account does not exist for staff');
select tests.ok((select count(*) from public.legal_entities where id = :'secret') = 0 and (select count(*) from public.relationship_periods where child_id = :'secret') = 0, 'The private legal entity and its group link are not listed');
select tests.ok((select count(*) from public.merchants where legal_entity_id = :'east') = 2, 'The shared entity shows its two public accounts and no trace of the third');
select tests.ok(tests.error_of(format($q$select public.set_relationship('entity_group', %L, %L, '2026-09-01', 'Guess')$q$, :'secret', :'grp')) = 'Record not found.', 'A guessed ID gives the same answer as a wrong one');
set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.partner_merchants where dba_name like 'V66%') = 2, 'ISO A sees its own two accounts');
select tests.ok((select count(*) from public.contacts) + (select count(*) from public.sites) + (select count(*) from public.merchant_groups) + (select count(*) from public.relationship_periods) + (select count(*) from public.contact_links) = 0, 'Groups, contacts and links tell an ISO nothing');
set local request.jwt.claims = :'isob';
select tests.ok((select array_agg(id) from public.partner_merchants where dba_name like 'V66%') = array[:'m3'::uuid], 'ISO B sees only its own account');

\echo --- Contact log [U60-05, U62-09] ---
set local request.jwt.claims = :'staff';
insert into public.communications (contact_id, link_kind, link_id, method, notes, follow_up_on) values (:'pat', 'merchant', :'m1', 'call', 'Asked about a second terminal', '2027-01-15');
select tests.ok((select last_contact_at from public.merchants where id = :'m1') = (now() at time zone 'America/New_York')::date, 'A logged call sets the last contact date');
select tests.ok((select count(*) from public.tasks where merchant_id = :'m1' and due_on = '2027-01-15') = 1, 'and creates the follow-up');
select tests.ok(tests.blocked('update public.communications set notes = ''changed'''), 'The log cannot be edited');
select tests.ok(tests.error_of(format($q$insert into public.communications (link_kind, link_id, method, notes) values ('merchant', %L, 'note', 'SSN 123-45-6789')$q$, :'m1')) like '%looks like a tax%', 'An SSN is refused in notes');
select tests.ok(tests.error_of($q$insert into public.contacts (full_name, notes) values ('Raw Id', 'EIN 12-3456789')$q$) like '%looks like a tax%', 'So is a tax ID');
insert into public.contacts (full_name, phone, postal_code, notes) values ('Fine Person', '518-555-0100', '12207-1234', 'Call after 5');
select tests.ok(tests.error_of(format($q$insert into public.contact_links (contact_id, link_kind, link_id, role) values (%L, 'merchant', %L, 'owner')$q$, :'pat', :'mh')) is not null, 'Staff cannot link to an account they cannot see');

\echo --- Agent tree [U58-17, U58-18, U58-19, U60-06, U62-10] ---
set local request.jwt.claims = :'owner';
select sum(iso_payout) as paid from public.residuals_view \gset
select public.set_relationship('partner_parent', :'sub', :'alpha', '2026-01-01', 'Recruited by Alpha');
select public.set_relationship('partner_parent', :'ref', :'sub', '2026-01-01', 'Referral of Sub');
insert into public.merchants (mid, dba_name, processor_id, iso_partner_id) values ('SUB-1', 'V66 Sub Shop', :'p_open', :'sub') returning id as msub \gset
select tests.ok(tests.error_of(format($q$select public.set_relationship('partner_parent', %L, %L, '2026-02-01', 'Loop')$q$, :'alpha', :'sub')) like '%underneath itself%', 'A partner cannot sit below its own child');
select tests.ok(tests.error_of(format($q$select public.set_relationship('partner_parent', %L, %L, '2026-02-01', 'Self')$q$, :'alpha', :'alpha')) like '%underneath itself%', 'or below itself');
select tests.ok((select sum(iso_payout) from public.residuals_view) = :paid, 'A parent changes nobody''s pay');
select public.set_relationship('partner_parent', :'sub', :'third', '2026-07-01', 'Moved to Third');
select tests.ok((select parent_id from public.partner_tree('2026-06-30') where id = :'sub') = :'alpha' and (select parent_id from public.partner_tree('2026-07-01') where id = :'sub') = :'third', 'The tree is right for each date');
select public.set_relationship('account_originator', :'m1', :'ref', '2026-01-01', 'Introduced');
select tests.ok(tests.error_of(format($q$select public.set_relationship('account_originator', %L, %L, '2026-02-01', 'Second claim')$q$, :'m1', :'third')) like '%already has an originator%', 'A second originator is refused');
set local request.jwt.claims = :'isoa';
select tests.ok((select count(*) from public.partner_merchants where id = :'msub') = 0 and (select count(*) from public.partner_tree()) = 0, 'The parent sees neither the child''s account nor the tree');
set local request.jwt.claims = :'staff';
select tests.ok(tests.error_of(format($q$select public.set_relationship('partner_parent', %L, null, '2026-09-01', 'End')$q$, :'sub')) like '%Only the owner%', 'Staff cannot change the tree');
select tests.ok(tests.error_of($q$insert into public.iso_partners (name, code, default_split_pct) values ('Copy', 'v66sub', 10)$q$) is not null, 'Agent codes are unique whatever the case');

\echo --- Archive, never erase [U60-07] ---
set local request.jwt.claims = :'owner';
select tests.ok(tests.blocked(format('delete from public.merchants where id = %L', :'m_one')), 'Even the owner cannot delete an account');
select tests.ok(public.close_partner('iso', :'beta', '2026-12-01', 'Contract ended') = 1, 'Closing an ISO ends its logins');
select tests.ok((select count(*) from public.merchants where iso_partner_id = :'beta') > 0, 'Its accounts and history stay');
set local request.jwt.claims = :'isob';
select tests.ok((select count(*) from public.partner_merchants) = 0, 'and its session sees nothing from that moment');

\echo --- Default deny, module permissions, exports, invitations [U60-19, U60-20, U62-17, U65-04] ---
set local request.jwt.claims = :'newbie';
select tests.ok(not public.is_staff() and (select count(*) from public.merchants) + (select count(*) from public.leads) + (select count(*) from public.iso_partners) = 0, 'A new employee starts with nothing');
select tests.ok(tests.blocked(format($q$insert into public.module_grants (profile_id, module, action) values (%L, 'money', 'view')$q$, :'u_newbie')), 'and cannot grant themselves anything');
set local request.jwt.claims = :'owner';
select tests.ok((public.set_module_grants(:'u_newbie', '{"merchants":["edit"]}', 'Data entry') ->> 'added')::int = 2, 'Edit brings view with it');
set local request.jwt.claims = :'newbie';
select tests.ok((select count(*) from public.merchants) > 0 and (select count(*) from public.residual_lines) = 0 and (select count(*) from public.deposits) = 0 and (select count(*) from public.leads) = 0, 'Only the granted module opens');
select tests.ok((select count(*) from public.merchants where dba_name = 'V66 Secret Shop') = 0, 'A grant never opens a private provider');
insert into public.export_requests (kind, reason) values ('merchants', 'Quarterly mailing list') returning id as xr \gset
select tests.ok(not public.use_export('merchants') and tests.error_of(format('select public.decide_export(%L, true)', :'xr')) like '%Only the owner%', 'An export waits for the owner');
set local request.jwt.claims = :'owner';
select public.decide_export(:'xr', true);
set local request.jwt.claims = :'newbie';
select tests.ok(public.use_export('merchants') and not public.use_export('merchants'), 'One approval is one export');
set local request.jwt.claims = :'owner';
select public.set_module_grants(:'u_newbie', '{}', 'Left the team');
set local request.jwt.claims = :'newbie';
select tests.ok((select count(*) from public.merchants) = 0, 'Taking the grant away works on the next request');
set local request.jwt.claims = :'owner';
select tests.ok((select count(*) from public.module_grants where profile_id = :'u_newbie' and revoked_at is not null) = 2, 'The register keeps who had what, and when');
insert into public.invitations (email, profile_id, token_hash, expires_at) values ('newbie@example.com', :'u_newbie', repeat('a', 64), now() + interval '3 days');
select tests.ok(tests.blocked('select token_hash from public.invitations'), 'The link cannot be read back');
select tests.ok(tests.error_of($q$select public.claim_invitation(repeat('a', 64))$q$) is not null, 'or claimed from a signed-in session');
reset role; set local request.jwt.claims = '';
select tests.ok(public.claim_invitation(repeat('a', 64)) = :'u_newbie' and public.claim_invitation(repeat('a', 64)) is null, 'A link works once');
insert into public.invitations (email, profile_id, token_hash, expires_at) values ('newbie@example.com', :'u_newbie', repeat('b', 64), now() - interval '1 minute');
select tests.ok(public.claim_invitation(repeat('b', 64)) is null, 'An expired link does not work');

\echo --- Assignments only the assigner can change [DAY] ---
set local role authenticated; set local request.jwt.claims = :'admin2';
insert into public.tasks (title, assigned_to, due_at, recurrence) values ('V66 Collect voided check', :'u_staff', '2027-01-04 15:00-05', 'weekly') returning id as t1 \gset
select tests.ok((select protected and assigned_by = :'u_admin2' and due_on = '2027-01-04' and work_state = 'assigned' from public.tasks where id = :'t1'), 'An admin''s assignment is protected and keeps its hour');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.alerts where kind = 'task_assigned' and href = '/tasks/' || :'t1') = 1, 'The employee is told');
select tests.ok(tests.error_of(format($q$update public.tasks set due_on = '2027-03-01' where id = %L$q$, :'t1')) like '%assigned by an administrator%', 'The employee cannot move the deadline');
select tests.ok(tests.error_of(format($q$update public.tasks set status = 'done' where id = %L$q$, :'t1')) like '%assigned by an administrator%', 'or close it');
select tests.ok(tests.error_of(format($q$update public.tasks set assigned_to = null where id = %L$q$, :'t1')) like '%assigned by an administrator%', 'or hand it on');
select tests.ok(tests.error_of(format($q$update public.tasks set protected = false where id = %L$q$, :'t1')) is not null, 'or lift the protection');
select tests.ok(tests.blocked(format('delete from public.tasks where id = %L', :'t1')), 'or delete it');
select public.task_step(:'t1', 'acknowledged');
select public.request_task_change(:'t1', 'extension', 'Bank is closed', '2027-01-06 12:00-05') as rq \gset
select tests.ok(tests.error_of(format('select public.decide_task_request(%s, true)', :'rq')) like '%Only the person who assigned%', 'Nobody approves their own extension');
set local request.jwt.claims = :'admin2';
select tests.ok(public.decide_task_request(:rq, true) = 'approved', 'The assigner approves it');
select tests.ok((select due_on = '2027-01-06' and original_due_on = '2027-01-04' from public.tasks where id = :'t1'), 'An approved extension moves it and keeps the first date');
set local request.jwt.claims = :'staff';
select public.request_task_change(:'t1', 'extension', 'Still waiting', '2027-01-09 12:00-05') as rq2 \gset
set local request.jwt.claims = :'admin2';
update public.tasks set title = 'V66 Collect voided check and W-9' where id = :'t1';
select tests.ok(public.decide_task_request(:rq2, true) = 'stale', 'A request against an older version is stale');
select tests.ok((select due_on from public.tasks where id = :'t1') = '2027-01-06', 'and changes nothing');
set local request.jwt.claims = :'staff';
select public.task_step(:'t1', 'submitted', 'Both are in the vault');
select tests.ok(tests.error_of(format($q$select public.decide_task(%L, 'accept')$q$, :'t1')) is not null, 'Work is not accepted by the person who did it');
set local request.jwt.claims = :'admin2';
select public.decide_task(:'t1', 'return', 'The W-9 is not signed');
select tests.ok((select work_state = 'returned' and status = 'open' from public.tasks where id = :'t1'), 'It can be sent back');
set local request.jwt.claims = :'staff';
select public.task_step(:'t1', 'submitted', 'Signed copy added');
set local request.jwt.claims = :'owner';
select public.decide_task(:'t1', 'accept');
select tests.ok((select count(*) from public.tasks where previous_task_id = :'t1' and protected and assigned_by = :'u_admin2' and due_on = '2027-01-11' and extract(hour from due_at at time zone 'America/New_York') = 15) = 1, 'The next occurrence keeps assigner, first hour and protection; the extension moved one date only [V28]');
insert into public.tasks (title, assigned_to) values ('V66 Own errand', :'u_owner') returning id as t2 \gset
select tests.ok((select not protected from public.tasks where id = :'t2'), 'A task for yourself is an ordinary task');
insert into public.tasks (title, assigned_to) values ('V66 From Super Admin', :'u_admin2') returning id as t3 \gset
set local request.jwt.claims = :'admin2';
select tests.ok(tests.error_of(format($q$update public.tasks set due_on = '2027-02-01' where id = %L$q$, :'t3')) like '%assigned by an administrator%', 'Another admin cannot change the designated owner''s assignment');
rollback;
\echo Directory tests passed
