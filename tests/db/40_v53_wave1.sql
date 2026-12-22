-- =============================================================================
-- V5.3 Wave 1 acceptance: the client's synthetic files 00-04, the processor
-- registry, private processors, the lead pipeline, referral isolation and
-- owner-only comments. Runs after 30_*.sql (reuses its helpers and test users).
-- =============================================================================
\set ON_ERROR_STOP 1
\set QUIET 1
\pset tuples_only on
\pset format unaligned

\set owner '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal2"}'
\set owner_aal1 '{"sub":"00000000-0000-4000-a000-000000000001","role":"authenticated","aal":"aal1"}'
\set staff '{"sub":"00000000-0000-4000-a000-000000000002","role":"authenticated","aal":"aal2"}'
\set iso_a '{"sub":"00000000-0000-4000-a000-000000000003","role":"authenticated","aal":"aal2"}'
\set iso_b '{"sub":"00000000-0000-4000-a000-000000000004","role":"authenticated","aal":"aal2"}'
\set referral '{"sub":"00000000-0000-4000-a000-000000000005","role":"authenticated","aal":"aal2"}'

begin;
-- Set-up done by the operator (database owner): designate the owner, two
-- read-only ISOs "A" and "B", and a referral partner login.
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
insert into public.iso_partners (code, name, default_split_pct) values ('A', 'ISO A (test)', 50), ('B', 'ISO B (test)', 50);
update public.profiles set iso_partner_id = (select id from public.iso_partners where code = 'A') where id = '00000000-0000-4000-a000-000000000003';
update public.profiles set iso_partner_id = (select id from public.iso_partners where code = 'B') where id = '00000000-0000-4000-a000-000000000004';
insert into public.referral_partners (code, name) values ('R1', 'Referral One (test)'), ('R2', 'Referral Two (test)');
update public.profiles set role = 'referral', referral_partner_id = (select id from public.referral_partners where code = 'R1')
 where id = '00000000-0000-4000-a000-000000000005';
select id as part_a from public.iso_partners where code = 'A' \gset
select id as part_b from public.iso_partners where code = 'B' \gset

set local role authenticated;

-- ===========================================================================
\echo '--- 00 Accounts: processor registry, MID as text ---'
set local request.jwt.claims = :'owner';
insert into public.processors (name, visibility) values ('Alpha', 'open'), ('Beta', 'open');
select id as alpha from public.processors where name = 'Alpha' \gset
select id as beta from public.processors where name = 'Beta' \gset
select tests.ok((select count(*) from public.programs where processor_id in (:'alpha', :'beta') and is_default) = 2,
  'Each new processor gets a default program with an immutable ID');
create temp table acc as select public.import_accounts('[
  {"row":2,"processor":"Alpha","mid":"001","location":"East","partner":"A","split_pct":"40","house_approved":"no"},
  {"row":3,"processor":"Beta","mid":"001","location":"West","partner":"B","split_pct":"30","house_approved":"no"},
  {"row":4,"processor":"Beta","mid":"002","location":"South","partner":"","split_pct":"","house_approved":"no"},
  {"row":5,"processor":"Beta","mid":"003","location":"North","partner":"B","split_pct":"0","house_approved":"no"},
  {"row":6,"processor":"Beta","mid":"004","location":"Center","partner":"","split_pct":"","house_approved":"yes"}]'::jsonb) as res;
select tests.ok((select (res->>'created')::int from acc) = 5, 'All 5 accounts are created');
select tests.ok((select count(*) from public.merchants where mid = '001' and processor_id in (:'alpha', :'beta')) = 2,
  'MID 001 keeps its leading zeros and may repeat across processors');
select tests.ok(tests.error_of(format($q$insert into public.merchants (mid, dba_name, processor_id) values ('001', 'dup', %L)$q$, :'alpha'))
  is not null, 'The same MID cannot be added twice on one program');
select id as a001 from public.merchants where processor_id = :'alpha' and mid = '001' \gset

-- Owner renames a processor without a developer; IDs and history survive.
update public.processors set name = 'Alpha Processing' where id = :'alpha';
select tests.ok((select processor from public.merchants where id = :'a001') = 'Alpha Processing'
            and (select count(*) from public.processor_name_history where processor_id = :'alpha') = 1,
  'Renaming a processor keeps its ID, updates accounts and records the old name');
update public.processors set name = 'Alpha' where id = :'alpha';

set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.partner_merchants) = 1 and (select mid from public.partner_merchants) = '001',
  'ISO A sees only its own account');
