-- V6.6.1: ending someone's sessions takes effect on the next request. Deleting the session stops the refresh;
-- the access token already handed out would otherwise keep working until it expires, so its issue time is checked too.
alter table public.profiles add column sessions_from timestamptz;

create or replace function public.my_role() returns public.app_role
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and active
     and (sessions_from is null or coalesce(to_timestamp((auth.jwt() ->> 'iat')::bigint) >= date_trunc('second', sessions_from), false))
$$;

-- These four read the profile directly, so they ask my_role() as well: a refused token has no role.
create or replace function public.is_designated_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'owner', false) and coalesce((select is_designated_owner from public.profiles where id = auth.uid()), false) and public.mfa_satisfied()
$$;
create or replace function public.my_iso_partner_id() returns uuid
language sql stable security definer set search_path = public as $$
  select iso_partner_id from public.profiles where id = auth.uid() and public.my_role() = 'iso' and public.iso_mfa_satisfied()
$$;
create or replace function public.my_referral_partner_id() returns uuid
language sql stable security definer set search_path = public as $$
  select referral_partner_id from public.profiles where id = auth.uid() and public.my_role() = 'referral' and public.iso_mfa_satisfied()
$$;
create or replace function public.my_merchant_id() returns uuid
language sql stable security definer set search_path = public as $$
  select p.merchant_id from public.profiles p where p.id = auth.uid() and public.my_role()::text = 'merchant' and public.merchant_is_public(p.merchant_id)
$$;

create or replace function public.end_sessions(p_profile uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not (public.is_owner() or public.is_backend()) then raise exception 'Only the owner can sign someone out.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.profiles where id = p_profile and is_designated_owner) and not (public.is_designated_owner() or public.is_backend()) then
    raise exception 'This account cannot be signed out here.' using errcode = '42501';
  end if;
  update public.profiles set sessions_from = now() where id = p_profile;
  if not found then raise exception 'User not found.'; end if;
  begin
    execute 'delete from auth.sessions where user_id = $1' using p_profile;
  exception when undefined_table or insufficient_privilege then null;   -- the check above already refuses the old token
  end;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'sessions_ended', 'profiles', p_profile::text, jsonb_build_object('reason', btrim(p_reason)));
end $$;
revoke execute on function public.end_sessions(uuid, text) from public, anon;
grant execute on function public.end_sessions(uuid, text) to authenticated, service_role;
