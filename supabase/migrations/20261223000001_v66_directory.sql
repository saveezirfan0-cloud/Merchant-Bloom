-- V6.6.1, part 1: company groups, legal entities, sites and shared contacts with dated relationships,
-- the agent tree, module permissions with default deny, and admin assignments that only the assigner can change.
--
-- "Admin" in the brief is the owner role. "Super Admin" is the designated owner.

-- ---------------------------------------------------------------- text that must never be stored
create or replace function public.reject_raw_ids() returns trigger
language plpgsql set search_path = public as $$
declare v_col text; v text;
begin
  foreach v_col in array tg_argv loop
    v := to_jsonb(new) ->> v_col;
    if v ~ '(^|[^0-9])[0-9]{3}-[0-9]{2}-[0-9]{4}([^0-9]|$)' or v ~ '(^|[^0-9])[0-9]{2}-[0-9]{7}([^0-9]|$)'
       or v ~ '(^|[^0-9])[0-9]{9}([^0-9]|$)' or v ~ '(^|[^0-9])([0-9][ -]?){13,19}([^0-9]|$)' then
      raise exception 'This looks like a tax, identity, bank or card number. Keep it in the document vault and enter the reference here.' using errcode = 'P0001';
    end if;
  end loop;
  return new;
end $$;

-- ---------------------------------------------------------------- groups, entities, sites
create table public.merchant_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 2 and 160),
  notes text,
  private boolean not null default false,
  archived_at timestamptz,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.legal_entities
  add column entity_type text check (entity_type in ('sole_proprietor', 'partnership', 'corporation', 'llc', 'nonprofit', 'government')),
  add column street text, add column city text, add column state text, add column postal_code text,
  add column website text, add column private boolean not null default false, add column archived_at timestamptz;

create table public.sites (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 160),
  street text, city text, state text, postal_code text, phone text, fax text, email text, website text,
  is_po_box boolean generated always as (coalesce(street, '') ~* '^\s*(p\.?\s*o\.?|post\s+office)\s*box') stored,
  address_key text generated always as (nullif(lower(regexp_replace(coalesce(street, '') || coalesce(postal_code, city, ''), '[^a-zA-Z0-9]', '', 'g')), '')) stored,
  private boolean not null default false,
  merged_into uuid references public.sites(id),
  archived_at timestamptz,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index sites_address_idx on public.sites (address_key);
create index sites_merged_idx on public.sites (merged_into);
alter table public.merchants add column site_id uuid references public.sites(id);
create index merchants_site_idx on public.merchants (site_id);

-- One dated history for every parent/child link. A row covers effective_from up to, not including, effective_to.
create table public.relationship_periods (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('entity_group', 'site_entity', 'account_site', 'account_entity', 'account_partner', 'account_originator', 'partner_parent')),
  child_id uuid not null,
  parent_id uuid not null,
  effective_from date not null,
  effective_to date check (effective_to is null or effective_to >= effective_from),
  reason text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  check (child_id <> parent_id)
);
create unique index relationship_open_idx on public.relationship_periods (kind, child_id) where effective_to is null;
create index relationship_child_idx on public.relationship_periods (kind, child_id, effective_from);
create index relationship_parent_idx on public.relationship_periods (kind, parent_id);

create or replace function public.related_parent(p_kind text, p_child uuid, p_day date default null) returns uuid
language sql stable security definer set search_path = public as $$
  select parent_id from public.relationship_periods
   where kind = p_kind and child_id = p_child
     and effective_from <= coalesce(p_day, (now() at time zone 'America/New_York')::date)
     and (effective_to is null or effective_to > coalesce(p_day, (now() at time zone 'America/New_York')::date))
   order by effective_from desc, id desc limit 1
$$;

-- A record with only private accounts under it is private. A mixed one shows its public side only.
create or replace function public.entity_is_public(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select not e.private from public.legal_entities e where e.id = p_id), false)
     and (not exists (select 1 from public.merchants m where m.legal_entity_id = p_id)
          or exists (select 1 from public.merchants m where m.legal_entity_id = p_id and public.merchant_is_public(m.id)))
$$;
create or replace function public.site_is_public(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select not s.private from public.sites s where s.id = p_id), false)
     and (not exists (select 1 from public.merchants m where m.site_id = p_id)
          or exists (select 1 from public.merchants m where m.site_id = p_id and public.merchant_is_public(m.id)))
     and coalesce(public.entity_is_public(public.related_parent('site_entity', p_id)), true)
$$;
create or replace function public.group_is_public(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select not g.private from public.merchant_groups g where g.id = p_id), false)
     and (not exists (select 1 from public.relationship_periods r where r.kind = 'entity_group' and r.parent_id = p_id and r.effective_to is null)
          or exists (select 1 from public.relationship_periods r where r.kind = 'entity_group' and r.parent_id = p_id and r.effective_to is null and public.entity_is_public(r.child_id)))
$$;

create or replace function public.link_visible(p_kind text, p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and case p_kind
    when 'merchant' then p_id is not null and public.merchant_is_public(p_id)
    when 'lead' then public.lead_is_public(p_id)
    when 'site' then public.site_is_public(p_id)
    when 'legal_entity' then public.entity_is_public(p_id)
    when 'group' then public.group_is_public(p_id)
    when 'iso' then exists (select 1 from public.iso_partners where id = p_id)
    when 'referral' then exists (select 1 from public.referral_partners where id = p_id)
    else false end)
$$;
create or replace function public.relationship_visible(p_kind text, p_child uuid, p_parent uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and case p_kind
    when 'entity_group' then public.entity_is_public(p_child) and public.group_is_public(p_parent)
    when 'site_entity' then public.site_is_public(p_child) and public.entity_is_public(p_parent)
    when 'partner_parent' then true
    when 'account_site' then public.merchant_is_public(p_child) and public.site_is_public(p_parent)
    when 'account_entity' then public.merchant_is_public(p_child) and public.entity_is_public(p_parent)
    else public.merchant_is_public(p_child) end)
$$;