set local request.jwt.claims = :'iso_b';
select tests.ok((select count(*) from public.partner_merchants) = 2, 'ISO B sees only its two assigned accounts');
select tests.ok(tests.rows_affected(format($q$update public.merchants set dba_name = 'x' where id = %L$q$, :'a001')) = 0,
  'ISO B cannot touch ISO A''s account');

-- ===========================================================================
\echo '--- 01 Original file: 3 rows, $250, A earns $100 ---'
set local request.jwt.claims = :'owner';
\set f01 '[{"row":2,"mid":"001","source_line_id":"A1","amount":100},{"row":3,"mid":"001","source_line_id":"A2","amount":100},{"row":4,"mid":"001","source_line_id":"A3","amount":50}]'
\set meta '{"headers":["processor","mid","month","line_id","net_usd"],"mapping":{"line_id":"source_line_id","net_usd":"amount"}}'
create temp table i01 as select public.import_statement('01_original.csv', repeat('1', 64), 'Alpha', '2026-11-01', :'f01', :'meta') as res;
select tests.ok((select (res->>'inserted')::int from i01) = 3 and (select (res->>'control_total')::numeric from i01) = 250,
  '01: 3 valid rows, control total $250');
select tests.ok((select layout_version from public.residual_imports where id = (select (res->>'import_id')::uuid from i01)) = 1,
  'The first file registers mapping version 1');
set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.residuals_view) = 0, 'ISO A sees nothing before the owner publishes');
set local request.jwt.claims = :'owner';
select tests.ok((public.publish_period(:'alpha', '2026-11-01') ->> 'published')::int = 3, 'Owner publishes Alpha November');
set local request.jwt.claims = :'iso_a';
select tests.ok((select sum(current_amount) from public.residuals_view) = 250 and (select sum(iso_payout) from public.residuals_view) = 100,
  '01: ISO A sees $250 net and earns $100');

-- ===========================================================================
\echo '--- 02 Reordered: nothing new ---'
set local request.jwt.claims = :'owner';
\set f02 '[{"row":2,"mid":"001","source_line_id":"A3","amount":50},{"row":3,"mid":"001","source_line_id":"A2","amount":100},{"row":4,"mid":"001","source_line_id":"A1","amount":100}]'
create temp table i02 as select public.import_statement('02_reordered.csv', repeat('2', 64), 'Alpha', '2026-11-01', :'f02', :'meta') as res;
select tests.ok((select (res->>'inserted')::int from i02) = 0 and (select (res->>'duplicates')::int from i02) = 3,
  '02: 0 new rows, total unchanged');

-- ===========================================================================
\echo '--- 03 Revision: staged, rejected, resubmitted, approved ---'
\set f03 '[{"row":2,"mid":"001","source_line_id":"A1","amount":100},{"row":3,"mid":"001","source_line_id":"A2","amount":90},{"row":4,"mid":"001","source_line_id":"A3","amount":50}]'
create temp table i03 as select public.import_statement('03_revision.csv', repeat('3', 64), 'Alpha', '2026-11-01', :'f03', :'meta') as res;
select tests.ok((select (res->>'revisions')::int from i03) = 1 and (select (res->>'inserted')::int from i03) = 0,
  '03: A2 is staged for review, nothing inserted');
select tests.ok((select sum(current_amount) from public.residuals_view where processor_id = :'alpha') = 250,
  '03: balances do not change while the revision waits');
select id as rev from public.correction_requests where status = 'pending' and proposed_amount = 90 \gset
set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.correction_requests) = 0 and (select sum(iso_payout) from public.residuals_view) = 100,
  '03: ISO A sees no pending amount and still earns $100');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format($q$select public.decide_correction(%s, false, '')$q$, :rev)) like '%reason%',
  'Rejecting a revision needs a reason');
select public.decide_correction(:rev, false, 'Waiting for the processor''s adjustment notice') \g /dev/null
create temp table i03b as select public.import_statement('03_revision (resubmitted).csv', repeat('4', 64), 'Alpha', '2026-11-01', :'f03', :'meta') as res;
select tests.ok((select (res->>'revisions')::int from i03b) = 1, '03: the revision can be resubmitted after a rejection');
select id as rev2 from public.correction_requests where status = 'pending' and proposed_amount = 90 \gset
select public.decide_correction(:rev2, true, 'Adjustment notice received') \g /dev/null
set local request.jwt.claims = :'iso_a';
select tests.ok((select sum(current_amount) from public.residuals_view) = 240 and (select sum(iso_payout) from public.residuals_view) = 96,
  '03: after approval $240 net, A earns $96');
