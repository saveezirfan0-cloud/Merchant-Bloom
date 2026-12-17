-- Resets the DEMO database to its seeded state so the live walkthrough can be
-- repeated (removes everything imported/corrected after seeding).
-- ⚠ Demo only. Never run on production data. Run as postgres in the SQL editor.
begin;
set local session_replication_role = replica;  -- suspend immutability triggers for this transaction
delete from public.residual_corrections;
delete from public.residual_lines;
delete from public.residual_imports;
delete from public.audit_log;
delete from public.merchants where id not in (select id from public.merchants where mid like '8410%');
commit;
-- Now run supabase/seed.sql again (it skips partners/merchants that already exist).
