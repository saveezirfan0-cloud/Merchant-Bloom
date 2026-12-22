-- Supabase grants every privilege on new tables and views to anon and authenticated.
-- These four kept some of those grants. pricing_schedules_view runs with its owner's rights,
-- so a write through it would have skipped the table's row rules.
revoke all on public.pricing_schedules, public.pricing_schedules_view, public.residuals_view, public.period_summary from anon;
revoke all on public.pricing_schedules_view, public.residuals_view, public.period_summary from authenticated;
grant select on public.pricing_schedules_view, public.residuals_view, public.period_summary to authenticated;
-- Lost when the view was last replaced.
alter view public.pricing_schedules_view set (security_barrier = true);