-- The only way to change a relationship. Past periods are closed, never rewritten.
create or replace function public.set_relationship(p_kind text, p_child uuid, p_parent uuid, p_effective date, p_reason text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v public.relationship_periods; v_id bigint; v_today date := (now() at time zone 'America/New_York')::date; v_child_ok boolean; v_parent_ok boolean;
begin
  if not (public.is_staff() or public.is_backend()) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_kind in ('site_entity', 'partner_parent', 'account_originator', 'account_partner') and not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner can approve this change.' using errcode = '42501';
  end if;
  if p_kind = 'account_partner' then raise exception 'Change the ISO on the account, where the change is approved.' using errcode = 'P0001'; end if;
  if p_effective is null then raise exception 'Give the date the change takes effect.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  if not public.is_backend() then
    v_child_ok := case p_kind when 'entity_group' then public.link_visible('legal_entity', p_child) when 'site_entity' then public.link_visible('site', p_child)
                    when 'partner_parent' then public.link_visible('iso', p_child) or public.link_visible('referral', p_child) else public.link_visible('merchant', p_child) end;
    v_parent_ok := p_parent is null or case p_kind when 'entity_group' then public.link_visible('group', p_parent) when 'site_entity' then public.link_visible('legal_entity', p_parent)
                    when 'partner_parent' then public.link_visible('iso', p_parent) when 'account_site' then public.link_visible('site', p_parent)
                    when 'account_entity' then public.link_visible('legal_entity', p_parent)
                    else public.link_visible('iso', p_parent) or public.link_visible('referral', p_parent) or exists (select 1 from public.profiles where id = p_parent and role in ('owner', 'staff')) end;
    if not coalesce(v_child_ok, false) or not coalesce(v_parent_ok, false) then raise exception 'Record not found.' using errcode = 'P0001'; end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('relationship:' || case when p_kind = 'partner_parent' then '' else p_child::text end || p_kind, 0));
  select * into v from public.relationship_periods where kind = p_kind and child_id = p_child and effective_to is null;
  if found then
    if v.parent_id = p_parent then return v.id; end if;
    if p_kind = 'account_originator' and p_parent is not null then
      raise exception 'This account already has an originator. End that attribution first.' using errcode = 'P0001';
    end if;
    if p_effective <= v.effective_from then
      raise exception 'The current relationship started on %. The change must take effect after that.', v.effective_from using errcode = 'P0001';
    end if;
  elsif p_parent is null then return null;
  elsif exists (select 1 from public.relationship_periods r where r.kind = p_kind and r.child_id = p_child and r.effective_to > p_effective) then
    raise exception 'That date falls inside an earlier relationship.' using errcode = 'P0001';
  end if;
  if p_kind = 'partner_parent' and p_parent is not null and (p_parent = p_child or exists (
       with recursive up as (
         select r.parent_id from public.relationship_periods r where r.kind = 'partner_parent' and r.child_id = p_parent and (r.effective_to is null or r.effective_to > p_effective)
         union select r.parent_id from public.relationship_periods r join up on r.child_id = up.parent_id where r.kind = 'partner_parent' and (r.effective_to is null or r.effective_to > p_effective))
       select 1 from up where parent_id = p_child)) then
    raise exception 'This would put a partner underneath itself.' using errcode = 'P0001';
  end if;
  update public.relationship_periods set effective_to = p_effective where id = v.id;
  if p_parent is not null then
    insert into public.relationship_periods (kind, child_id, parent_id, effective_from, reason) values (p_kind, p_child, p_parent, p_effective, btrim(p_reason)) returning id into v_id;
  end if;
  if p_kind in ('account_site', 'account_entity') and p_effective <= v_today then
    perform set_config('mb.relationship', 'on', true);
    if p_kind = 'account_site' then update public.merchants set site_id = p_parent where id = p_child;
    else update public.merchants set legal_entity_id = p_parent where id = p_child; end if;
    perform set_config('mb.relationship', '', true);
  end if;
  return v_id;
end $$;

-- Edits made on the account itself keep the same dated history.
create or replace function public.track_account_relationships() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_today date := (now() at time zone 'America/New_York')::date; v_from date; k text; v_new uuid; v_old uuid; v public.relationship_periods;
begin
  if coalesce(current_setting('mb.relationship', true), '') = 'on' then return null; end if;
  foreach k in array array['account_site', 'account_entity', 'account_partner'] loop
    v_new := case k when 'account_site' then new.site_id when 'account_entity' then new.legal_entity_id else new.iso_partner_id end;
    v_old := case when tg_op = 'INSERT' then null when k = 'account_site' then old.site_id when k = 'account_entity' then old.legal_entity_id else old.iso_partner_id end;
    continue when v_new is not distinct from v_old;
    v_from := case when tg_op = 'INSERT' then least(coalesce(new.effective_from, new.opened_on, v_today), v_today) else v_today end;
    select * into v from public.relationship_periods where kind = k and child_id = new.id and effective_to is null;
    if found then update public.relationship_periods set effective_to = greatest(v_from, effective_from) where id = v.id; end if;
    if v_new is not null then
      insert into public.relationship_periods (kind, child_id, parent_id, effective_from, reason) values (k, new.id, v_new, greatest(v_from, coalesce(v.effective_from, v_from)), 'Set on the account');
    end if;
    v := null;
  end loop;
  return null;
end $$;
create trigger track_account_relationships after insert or update of site_id, legal_entity_id, iso_partner_id on public.merchants
  for each row execute function public.track_account_relationships();

create or replace function public.apply_due_relationships() returns int
language plpgsql security definer set search_path = public as $$
declare v_n int; v_m int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform set_config('mb.relationship', 'on', true);
  update public.merchants m set site_id = public.related_parent('account_site', m.id)
   where m.site_id is distinct from public.related_parent('account_site', m.id) and exists (select 1 from public.relationship_periods r where r.kind = 'account_site' and r.child_id = m.id);
  get diagnostics v_n = row_count;
  update public.merchants m set legal_entity_id = public.related_parent('account_entity', m.id)
   where m.legal_entity_id is distinct from public.related_parent('account_entity', m.id) and exists (select 1 from public.relationship_periods r where r.kind = 'account_entity' and r.child_id = m.id);
  get diagnostics v_m = row_count;
  perform set_config('mb.relationship', '', true);
  return v_n + v_m;
end $$;