select tests.ok((select original_amount from public.residuals_view where source_line_id = 'A2') = 100
            and (select current_amount from public.residuals_view where source_line_id = 'A2') = 90,
  '03: the original $100 is kept; the -$10 is a linked correction');
set local request.jwt.claims = :'owner';
create temp table i03c as select public.import_statement('03_revision (replay).csv', repeat('5', 64), 'Alpha', '2026-11-01', :'f03', :'meta') as res;
select tests.ok((select (res->>'inserted')::int from i03c) = 0 and (select (res->>'revisions')::int from i03c) = 0
            and (select (res->>'duplicates')::int from i03c) = 3, '03: replay adds zero');

-- ===========================================================================
\echo '--- Layout change is held until the owner approves a new mapping ---'
create temp table ilay as select public.import_statement('01_new_columns.csv', repeat('6', 64), 'Alpha', '2026-11-01', :'f01',
  '{"headers":["processor","mid","month","line_ref","net"]}'::jsonb) as res;
select tests.ok((select res->>'status' from ilay) = 'layout_changed'
            and not exists (select 1 from public.residual_imports where file_sha256 = repeat('6', 64)),
  'A file whose header changed posts nothing');
select tests.ok(public.approve_layout(:'alpha', array['processor','mid','month','line_ref','net'], '{}'::jsonb, 'dollars',
                                      'Processor renamed two columns') = 2, 'Owner approves mapping version 2');

-- ===========================================================================
\echo '--- 04 Beta: holds, house income and blocked publication ---'
\set f04 '[{"row":2,"mid":"001","source_line_id":"B1","amount":200},{"row":3,"mid":"002","source_line_id":"B2","amount":50},{"row":4,"mid":"003","source_line_id":"B3","amount":40},{"row":5,"mid":"004","source_line_id":"B4","amount":30},{"row":6,"mid":"999","source_line_id":"B5","amount":10}]'
create temp table i04 as select public.import_statement('04_beta.csv', repeat('8', 64), 'Beta', '2026-11-01', :'f04',
  '{"headers":["reference","period","net_cents","account","provider"],"amount_unit":"cents"}'::jsonb) as res;
select tests.ok((select (res->>'control_total')::numeric from i04) = 330, '04: $330 gross file total');
select tests.ok((select iso_payout from public.residuals_view where source_line_id = 'B1') = 60, '04: B1 $200 pays B $60');
select tests.ok((select iso_partner_id is null and not held from public.residuals_view where source_line_id = 'B4')
            and (select house_net from public.residuals_view where source_line_id = 'B4') = 30, '04: B4 $30 is approved house income');
select tests.ok((select string_agg(kind, ',' order by mid) from public.statement_exceptions where processor_id = :'beta' and status = 'open')
                = 'missing_assignment,zero_split,unknown_account', '04: B2 missing assignment, B3 zero split, B5 unknown account are held');
select tests.ok((public.period_blockers(:'beta', '2026-11-01') ->> 'unresolved_amount')::numeric = 100, '04: $100 unresolved');
select tests.ok((select current_total from public.period_summary where period = '2026-11-01' and iso_partner_id = :'part_b') = 200,
  '04: held dollars stay out of partner and company totals');
select tests.ok(tests.error_of(format($q$select public.publish_period(%L, '2026-11-01')$q$, :'beta')) like '%open exception%',
  '04: publication is blocked until the holds are reviewed');
set local request.jwt.claims = :'iso_b';
select tests.ok((select count(*) from public.residuals_view) = 0, '04: ISO B sees nothing until the owner publishes');

-- ===========================================================================
\echo '--- Files without line IDs: grouped counts, ambiguous changes held ---'
set local request.jwt.claims = :'owner';
create temp table g1 as select public.import_statement('noid.csv', repeat('a1', 32), 'Alpha', '2026-10-01',
  '[{"row":2,"mid":"001","amount":25},{"row":3,"mid":"001","amount":25}]'::jsonb, '{"partial":true}'::jsonb) as res;
select tests.ok((select (res->>'inserted')::int from g1) = 2, 'Two identical rows without IDs are both kept');
create temp table g2 as select public.import_statement('noid-2.csv', repeat('a2', 32), 'Alpha', '2026-10-01',
  '[{"row":2,"mid":"001","amount":25},{"row":3,"mid":"001","amount":30}]'::jsonb, '{"partial":true}'::jsonb) as res;
select tests.ok((select (res->>'ambiguous')::int from g2) = 1 and (select (res->>'missing_rows')::int from g2) = 1
            and (select (res->>'inserted')::int from g2) = 0, 'A missing row next to a changed amount is held, never inferred');
