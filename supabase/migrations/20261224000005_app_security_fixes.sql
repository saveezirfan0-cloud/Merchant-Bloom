-- Security fixes found in the app review.

-- 1. A reset link for the designated owner comes from the designated owner only, like ending their sessions.
drop policy invitations_owner_insert on public.invitations;
create policy invitations_owner_insert on public.invitations for insert to authenticated
  with check ((select public.is_owner()) and used_at is null and expires_at < now() + interval '8 days'
    and ((select public.is_designated_owner()) or not exists (select 1 from public.profiles p where p.id = profile_id and p.is_designated_owner)));

-- 2. Drafts are written by the server. Their cost counts towards the monthly cap, so a login may not write its own.
drop policy ai_drafts_insert on public.ai_drafts;
revoke insert on public.ai_drafts from authenticated;
alter table public.ai_drafts add constraint ai_drafts_cost_check check (cost_usd >= 0) not valid;

-- 3. The mark "must change password" is cleared by the server after the password changed. A login could call this without changing anything.
revoke execute on function public.password_changed() from authenticated;

-- 4. Sealing a signed agreement is tried five times by the scheduled job. Then the owner is told once and it stops.
alter table public.signing_envelopes add column seal_tries int not null default 0;

create function public.begin_seal(p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  -- Counted before the try, so a try that brings the server down counts as well.
  update public.signing_envelopes set seal_tries = seal_tries + 1 where id = p_id and status = 'signed' and seal_tries <= 5 returning * into e;
  if not found then return false; end if;
  if e.seal_tries <= 5 then return true; end if;
  perform public.raise_alert('seal:' || e.id, 'signing', 'warning', case when e.private then 'private' else 'owner' end, null,
    e.ref || ': the signed PDF could not be made', 'It was tried five times. Open the agreement and choose "Seal now", or void it and send a new one.', '/signing/' || e.id);
  return false;
end $$;
revoke execute on function public.begin_seal(uuid) from public, anon, authenticated;
grant execute on function public.begin_seal(uuid) to service_role;

-- The alert goes away once the agreement is sealed or voided.
create function public.seal_settled() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.alerts set resolved_at = now() where dedupe_key = 'seal:' || new.id and resolved_at is null;
  return new;
end $$;
revoke execute on function public.seal_settled() from public, anon, authenticated;
create trigger seal_settled after update of status on public.signing_envelopes for each row when (old.status = 'signed' and new.status <> 'signed') execute function public.seal_settled();