-- Create a site. The same site sent twice returns the first one; a shared address asks before a second is made.
create or replace function public.create_site(p_entity uuid, p_site jsonb, p_separate boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_same public.sites; v_key text;
begin
  if not (public.is_staff() or public.is_backend()) then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if not public.is_backend() and not public.link_visible('legal_entity', p_entity) then raise exception 'Legal entity not found.'; end if;
  v_key := nullif(lower(regexp_replace(coalesce(p_site ->> 'street', '') || coalesce(p_site ->> 'postal_code', p_site ->> 'city', ''), '[^a-zA-Z0-9]', '', 'g')), '');
  perform pg_advisory_xact_lock(hashtextextended('site:' || coalesce(v_key, lower(p_site ->> 'name')), 0));
  select s.* into v_same from public.sites s
   where s.merged_into is null and lower(btrim(s.name)) = lower(btrim(p_site ->> 'name')) and s.address_key is not distinct from v_key
     and public.related_parent('site_entity', s.id) = p_entity limit 1;
  if found then return jsonb_build_object('id', v_same.id, 'existing', true); end if;
  if v_key is not null and coalesce(p_site ->> 'street', '') <> '' and not p_separate then
    select s.* into v_same from public.sites s where s.merged_into is null and s.address_key = v_key
       and (public.is_backend() or public.link_visible('site', s.id)) limit 1;
    if found then raise exception 'A location already uses this address: %. Confirm that this is a separate location.', v_same.name using errcode = 'P0001'; end if;
  end if;
  insert into public.sites (name, street, city, state, postal_code, phone, fax, email, website)
  values (btrim(p_site ->> 'name'), nullif(btrim(p_site ->> 'street'), ''), nullif(btrim(p_site ->> 'city'), ''), upper(nullif(btrim(p_site ->> 'state'), '')), nullif(btrim(p_site ->> 'postal_code'), ''),
          nullif(btrim(p_site ->> 'phone'), ''), nullif(btrim(p_site ->> 'fax'), ''), nullif(btrim(p_site ->> 'email'), ''), nullif(btrim(p_site ->> 'website'), '')) returning id into v_id;
  insert into public.relationship_periods (kind, child_id, parent_id, effective_from, reason)
  values ('site_entity', v_id, p_entity, coalesce((p_site ->> 'effective_from')::date, (now() at time zone 'America/New_York')::date), 'Created');
  return jsonb_build_object('id', v_id, 'existing', false);
end $$;
create or replace function public.merge_sites(p_keep uuid, p_drop uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare m record; v_today date := (now() at time zone 'America/New_York')::date;
begin
  if not public.is_owner() then raise exception 'Only the owner can merge locations.' using errcode = '42501'; end if;
  if p_keep = p_drop or not public.link_visible('site', p_keep) or not public.link_visible('site', p_drop)
     or exists (select 1 from public.sites where id in (p_keep, p_drop) and merged_into is not null) then raise exception 'Location not found.'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.merchants where site_id = p_drop and not public.merchant_is_public(id)) and not public.is_private_owner() then
    raise exception 'The designated owner has to complete this merge.' using errcode = '42501';
  end if;
  update public.merchants set site_id = p_keep where site_id = p_drop;
  update public.relationship_periods set effective_to = greatest(v_today, effective_from) where kind = 'site_entity' and child_id = p_drop and effective_to is null;
  update public.sites set merged_into = p_keep, archived_at = now() where id = p_drop;
end $$;

-- ---------------------------------------------------------------- shared contacts and the contact log
create table public.contacts (
  id uuid primary key default gen_random_uuid(),
  full_name text not null check (length(btrim(full_name)) between 2 and 160),
  email text, phone text, street text, city text, state text, postal_code text, notes text,
  verification_ref text check (verification_ref is null or verification_ref ~ '^[A-Za-z]{1,6}-[A-Za-z0-9-]{3,40}$'),
  merged_into uuid references public.contacts(id),
  archived_at timestamptz,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create trigger contacts_raw_ids before insert or update on public.contacts for each row execute function public.reject_raw_ids('full_name', 'notes', 'street', 'verification_ref');
create table public.contact_links (
  id uuid primary key default gen_random_uuid(),
  contact_id uuid not null references public.contacts(id),
  link_kind text not null check (link_kind in ('merchant', 'lead', 'site', 'legal_entity', 'group', 'iso', 'referral', 'application')),
  link_id uuid not null,
  role text not null check (role in ('primary', 'secondary', 'owner', 'signer', 'manager', 'accountant', 'bookkeeper', 'billing', 'applicant', 'other')),
  effective_from date not null default current_date,
  effective_to date,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null
);
create unique index contact_links_open_idx on public.contact_links (contact_id, link_kind, link_id, role) where effective_to is null;
create index contact_links_target_idx on public.contact_links (link_kind, link_id);
create or replace function public.contact_visible(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and (
    not exists (select 1 from public.contact_links l where l.contact_id = p_id)
    or exists (select 1 from public.contact_links l where l.contact_id = p_id and public.link_visible(l.link_kind, l.link_id))))
$$;
create table public.communications (
  id bigint generated always as identity primary key,
  contact_id uuid references public.contacts(id),
  link_kind text not null check (link_kind in ('merchant', 'lead', 'site', 'legal_entity', 'group', 'iso', 'referral', 'application')),
  link_id uuid not null,
  method text not null check (method in ('call', 'email', 'text', 'meeting', 'visit', 'note')),
  direction text not null default 'out' check (direction in ('in', 'out')),
  happened_at timestamptz not null default now() check (happened_at < now() + interval '1 day'),
  notes text not null check (length(btrim(notes)) >= 2),
  follow_up_on date,
  actor uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index communications_link_idx on public.communications (link_kind, link_id, happened_at desc);
create index communications_contact_idx on public.communications (contact_id);
create trigger communications_raw_ids before insert on public.communications for each row execute function public.reject_raw_ids('notes');
create trigger communications_append_only before update or delete on public.communications for each row execute function public.append_only();
create or replace function public.after_communication() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_day date := (new.happened_at at time zone 'America/New_York')::date;
begin
  if new.link_kind = 'merchant' then update public.merchants set last_contact_at = greatest(last_contact_at, v_day) where id = new.link_id;
  elsif new.link_kind = 'lead' then update public.leads set last_contact_at = greatest(last_contact_at, v_day) where id = new.link_id; end if;
  if new.follow_up_on is not null and new.actor is not null then
    insert into public.tasks (title, details, assigned_to, due_on, merchant_id, lead_id)
    values ('Follow up: ' || left(new.notes, 120), 'From a logged ' || new.method || '.', new.actor, new.follow_up_on,
            case when new.link_kind = 'merchant' then new.link_id end, case when new.link_kind = 'lead' then new.link_id end);
  end if;
  return null;
end $$;
create trigger after_communication after insert on public.communications for each row execute function public.after_communication();

-- Contacts entered on an account become shared contacts.
create or replace function public.share_merchant_contact() returns trigger
language plpgsql security definer set search_path = public as $$
declare v uuid; v_role text := case when new.role in ('primary', 'secondary', 'owner', 'signer', 'manager', 'accountant', 'bookkeeper', 'billing', 'applicant') then new.role else 'other' end;
begin
  if length(btrim(new.full_name)) < 2 then return null; end if;
  -- Same name and e-mail on accounts of the same visibility is the same person.
  select c.id into v from public.contacts c where new.email is not null and lower(c.email) = lower(new.email) and lower(btrim(c.full_name)) = lower(btrim(new.full_name)) and c.merged_into is null
     and not exists (select 1 from public.contact_links l where l.contact_id = c.id and l.link_kind = 'merchant' and public.merchant_is_public(l.link_id) <> public.merchant_is_public(new.merchant_id)) limit 1;
  if v is null then insert into public.contacts (full_name, email, phone) values (btrim(new.full_name), new.email, new.phone) returning id into v; end if;
  insert into public.contact_links (contact_id, link_kind, link_id, role) values (v, 'merchant', new.merchant_id, v_role) on conflict do nothing;
  return null;
end $$;
create trigger share_merchant_contact after insert on public.merchant_contacts for each row execute function public.share_merchant_contact();

-- ---------------------------------------------------------------- agent directory
create table public.partner_details (
  partner_id uuid primary key,
  partner_kind text not null check (partner_kind in ('iso', 'referral')),
  phone text, street text, city text, state text, postal_code text,
  tax_type text check (tax_type in ('individual', 'sole_proprietor', 'partnership', 'corporation', 'llc')),
  notes text,
  closed_on date, closed_reason text,
  updated_at timestamptz not null default now()
);
create trigger partner_details_raw_ids before insert or update on public.partner_details for each row execute function public.reject_raw_ids('notes', 'street');
create unique index iso_partners_code_ci on public.iso_partners (lower(code));

create or replace function public.close_partner(p_kind text, p_id uuid, p_on date, p_reason text) returns int
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not public.is_owner() then raise exception 'Only the owner can close a partner.' using errcode = '42501'; end if;
  if p_kind not in ('iso', 'referral') or not public.link_visible(p_kind, p_id) then raise exception 'Partner not found.'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  insert into public.partner_details (partner_id, partner_kind, closed_on, closed_reason) values (p_id, p_kind, p_on, btrim(p_reason))
  on conflict (partner_id) do update set closed_on = excluded.closed_on, closed_reason = excluded.closed_reason, updated_at = now();
  update public.profiles set active = false where active and ((p_kind = 'iso' and iso_partner_id = p_id) or (p_kind = 'referral' and referral_partner_id = p_id));
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- The tree as the caller may see it. It grants nothing: access and pay follow the account and its split rules only.
create or replace function public.partner_tree(p_day date default null) returns table (id uuid, kind text, name text, code text, parent_id uuid, since date, closed_on date, accounts bigint)
language sql stable security definer set search_path = public as $$
  with d as (select coalesce(p_day, (now() at time zone 'America/New_York')::date) as today),
  p as (select i.id, 'iso' kind, i.name, i.code from public.iso_partners i union all select r.id, 'referral', r.name, r.code from public.referral_partners r)
  select p.id, p.kind, p.name, p.code, r.parent_id, r.effective_from, x.closed_on,
         (select count(*) from public.merchants m where m.merged_into is null and (m.iso_partner_id = p.id or m.referral_partner_id = p.id)
             and (public.is_private_owner() or public.merchant_is_public(m.id)))
    from p cross join d
    left join public.partner_details x on x.partner_id = p.id
    left join lateral (select * from public.relationship_periods q where q.kind = 'partner_parent' and q.child_id = p.id and q.effective_from <= d.today and (q.effective_to is null or q.effective_to > d.today) order by q.effective_from desc limit 1) r on true
   where public.is_staff()
$$;

-- ---------------------------------------------------------------- staff: department, title, manager, module permissions
create table public.departments (id uuid primary key default gen_random_uuid(), name text not null unique check (length(btrim(name)) >= 2), archived_at timestamptz);
insert into public.departments (name) values ('Sales'), ('Operations'), ('Support'), ('Finance'), ('Compliance');
create table public.staff_records (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  department_id uuid references public.departments(id), job_title text, manager_id uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(), check (manager_id is distinct from profile_id)
);
create table public.module_grants (
  id bigint generated always as identity primary key,
  profile_id uuid not null references public.profiles(id) on delete cascade,
  module text not null check (module in ('merchants', 'applications', 'cases', 'partners', 'residuals', 'money', 'pricing', 'documents', 'equipment')),
  action text not null check (action in ('view', 'edit', 'send', 'export')),
  reason text, expires_at timestamptz,
  granted_by uuid default auth.uid() references public.profiles(id) on delete set null, granted_at timestamptz not null default now(),
  revoked_by uuid references public.profiles(id) on delete set null, revoked_at timestamptz
);
create unique index module_grants_open_idx on public.module_grants (profile_id, module, action) where revoked_at is null;

create or replace function public.module_ok(p_module text, p_action text) returns boolean
language sql stable security definer set search_path = public as $$
  -- Only employees are limited here. Partner, merchant and CPA logins have their own rules.
  select coalesce(public.my_role() <> 'staff', true) or exists (
    select 1 from public.module_grants g where g.profile_id = auth.uid() and g.module = p_module and g.action = p_action and g.revoked_at is null and (g.expires_at is null or g.expires_at > now()))
$$;
create or replace function public.require_module(p_module text, p_action text) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.module_ok(p_module, p_action) then raise exception 'You do not have permission for this. Ask the owner.' using errcode = '42501'; end if;
end $$;
-- An employee with no grants at all is not yet working here: every staff rule says no.
create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(case public.my_role() when 'owner' then true
                    when 'staff' then exists (select 1 from public.module_grants g where g.profile_id = auth.uid() and g.revoked_at is null and (g.expires_at is null or g.expires_at > now()))
                    else false end, false) and public.mfa_satisfied()
$$;

-- p_grants: {"merchants": ["view","edit"], ...}. The list replaces what the person had.
create or replace function public.set_module_grants(p_profile uuid, p_grants jsonb, p_reason text, p_expires timestamptz default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_added int; v_removed int; v_want text[];
begin
  if not (public.is_owner() or public.is_backend()) then raise exception 'Only the owner can change permissions.' using errcode = '42501'; end if;
  if p_profile = auth.uid() then raise exception 'You cannot change your own permissions.' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = p_profile and role = 'staff') then raise exception 'Choose an employee.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  select coalesce(array_agg(distinct x), '{}') into v_want from (
    select k || ':' || a x from jsonb_each(p_grants) e(k, v), jsonb_array_elements_text(e.v) a
    union select k || ':view' from jsonb_each(p_grants) e(k, v) where jsonb_array_length(e.v) > 0) q;
  update public.module_grants g set revoked_at = now(), revoked_by = auth.uid()
   where g.profile_id = p_profile and g.revoked_at is null and (g.module || ':' || g.action <> all (v_want) or g.expires_at is distinct from p_expires);
  get diagnostics v_removed = row_count;
  insert into public.module_grants (profile_id, module, action, reason, expires_at) select p_profile, split_part(w, ':', 1), split_part(w, ':', 2), btrim(p_reason), p_expires from unnest(v_want) w
  on conflict (profile_id, module, action) where revoked_at is null do nothing;
  get diagnostics v_added = row_count;
  return jsonb_build_object('added', v_added, 'removed', v_removed);
end $$;
create or replace function public.standard_grants() returns jsonb language sql immutable set search_path = public as $$
  select '{"merchants":["view","edit"],"applications":["view","edit"],"cases":["view","edit"],"partners":["view","edit"],"residuals":["view","edit"],"money":["view","edit"],"pricing":["view","edit"],"documents":["view","edit"],"equipment":["view","edit"]}'::jsonb
$$;
-- People who already work here keep what they had. Everyone added later starts with nothing.
insert into public.module_grants (profile_id, module, action, reason)
select p.id, e.key, a, 'Access held before module permissions' from public.profiles p, jsonb_each(public.standard_grants()) e, jsonb_array_elements_text(e.value) a where p.role = 'staff';

do $$
declare r record;
begin
  for r in select * from (values
    ('merchants', 'merchants'), ('merchant_notes', 'merchants'), ('merchant_contacts', 'merchants'), ('legal_entities', 'merchants'), ('business_owners', 'merchants'), ('sites', 'merchants'), ('merchant_groups', 'merchants'),
    ('leads', 'applications'), ('cases', 'cases'), ('case_events', 'cases'), ('partner_details', 'partners'),
    ('residual_lines', 'residuals'), ('deposits', 'money'), ('payee_periods', 'money'), ('payout_batches', 'money'), ('payout_items', 'money'), ('payee_bank_accounts', 'money'),
    ('pricing_schedules', 'pricing'), ('vault_documents', 'documents'), ('signing_envelopes', 'documents'), ('agreements', 'documents'), ('terminals', 'equipment')) t(tbl, module) loop
    execute format('alter table public.%I enable row level security', r.tbl);
    execute format('create policy %I on public.%I as restrictive for select to authenticated using ((select public.module_ok(%L, ''view'')))', r.tbl || '_module_view', r.tbl, r.module);
    execute format('create policy %I on public.%I as restrictive for insert to authenticated with check ((select public.module_ok(%L, ''edit'')))', r.tbl || '_module_insert', r.tbl, r.module);
    execute format('create policy %I on public.%I as restrictive for update to authenticated using ((select public.module_ok(%L, ''edit'')))', r.tbl || '_module_update', r.tbl, r.module);
    execute format('create policy %I on public.%I as restrictive for delete to authenticated using ((select public.module_ok(%L, ''edit'')))', r.tbl || '_module_delete', r.tbl, r.module);
  end loop;
end $$;

-- One export, one approval, one day.
create table public.export_requests (
  id uuid primary key default gen_random_uuid(),
  requested_by uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('merchants', 'residuals')), reason text not null check (length(btrim(reason)) >= 5),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'used')),
  decided_by uuid references public.profiles(id) on delete set null, decided_at timestamptz, expires_at timestamptz, created_at timestamptz not null default now()
);
create index export_requests_by_idx on public.export_requests (requested_by);
create or replace function public.decide_export(p_id uuid, p_approve boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner approves exports.' using errcode = '42501'; end if;
  update public.export_requests set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(), decided_at = now(), expires_at = now() + interval '24 hours'
   where id = p_id and status = 'pending' and requested_by <> auth.uid();
  if not found then raise exception 'Request not found.' using errcode = 'P0001'; end if;
end $$;
create or replace function public.use_export(p_kind text) returns boolean
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if not public.module_ok(case p_kind when 'merchants' then 'merchants' else 'residuals' end, 'view') then return false; end if;
  select id into v from public.export_requests where requested_by = auth.uid() and kind = p_kind and status = 'approved' and expires_at > now() order by decided_at limit 1 for update;
  if v is null then return false; end if;
  update public.export_requests set status = 'used' where id = v;
  return true;
end $$;

-- Invitations and resets: a one-time link, only its hash is stored.
create table public.invitations (
  id uuid primary key default gen_random_uuid(),
  kind text not null default 'invite' check (kind in ('invite', 'reset')),
  email text not null, profile_id uuid references public.profiles(id) on delete cascade,
  token_hash text not null unique check (length(token_hash) = 64),
  expires_at timestamptz not null, used_at timestamptz, revoked_at timestamptz,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index invitations_profile_idx on public.invitations (profile_id);
create or replace function public.claim_invitation(p_token_hash text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  update public.invitations i set used_at = now() where i.token_hash = p_token_hash and i.used_at is null and i.revoked_at is null and i.expires_at > now()
     and exists (select 1 from public.profiles p where p.id = i.profile_id and p.active) returning i.profile_id into v;
  return v;
end $$;

create or replace function public.log_event(p_action text, p_details jsonb default '{}'::jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not signed in.' using errcode = '42501'; end if;
  if p_action not in ('sign_in', 'sign_out', 'export', 'password_changed', 'mfa_enrolled', 'mfa_removed', 'access_denied') then
    raise exception 'Unknown audit event %', p_action;
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), p_action, 'app', auth.uid()::text, coalesce(p_details, '{}'::jsonb));
end $$;

-- Accounts are closed, never erased.
drop policy if exists merchants_owner_delete on public.merchants;
revoke delete on public.merchants from authenticated;

-- ---------------------------------------------------------------- admin assignments
alter table public.tasks
  add column due_at timestamptz, add column due_tz text not null default 'America/New_York',
  add column protected boolean not null default false, add column assigned_by uuid references public.profiles(id) on delete set null,
  add column work_state text check (work_state in ('assigned', 'acknowledged', 'in_progress', 'submitted', 'returned', 'accepted')),
  add column version int not null default 1, add column original_due_on date;
create index tasks_assigned_by_idx on public.tasks (assigned_by);
create table public.task_events (
  id bigint generated always as identity primary key, task_id uuid not null references public.tasks(id) on delete cascade,
  event text not null, note text, actor uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now()
);
create index task_events_task_idx on public.task_events (task_id);
create table public.task_requests (
  id bigint generated always as identity primary key, task_id uuid not null references public.tasks(id) on delete cascade,
  kind text not null check (kind in ('extension', 'reassign', 'cancel')), new_due_at timestamptz, new_assignee uuid references public.profiles(id) on delete cascade,
  reason text not null check (length(btrim(reason)) >= 3), task_version int not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'stale')),
  requested_by uuid not null default auth.uid() references public.profiles(id) on delete cascade, requested_at timestamptz not null default now(),
  decided_by uuid references public.profiles(id) on delete set null, decided_at timestamptz, decision_note text
);
create unique index task_requests_open_idx on public.task_requests (task_id, kind) where status = 'pending';