select id as amb from public.statement_exceptions where kind = 'ambiguous_change' and status = 'open' and processor_id = :'alpha' \gset
select (details->'candidates'->>0)::uuid as cand from public.statement_exceptions where id = :amb \gset
select tests.ok(tests.error_of(format($q$select public.decide_ambiguous_row(%s, 'replace', null, 'x')$q$, :amb)) is not null,
  'The decision must name which line is replaced and why');
select public.decide_ambiguous_row(:amb, 'replace', :'cand', 'Processor re-rated one line') \g /dev/null
select tests.ok((select current_amount from public.residuals_view where id = :'cand') = 30
            and (select original_amount from public.residuals_view where id = :'cand') = 25
            and not exists (select 1 from public.statement_exceptions where residual_line_id = :'cand' and status = 'open'),
  'Replace records a correction (original kept) and closes the missing-row flag');

-- ===========================================================================
\echo '--- Private processors: owner with MFA only, identical to a missing record ---'
insert into public.processors (name) values ('Private P');
select id as priv from public.processors where name = 'Private P' \gset
insert into public.merchants (mid, dba_name, processor_id, iso_partner_id) values ('P-1', 'Hidden Co', :'priv', :'part_a');
select id as pm from public.merchants where mid = 'P-1' \gset
select tests.ok((select visibility from public.processors where id = :'priv') = 'locked', 'New processors start locked (private)');
set local request.jwt.claims = :'owner_aal1';
select tests.ok((select count(*) from public.merchants where id = :'pm') = 0, 'Without MFA even the owner does not see a private account');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.processors where id = :'priv') = 0
            and (select count(*) from public.merchants where id = :'pm') = 0
            and (select count(*) from public.merchants where id = '00000000-0000-4000-a000-0000000000ff') = 0,
  'Staff get the same empty answer for a private account as for one that does not exist');
select tests.ok(replace(tests.error_of($q$select public.import_statement('p.csv', repeat('a3', 32), 'Private P', '2026-11-01', '[]')$q$), 'Private P', '?')
                = replace(tests.error_of($q$select public.import_statement('p.csv', repeat('a3', 32), 'No Such Processor', '2026-11-01', '[]')$q$), 'No Such Processor', '?'),
  'Importing into a private processor fails exactly like an unknown one');
select tests.ok((select count(*) from public.audit_log where table_name = 'merchants' and record_id = :'pm') = 0,
  'Staff cannot see audit entries for private accounts');
set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.partner_merchants where id = :'pm') = 0, 'Assignment does not override the provider lock');
set local request.jwt.claims = :'owner';
select tests.ok(tests.error_of(format($q$select public.grant_program_access(%L, '00000000-0000-4000-a000-000000000002')$q$,
                (select id from public.programs where processor_id = :'priv'))) is not null,
  'A locked provider cannot be released to staff');
rollback;

-- ===========================================================================
-- Selective mode, grants and relock
begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
set local role authenticated;
set local request.jwt.claims = :'owner';
insert into public.processors (name, visibility) values ('Selective S', 'selective');
select id as sel from public.processors where name = 'Selective S' \gset
select id as selprog from public.programs where processor_id = :'sel' \gset
\echo '--- Selective mode: sanitized tasks to named staff; relock revokes ---'
select public.grant_program_access(:'selprog', '00000000-0000-4000-a000-000000000002') \g /dev/null
insert into public.tasks (title, assigned_to, sanitized, program_id, due_on)
values ('Collect signed document for case', '00000000-0000-4000-a000-000000000002', true, :'selprog', '2026-12-31');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.tasks where sanitized) = 1
            and (select neutral_ref from public.tasks where sanitized) like 'T-%'
            and (select count(*) from public.processors where id = :'sel') = 0,
  'A granted staff member sees the sanitized task only, never the provider');
set local request.jwt.claims = :'owner';
update public.processors set visibility = 'locked' where id = :'sel';
select tests.ok((select count(*) from public.program_grants where program_id = :'selprog' and revoked_at is null) = 0,
  'Relocking the provider revokes every grant immediately');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.tasks where sanitized) = 0, 'After relock the task disappears for staff');
rollback;

-- ===========================================================================
\echo '--- Lead pipeline, referral claims and the referral portal ---'
begin;
insert into public.referral_partners (code, name) values ('R1', 'Referral One (test)'), ('R2', 'Referral Two (test)');
update public.profiles set role = 'referral', referral_partner_id = (select id from public.referral_partners where code = 'R1')
 where id = '00000000-0000-4000-a000-000000000005';
