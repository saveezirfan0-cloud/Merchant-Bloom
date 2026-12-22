-- Resets the DEMO database so the walkthrough can be repeated. Keeps logins, partners and settings.
-- ⚠ Demo only. Never run on production data. Run as postgres in the SQL editor, then run
--   supabase/seed.sql, supabase/seed-launch.sql and supabase/seed-v66.sql again (in that order).
begin;
set local session_replication_role = replica;  -- suspend immutability triggers for this transaction
do $$
declare t text;
begin
  if exists (select 1 from public.profiles where email not like '%.demo@example.com') then
    raise exception 'This database has logins that are not demo logins. Nothing was reset.';
  end if;
  -- A merchant login needs its merchant; seed.sql puts the same merchants back under the same ids.
  for t in select tablename from pg_tables where schemaname = 'public'
            and tablename not in ('profiles', 'staff_records', 'departments', 'application_templates', 'follow_up_rules', 'case_types', 'case_templates', 'ds_settings', 'app_settings', 'ops_settings', 'iso_partners', 'referral_partners', 'processors', 'programs', 'connection_routes', 'processor_name_history') loop
    execute format('delete from public.%I', t);
  end loop;
  update public.app_settings set require_staff_mfa = false, require_mfa_all = false;
  update public.profiles set must_change_password = false, active = true;
end $$;
commit;