create or replace function public.task_open_to_me(t public.tasks) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_private_owner() or (public.is_staff() and not t.sanitized and public.merchant_is_public(t.merchant_id) and (t.lead_id is null or public.lead_is_public(t.lead_id)))
      or (t.sanitized and auth.uid() in (t.assigned_to, t.backup_to) and public.has_program_grant(t.program_id))
$$;
create or replace function public.guard_protected_task() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.due_at is not null and (tg_op = 'INSERT' or new.due_at is distinct from old.due_at) then new.due_on := (new.due_at at time zone new.due_tz)::date;
  elsif tg_op = 'UPDATE' and new.due_on is distinct from old.due_on then new.due_at := null; end if;
  if coalesce(current_setting('mb.task_internal', true), '') = 'on' then
    if tg_op = 'UPDATE' and (new.title, new.due_on, new.due_at, new.assigned_to, new.status) is distinct from (old.title, old.due_on, old.due_at, old.assigned_to, old.status) then new.version := old.version + 1; end if;
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.version := 1; new.original_due_on := new.due_on;
    new.protected := public.is_owner() and new.assigned_to is not null and new.assigned_to <> auth.uid();
    new.assigned_by := case when new.protected then auth.uid() end;
    new.work_state := case when new.protected then 'assigned' end;
    return new;
  end if;
  if old.protected and not public.is_backend() and auth.uid() is distinct from old.assigned_by and not public.is_designated_owner() then
    raise exception 'This was assigned by an administrator. Submit your work or ask for a change.' using errcode = '42501';
  end if;
  if (new.protected, new.assigned_by, new.version, new.original_due_on, new.work_state) is distinct from (old.protected, old.assigned_by, old.version, old.original_due_on, old.work_state) and not public.is_backend() then
    raise exception 'Use the task''s own buttons for this.' using errcode = 'P0001';
  end if;
  if not old.protected and new.assigned_to is distinct from old.assigned_to and public.is_owner() and new.assigned_to is not null and new.assigned_to <> auth.uid() and new.status = 'open' then
    new.protected := true; new.assigned_by := auth.uid(); new.work_state := 'assigned';
  elsif old.protected and new.assigned_to is distinct from old.assigned_to then new.work_state := 'assigned'; end if;
  if old.protected and new.status = 'done' and old.status <> 'done' and auth.uid() = old.assigned_to then
    raise exception 'Someone else has to accept your own work.' using errcode = '42501';
  end if;
  if (new.title, new.due_on, new.due_at, new.assigned_to, new.status) is distinct from (old.title, old.due_on, old.due_at, old.assigned_to, old.status) then new.version := old.version + 1; end if;
  return new;
