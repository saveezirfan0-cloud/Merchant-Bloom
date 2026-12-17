-- =============================================================================
-- Hardening flagged by the Supabase security advisor.
--  * Pin search_path on the remaining functions.
--  * Postgres grants EXECUTE to PUBLIC by default, so `revoke ... from anon` in
--    the core migration was not enough. Trigger functions are never meant to be
--    called directly (triggers fire regardless of EXECUTE privilege), and the
--    identity helpers are only needed by signed-in users (they back the RLS
--    policies) and the service role.
-- =============================================================================

alter function public.protect_residual_lines() set search_path = public;
alter function public.is_backend()             set search_path = public;
alter function public.touch_updated_at()       set search_path = public;
alter function public.append_only()            set search_path = public;

-- Trigger-only functions: nobody calls these over the API.
revoke execute on function
  public.handle_new_user(),
  public.prepare_correction(),
  public.attribute_unassigned_lines(),
  public.write_audit(),
  public.protect_residual_lines(),
  public.append_only(),
  public.touch_updated_at()
from public, anon, authenticated;

-- Identity helpers: signed-in users and the service role only.
revoke execute on function
  public.my_role(),
  public.my_iso_partner_id(),
  public.is_staff(),
  public.is_owner(),
  public.is_backend()
from public, anon;
grant execute on function
  public.my_role(),
  public.my_iso_partner_id(),
  public.is_staff(),
  public.is_owner(),
  public.is_backend()
to authenticated, service_role;

-- import_residuals: already restricted to authenticated + service_role; make sure anon is out.
revoke execute on function public.import_residuals(text, text, text, date, jsonb) from public, anon;
