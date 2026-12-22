-- People recorded on a merchant before the shared directory existed move into it, once, keeping their role.
create or replace function public.adopt_merchant_contact() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if length(btrim(new.full_name)) < 2 then return null; end if;
  insert into public.contacts (id, full_name, email, phone) values (new.id, left(btrim(new.full_name), 160), nullif(btrim(new.email), ''), nullif(btrim(new.phone), '')) on conflict (id) do nothing;
  insert into public.contact_links (id, contact_id, link_kind, link_id, role, effective_from)
  values (new.id, new.id, 'merchant', new.merchant_id, case when new.role in ('primary', 'owner', 'billing', 'manager') then new.role else 'other' end, new.created_at::date) on conflict (id) do nothing;
  return null;
end $$;
revoke execute on function public.adopt_merchant_contact() from public, anon, authenticated;

drop trigger if exists adopt_merchant_contact on public.merchant_contacts;
create trigger adopt_merchant_contact after insert on public.merchant_contacts for each row execute function public.adopt_merchant_contact();

insert into public.contacts (id, full_name, email, phone)
select id, left(btrim(full_name), 160), nullif(btrim(email), ''), nullif(btrim(phone), '') from public.merchant_contacts where length(btrim(full_name)) >= 2 on conflict (id) do nothing;
insert into public.contact_links (id, contact_id, link_kind, link_id, role, effective_from)
select m.id, m.id, 'merchant', m.merchant_id, case when m.role in ('primary', 'owner', 'billing', 'manager') then m.role else 'other' end, m.created_at::date
  from public.merchant_contacts m join public.contacts c on c.id = m.id on conflict (id) do nothing;