end $$;
create trigger guard_protected_task before insert or update on public.tasks for each row execute function public.guard_protected_task();
create or replace function public.announce_task() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.protected and new.status = 'open' and new.assigned_to is not null and (tg_op = 'INSERT' or new.assigned_to is distinct from old.assigned_to or not old.protected) then
    insert into public.task_events (task_id, event) values (new.id, case when tg_op = 'INSERT' then 'assigned' else 'reassigned' end);
    perform public.raise_alert('task-assigned:' || new.id || ':' || new.version, 'task_assigned', 'info', 'user', new.assigned_to, 'New assignment: ' || new.title,
      case when new.due_on is null then null else 'Due ' || coalesce(to_char(new.due_at at time zone new.due_tz, 'Mon DD, HH12:MI AM'), to_char(new.due_on, 'Mon DD')) end, '/tasks/' || new.id);
  end if;
  return null;
end $$;
create trigger announce_task after insert or update on public.tasks for each row execute function public.announce_task();

create or replace function public.task_step(p_id uuid, p_step text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tasks;
begin
  select * into t from public.tasks where id = p_id for update;
  if not found or not public.task_open_to_me(t) then raise exception 'Task not found.'; end if;
  if not t.protected then raise exception 'This task does not need acceptance.' using errcode = 'P0001'; end if;
  if auth.uid() not in (t.assigned_to, coalesce(t.backup_to, t.assigned_to)) then raise exception 'Only the person assigned can do this.' using errcode = '42501'; end if;
  if t.status <> 'open' then raise exception 'This task is closed.' using errcode = 'P0001'; end if;
  if p_step not in ('acknowledged', 'in_progress', 'submitted') then raise exception 'Unknown step.'; end if;
  if t.work_state = 'submitted' then raise exception 'This is already waiting for acceptance.' using errcode = 'P0001'; end if;
  if p_step = 'submitted' and length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Say what was done.' using errcode = 'P0001'; end if;
  perform set_config('mb.task_internal', 'on', true);
  update public.tasks set work_state = p_step where id = p_id;
  perform set_config('mb.task_internal', '', true);
  insert into public.task_events (task_id, event, note) values (p_id, p_step, nullif(btrim(p_note), ''));
  if p_step = 'submitted' then perform public.raise_alert('task-submitted:' || p_id || ':' || t.version, 'task_submitted', 'info', 'user', t.assigned_by, 'Ready for your review: ' || t.title, p_note, '/tasks/' || p_id); end if;
end $$;
create or replace function public.can_decide_task(t public.tasks) returns boolean
language sql stable security definer set search_path = public as $$
  select t.protected and ((auth.uid() = t.assigned_by and public.is_owner()) or public.is_designated_owner())
$$;
create or replace function public.decide_task(p_id uuid, p_decision text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tasks;
begin
  select * into t from public.tasks where id = p_id for update;
  if not found or not public.task_open_to_me(t) then raise exception 'Task not found.'; end if;
  if not public.can_decide_task(t) then raise exception 'Only the person who assigned this, or the designated owner, can decide.' using errcode = '42501'; end if;
  if auth.uid() = t.assigned_to then raise exception 'Someone else has to accept your own work.' using errcode = '42501'; end if;
  if p_decision in ('return', 'reopen') and length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Say what is missing.' using errcode = 'P0001'; end if;
  if p_decision in ('accept', 'return') and (t.status <> 'open' or t.work_state <> 'submitted') then raise exception 'This task has not been submitted.' using errcode = 'P0001'; end if;
  if p_decision = 'reopen' and t.status = 'open' then raise exception 'This task is already open.' using errcode = 'P0001'; end if;
  if p_decision not in ('accept', 'return', 'reopen') then raise exception 'Unknown decision.'; end if;
  perform set_config('mb.task_internal', 'on', true);
  update public.tasks set status = case p_decision when 'accept' then 'done' else 'open' end, work_state = case p_decision when 'accept' then 'accepted' else 'returned' end where id = p_id;
  perform set_config('mb.task_internal', '', true);
  insert into public.task_events (task_id, event, note) values (p_id, case p_decision when 'accept' then 'accepted' when 'return' then 'returned' else 'reopened' end, nullif(btrim(p_note), ''));
  update public.alerts set resolved_at = now() where kind = 'task_submitted' and dedupe_key like 'task-submitted:' || p_id || ':%' and resolved_at is null;
  if p_decision <> 'accept' then perform public.raise_alert('task-returned:' || p_id || ':' || (select max(id) from public.task_events where task_id = p_id), 'task_returned', 'warning', 'user', t.assigned_to, 'Sent back: ' || t.title, p_note, '/tasks/' || p_id); end if;
end $$;
create or replace function public.request_task_change(p_id uuid, p_kind text, p_reason text, p_due timestamptz default null, p_to uuid default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare t public.tasks; v bigint;
begin
  select * into t from public.tasks where id = p_id for update;
  if not found or not public.task_open_to_me(t) then raise exception 'Task not found.'; end if;
  if not t.protected or t.status <> 'open' then raise exception 'Only an open assignment can be changed this way.' using errcode = 'P0001'; end if;
  if auth.uid() not in (t.assigned_to, coalesce(t.backup_to, t.assigned_to)) then raise exception 'Only the person assigned can ask.' using errcode = '42501'; end if;
  if p_kind = 'extension' and (p_due is null or p_due <= now()) then raise exception 'Give the new deadline.' using errcode = 'P0001'; end if;
  if p_kind = 'reassign' and not exists (select 1 from public.profiles where id = p_to and active and role in ('owner', 'staff')) then raise exception 'Choose an active team member.' using errcode = 'P0001'; end if;
  update public.task_requests set status = 'stale' where task_id = p_id and kind = p_kind and status = 'pending' and task_version <> t.version;
  insert into public.task_requests (task_id, kind, new_due_at, new_assignee, reason, task_version) values (p_id, p_kind, p_due, p_to, p_reason, t.version) returning id into v;
  insert into public.task_events (task_id, event, note) values (p_id, p_kind || '_requested', p_reason);
  perform public.raise_alert('task-request:' || v, 'task_request', 'info', 'user', t.assigned_by, 'Change requested: ' || t.title, p_reason, '/tasks/' || p_id);
  return v;
end $$;
-- Returns approved, rejected or stale. A request made against an older version of the task decides nothing.
create or replace function public.decide_task_request(p_id bigint, p_approve boolean, p_note text default null) returns text
language plpgsql security definer set search_path = public as $$
declare r public.task_requests; t public.tasks; v text;
begin
  select * into r from public.task_requests where id = p_id for update;
  if found then select * into t from public.tasks where id = r.task_id for update; end if;
  if t.id is null or not public.task_open_to_me(t) then raise exception 'Request not found.'; end if;
  if not public.can_decide_task(t) then raise exception 'Only the person who assigned this, or the designated owner, can decide.' using errcode = '42501'; end if;
  if r.requested_by = auth.uid() then raise exception 'You cannot approve your own request.' using errcode = '42501'; end if;
  if r.status <> 'pending' then return r.status; end if;
  v := case when r.task_version <> t.version or t.status <> 'open' then 'stale' when p_approve then 'approved' else 'rejected' end;
  if v = 'approved' and r.kind = 'reassign' and t.sanitized and not exists (select 1 from public.program_grants g where g.program_id = t.program_id and g.profile_id = r.new_assignee and g.revoked_at is null) then
    raise exception 'That person has no access to the program.' using errcode = 'P0001';
  end if;
  update public.task_requests set status = v, decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = p_id;
  if v = 'approved' then
    perform set_config('mb.task_internal', 'on', true);
    update public.tasks set due_at = case when r.kind = 'extension' then r.new_due_at else due_at end,
           work_state = case when r.kind = 'reassign' then 'assigned' else work_state end,
           backup_to = case when r.kind = 'reassign' then nullif(backup_to, r.new_assignee) else backup_to end,
           assigned_to = case when r.kind = 'reassign' then r.new_assignee else assigned_to end,
           status = case when r.kind = 'cancel' then 'cancelled' else status end where id = t.id;
    perform set_config('mb.task_internal', '', true);
  end if;
  insert into public.task_events (task_id, event, note) values (t.id, r.kind || '_' || v, p_note);
  update public.alerts set resolved_at = now() where dedupe_key = 'task-request:' || p_id and resolved_at is null;
  perform public.raise_alert('task-decision:' || p_id, 'task_decision', 'info', 'user', r.requested_by, 'Your request was ' || v || ': ' || t.title, p_note, '/tasks/' || t.id);
  return v;
end $$;

create or replace function public.next_recurring_task() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_next date := coalesce(new.due_on, current_date); v_step interval; v_flag text := coalesce(current_setting('mb.task_internal', true), '');
begin
  if new.status = 'done' and old.status <> 'done' and new.recurrence <> 'none' then
    v_step := case new.recurrence when 'daily' then interval '1 day' when 'weekly' then interval '7 days' else interval '1 month' end;
    loop v_next := (v_next + v_step)::date; exit when v_next > current_date; end loop;
    perform set_config('mb.task_internal', 'on', true);
    insert into public.tasks (title, details, assigned_to, backup_to, due_on, due_at, due_tz, lead_id, merchant_id, sanitized, program_id, recurrence, previous_task_id, protected, assigned_by, work_state, original_due_on)
    values (new.title, new.details, new.assigned_to, new.backup_to, v_next,
            case when new.due_at is not null then (v_next + (new.due_at at time zone new.due_tz)::time) at time zone new.due_tz end, new.due_tz,
            new.lead_id, new.merchant_id, new.sanitized, new.program_id, new.recurrence, new.id, new.protected, new.assigned_by, case when new.protected then 'assigned' end, v_next)
    on conflict (previous_task_id) where previous_task_id is not null do nothing;
    perform set_config('mb.task_internal', v_flag, true);
  end if;
  return null;
end $$;

create or replace function public.reassign_work(p_from uuid, p_to uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_tasks int; v_cases int; v_leads int; v_kept int;
begin
  if not (public.is_owner() or public.is_backend()) then
    raise exception 'Only the owner can reassign someone''s work.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.profiles where id = p_to and active and role in ('owner', 'staff')) then
    raise exception 'Choose an active team member.' using errcode = 'P0001';
  end if;
  -- Handing over everything a person had keeps each assignment's own deadline and assigner.
  perform set_config('mb.task_internal', 'on', true);
  update public.tasks t set assigned_to = p_to, backup_to = nullif(t.backup_to, p_to), work_state = case when t.protected then 'assigned' end
   where t.assigned_to = p_from and t.status = 'open'
     and (not t.sanitized or exists (select 1 from public.program_grants g where g.program_id = t.program_id and g.profile_id = p_to and g.revoked_at is null)
          or exists (select 1 from public.profiles p where p.id = p_to and p.is_designated_owner));
  get diagnostics v_tasks = row_count;
  perform set_config('mb.task_internal', '', true);
  select count(*) into v_kept from public.tasks where assigned_to = p_from and status = 'open';
  update public.cases set assigned_to = p_to, backup_to = nullif(backup_to, p_to) where assigned_to = p_from and status in ('open', 'waiting');
  get diagnostics v_cases = row_count;
  update public.leads set assigned_to = p_to where assigned_to = p_from and stage not in ('declined', 'withdrawn', 'closed', 'first_matched_residual');
  get diagnostics v_leads = row_count;
  if v_kept > 0 then
    perform public.raise_alert('reassign:' || p_from || ':' || current_date, 'reassignment', 'warning', 'private', null,
      v_kept || ' released task(s) need a new assignee', 'The backup has no access to the program, so these stayed where they are.', '/tasks?all=1');
  end if;
  insert into public.audit_log (actor_id, actor_email, action, table_name, record_id, new_data)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), 'reassign', 'profiles', p_from::text,
          jsonb_build_object('to', p_to, 'reason', p_reason, 'tasks', v_tasks, 'cases', v_cases, 'leads', v_leads));
  return jsonb_build_object('tasks', v_tasks, 'cases', v_cases, 'leads', v_leads, 'kept', v_kept);
end $$;

-- ---------------------------------------------------------------- carry existing data over
insert into public.relationship_periods (kind, child_id, parent_id, effective_from, reason)
select k, m.id, v, least(coalesce(m.effective_from, m.opened_on, m.created_at::date), current_date), 'Existing record'
  from public.merchants m cross join lateral (values ('account_entity', m.legal_entity_id), ('account_partner', m.iso_partner_id)) x(k, v) where v is not null;
do $$
declare r record; v uuid;
begin
  for r in select legal_entity_id, lower(btrim(location_name)) k, min(btrim(location_name)) nm, city, state, array_agg(id) ids, min(created_at)::date d
             from public.merchants where legal_entity_id is not null and nullif(btrim(location_name), '') is not null group by 1, 2, 4, 5 loop
    insert into public.sites (name, city, state) values (r.nm, r.city, r.state) returning id into v;
    insert into public.relationship_periods (kind, child_id, parent_id, effective_from, reason) values ('site_entity', v, r.legal_entity_id, r.d, 'Existing record');
    update public.merchants set site_id = v where id = any (r.ids);
  end loop;
  for r in select * from public.merchant_contacts loop
    select c.id into v from public.contacts c where r.email is not null and lower(c.email) = lower(r.email) and lower(c.full_name) = lower(btrim(r.full_name))
       and not exists (select 1 from public.contact_links l where l.contact_id = c.id and public.merchant_is_public(l.link_id) <> public.merchant_is_public(r.merchant_id)) limit 1;
    if v is null then insert into public.contacts (full_name, email, phone) values (case when length(btrim(r.full_name)) < 2 then 'Contact' else btrim(r.full_name) end, r.email, r.phone) returning id into v; end if;
    insert into public.contact_links (contact_id, link_kind, link_id, role) values (v, 'merchant', r.merchant_id, case when r.role in ('primary', 'secondary', 'owner', 'signer', 'manager', 'accountant', 'bookkeeper', 'billing', 'applicant') then r.role else 'other' end) on conflict do nothing;
  end loop;
end $$;

-- ---------------------------------------------------------------- security
do $$
declare t text;
begin
  foreach t in array array['merchant_groups', 'sites', 'relationship_periods', 'contacts', 'contact_links', 'communications', 'partner_details', 'departments', 'staff_records', 'module_grants', 'export_requests', 'invitations', 'task_events', 'task_requests'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
    if t not in ('invitations', 'task_events', 'communications') then
      execute format('create trigger audit_%s after insert or update or delete on public.%I for each row execute function public.write_audit()', t, t);
    end if;
  end loop;
end $$;
drop policy legal_entities_staff on public.legal_entities;
revoke delete on public.legal_entities from authenticated;
create policy legal_entities_select on public.legal_entities for select to authenticated using (public.link_visible('legal_entity', id));
create policy legal_entities_insert on public.legal_entities for insert to authenticated with check ((select public.is_staff()) and (not private or (select public.is_private_owner())));
create policy legal_entities_update on public.legal_entities for update to authenticated using (public.link_visible('legal_entity', id)) with check ((select public.is_staff()) and (not private or (select public.is_private_owner())));
drop policy business_owners_staff on public.business_owners;
create policy business_owners_staff on public.business_owners for all to authenticated using (public.link_visible('legal_entity', legal_entity_id)) with check (public.link_visible('legal_entity', legal_entity_id));

grant select, insert on public.merchant_groups to authenticated;
grant update (name, notes, private, archived_at) on public.merchant_groups to authenticated;
create policy groups_select on public.merchant_groups for select to authenticated using (public.link_visible('group', id) or created_by = (select auth.uid()));
create policy groups_insert on public.merchant_groups for insert to authenticated with check ((select public.is_staff()) and (not private or (select public.is_private_owner())));
create policy groups_update on public.merchant_groups for update to authenticated using (public.link_visible('group', id)) with check ((select public.is_staff()) and (not private or (select public.is_private_owner())));
grant select on public.sites to authenticated;
grant update (name, street, city, state, postal_code, phone, fax, email, website, archived_at) on public.sites to authenticated;
create policy sites_select on public.sites for select to authenticated using (public.link_visible('site', id));
create policy sites_update on public.sites for update to authenticated using (public.link_visible('site', id));
grant select on public.relationship_periods to authenticated;
create policy relationships_select on public.relationship_periods for select to authenticated using (public.relationship_visible(kind, child_id, parent_id));
grant select, insert, update on public.contacts to authenticated;
create policy contacts_select on public.contacts for select to authenticated using (public.contact_visible(id));
create policy contacts_insert on public.contacts for insert to authenticated with check ((select public.is_staff()));
create policy contacts_update on public.contacts for update to authenticated using (public.contact_visible(id));
grant select, insert on public.contact_links to authenticated;
grant update (effective_to, role) on public.contact_links to authenticated;
create policy contact_links_select on public.contact_links for select to authenticated using (public.link_visible(link_kind, link_id));
create policy contact_links_insert on public.contact_links for insert to authenticated with check (public.link_visible(link_kind, link_id) and public.contact_visible(contact_id));
create policy contact_links_update on public.contact_links for update to authenticated using (public.link_visible(link_kind, link_id));
grant select, insert on public.communications to authenticated;
create policy communications_select on public.communications for select to authenticated using (public.link_visible(link_kind, link_id));
create policy communications_insert on public.communications for insert to authenticated with check (public.link_visible(link_kind, link_id) and actor = (select auth.uid()) and (contact_id is null or public.contact_visible(contact_id)));
grant select, insert on public.partner_details to authenticated;
grant update (phone, street, city, state, postal_code, tax_type, notes, updated_at) on public.partner_details to authenticated;
create policy partner_details_select on public.partner_details for select to authenticated using ((select public.is_staff()));
create policy partner_details_write on public.partner_details for insert to authenticated with check ((select public.is_staff()) and closed_on is null and public.link_visible(partner_kind, partner_id));
create policy partner_details_update on public.partner_details for update to authenticated using ((select public.is_staff())) with check (public.link_visible(partner_kind, partner_id));
grant select, insert, update on public.departments to authenticated;
create policy departments_select on public.departments for select to authenticated using ((select public.is_staff()));
create policy departments_insert on public.departments for insert to authenticated with check ((select public.is_owner()));
create policy departments_update on public.departments for update to authenticated using ((select public.is_owner()));
grant select, insert, update on public.staff_records to authenticated;
create policy staff_records_select on public.staff_records for select to authenticated using ((select public.is_staff()));
create policy staff_records_insert on public.staff_records for insert to authenticated with check ((select public.is_owner()));
create policy staff_records_update on public.staff_records for update to authenticated using ((select public.is_owner()));
grant select on public.module_grants to authenticated;
create policy module_grants_select on public.module_grants for select to authenticated using (profile_id = (select auth.uid()) or (select public.is_owner()));
grant select, insert on public.export_requests to authenticated;
create policy export_requests_select on public.export_requests for select to authenticated using (requested_by = (select auth.uid()) or (select public.is_owner()));
create policy export_requests_insert on public.export_requests for insert to authenticated with check ((select public.is_staff()) and requested_by = (select auth.uid()) and status = 'pending' and decided_by is null and expires_at is null);
grant select (id, kind, email, profile_id, expires_at, used_at, revoked_at, created_by, created_at), insert, update (revoked_at) on public.invitations to authenticated;
create policy invitations_owner_select on public.invitations for select to authenticated using ((select public.is_owner()));
create policy invitations_owner_insert on public.invitations for insert to authenticated with check ((select public.is_owner()) and used_at is null and expires_at < now() + interval '8 days');
create policy invitations_owner_update on public.invitations for update to authenticated using ((select public.is_owner()));
grant select on public.task_events, public.task_requests to authenticated;
create policy task_events_select on public.task_events for select to authenticated using (exists (select 1 from public.tasks t where t.id = task_id));
create policy task_requests_select on public.task_requests for select to authenticated using (exists (select 1 from public.tasks t where t.id = task_id));

do $$
declare f text;
begin
  foreach f in array array['reject_raw_ids()', 'track_account_relationships()', 'apply_due_relationships()', 'after_communication()', 'share_merchant_contact()', 'claim_invitation(text)', 'guard_protected_task()', 'announce_task()', 'next_recurring_task()'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['related_parent(text, uuid, date)', 'entity_is_public(uuid)', 'site_is_public(uuid)', 'group_is_public(uuid)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['link_visible(text, uuid)', 'relationship_visible(text, uuid, uuid)', 'set_relationship(text, uuid, uuid, date, text)', 'create_site(uuid, jsonb, boolean)', 'merge_sites(uuid, uuid, text)', 'contact_visible(uuid)', 'close_partner(text, uuid, date, text)', 'partner_tree(date)',
    'module_ok(text, text)', 'require_module(text, text)', 'is_staff()', 'set_module_grants(uuid, jsonb, text, timestamptz)', 'standard_grants()', 'decide_export(uuid, boolean)', 'use_export(text)', 'log_event(text, jsonb)', 'task_open_to_me(public.tasks)', 'can_decide_task(public.tasks)', 'task_step(uuid, text, text)', 'decide_task(uuid, text, text)', 'request_task_change(uuid, text, text, timestamptz, uuid)', 'decide_task_request(bigint, boolean, text)', 'reassign_work(uuid, uuid, text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
