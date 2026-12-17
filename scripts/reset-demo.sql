-- Resets the DEMO database to its seeded state so the live walkthrough can be
-- repeated (removes everything imported/corrected after seeding).
-- ⚠ Demo only. Never run on production data. Run as postgres in the SQL editor.
begin;
set local session_replication_role = replica;  -- suspend immutability triggers for this transaction
-- Tables added by 20261218000001_approvals_mfa_line_types (skip if not yet migrated).
do $$ begin
  if to_regclass('public.correction_requests') is not null then
    delete from public.correction_requests;
    delete from public.merchant_change_requests;
    update public.app_settings set require_mfa_all = false;
  end if;
end $$;
delete from public.residual_corrections;
delete from public.residual_lines;
delete from public.residual_imports;
delete from public.audit_log;
-- Tables added by 20261217000003_access_tightening (skip if not yet migrated).
do $$ begin
  if to_regclass('public.merchant_notes') is not null then
    delete from public.merchant_notes;
    delete from public.period_locks;
    delete from public.rate_limit_hits;
    update public.app_settings set require_staff_mfa = false;
    update public.profiles set must_change_password = false where email like '%.demo@example.com';
  end if;
end $$;
-- Seeded merchants have fixed ids, so deleting them all also undoes any approved ISO/split change;
-- seed.sql puts them back exactly.
delete from public.merchants;
commit;
-- Now run supabase/seed.sql again (it skips partners/merchants that already exist).