select id as r1 from public.referral_partners where code = 'R1' \gset
select id as r2 from public.referral_partners where code = 'R2' \gset
set local role authenticated;
set local request.jwt.claims = :'staff';
insert into public.leads (dba_name, owner_name, contact_name) values ('Lantern Cafe (test)', 'Pat Owner', 'Pat Owner');
select id as lead from public.leads where dba_name = 'Lantern Cafe (test)' \gset
select tests.ok(tests.error_of(format($q$update public.leads set stage = 'approved' where id = %L$q$, :'lead')) like '%Move stage%',
  'A stage cannot be changed without going through the recorded move');
select public.move_lead_stage(:'lead', 'qualified') \g /dev/null
select tests.ok(tests.error_of(format($q$select public.move_lead_stage(%L, 'on_hold')$q$, :'lead')) like '%reason%',
  'Putting a lead on hold needs a reason');
select public.move_lead_stage(:'lead', 'on_hold', 'Owner travelling until January') \g /dev/null
select tests.ok((select count(*) from public.lead_stage_events where lead_id = :'lead') = 3
            and (select reason from public.lead_stage_events where lead_id = :'lead' and to_stage = 'on_hold') = 'Owner travelling until January'
            and (select changed_by from public.lead_stage_events where lead_id = :'lead' and to_stage = 'on_hold') = '00000000-0000-4000-a000-000000000002',
  'Every stage change records who, when and why');
select public.add_referral_claim(:'lead', :'r1', 'Introduced at trade show') \g /dev/null
select public.add_referral_claim(:'lead', :'r2', 'Says they sent the owner') \g /dev/null
select tests.ok(tests.error_of(format($q$select public.decide_referral_claim(%s, true, 'mine')$q$,
                (select id from public.referral_claims where referral_partner_id = :'r1'))) like '%owner%',
  'Staff cannot settle a referral conflict');
select tests.ok((select referral_partner_id from public.leads where id = :'lead') is null, 'No credit while claims conflict');
set local request.jwt.claims = :'owner';
select public.decide_referral_claim((select id from public.referral_claims where referral_partner_id = :'r1'), true, 'Signed intro form on file') \g /dev/null
select tests.ok((select referral_partner_id from public.leads where id = :'lead') = :'r1'
            and (select status from public.referral_claims where referral_partner_id = :'r2') = 'rejected',
  'Owner accepts one claim; the competing claim is closed with the reason');
set local request.jwt.claims = :'referral';
select tests.ok((select count(*) from public.my_referrals()) = 1 and (select stage from public.my_referrals()) = 'on_hold',
  'The referral partner sees its own introduction and its status');
select tests.ok((select count(*) from public.leads) = 0 and (select count(*) from public.merchants) = 0
            and (select count(*) from public.residuals_view) = 0 and (select count(*) from public.iso_partners) = 0,
  'The referral partner sees no merchant file, residual or partner data');
set local request.jwt.claims = :'iso_a';
select tests.ok((select count(*) from public.leads) = 0, 'ISO users do not see the lead pipeline');
rollback;

-- ===========================================================================
\echo '--- My Comments: owner only, versioned, outside audit and exports ---'
begin;
update public.profiles set is_designated_owner = true where id = '00000000-0000-4000-a000-000000000001';
set local role authenticated;
set local request.jwt.claims = :'owner';
insert into public.owner_comments (entity_type, entity_id, body) values ('processor', 'x', 'Negotiating a better rate');
update public.owner_comments set body = 'Rate agreed at 12 bps' where entity_id = 'x';
select tests.ok((select count(*) from public.owner_comment_versions) = 2, 'Each edit keeps a version');
select tests.ok(tests.error_of($q$delete from public.owner_comments where entity_id = 'x'$q$) is not null,
  'Comments are archived, never deleted');
select tests.ok(not exists (select 1 from public.audit_log where table_name like 'owner_comment%'
                             and (coalesce(new_data::text, '') like '%Rate agreed%' or coalesce(old_data::text, '') like '%Negotiating%')),
  'The comment text never enters the audit log');
set local request.jwt.claims = :'staff';
select tests.ok((select count(*) from public.owner_comments) = 0 and (select count(*) from public.owner_comment_versions) = 0
            and (select count(*) from public.audit_log where table_name like 'owner_comment%') = 0,
  'Staff see no comments, versions or audit traces of them');
set local request.jwt.claims = :'owner_aal1';
select tests.ok((select count(*) from public.owner_comments) = 0, 'The owner needs MFA to open My Comments');
rollback;

\echo 'V5.3 Wave 1 suite passed'
