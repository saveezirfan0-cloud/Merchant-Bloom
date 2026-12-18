-- Fingerprint of the business data: row counts + money totals + a hash of the
-- immutable residual lines. Two databases with the same manifest hold the same data.
select 'iso_partners|'         || count(*) from public.iso_partners;
select 'profiles|'             || count(*) from public.profiles;
select 'merchants|'            || count(*) from public.merchants;
select 'residual_imports|'     || count(*) from public.residual_imports;
select 'residual_lines|'       || count(*) from public.residual_lines;
select 'residual_corrections|' || count(*) from public.residual_corrections;
select 'audit_log|'            || count(*) from public.audit_log;
select 'original_total|'       || coalesce(sum(original_amount), 0) from public.residual_lines;
select 'current_total|'        || coalesce(sum(current_amount), 0) from public.residuals_view;
select 'lines_hash|'           || md5(coalesce(string_agg(id::text || ':' || original_amount::text, ',' order by id), ''))
  from public.residual_lines;
select 'corrections_hash|'     || md5(coalesce(string_agg(id::text || ':' || corrected_amount::text || ':' || reason, ',' order by id), ''))
  from public.residual_corrections;
select 'merchant_notes|'       || count(*) from public.merchant_notes;
select 'period_locks|'         || count(*) from public.period_locks;
select 'voided_lines|'         || count(*) from public.residual_lines where voided;
select 'correction_requests|'  || count(*) || ':' || count(*) filter (where status = 'pending') from public.correction_requests;
select 'merchant_change_requests|' || count(*) || ':' || count(*) filter (where status = 'pending') from public.merchant_change_requests;
select 'app_settings|'         || coalesce((select require_staff_mfa::text || ':' || require_mfa_all::text from public.app_settings), 'none');
