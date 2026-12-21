-- =============================================================================
-- V5.3 Launch — B1 built-in signing and the document vault
--   template version -> prefill from intake -> staff edits shown -> owner approval
--   -> secure link + one-time e-mail code -> consent + signature -> sealed PDF.
-- Link tokens, codes and signatures live in signing_secrets, which no app user can
-- read. Vault files are encrypted by the server before they reach the database.
-- =============================================================================

create table if not exists public.agreement_templates (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(btrim(name)) > 1),
  version     int not null check (version > 0),
  body        text not null check (length(btrim(body)) > 20),
  active      boolean not null default true,
  created_by  uuid references public.profiles(id) default auth.uid(),
  created_at  timestamptz not null default now(),
  unique (name, version)
);
create index if not exists agreement_templates_created_by_idx on public.agreement_templates (created_by);

create or replace function public.save_template(p_name text, p_body text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_version int;
begin
  if not public.is_owner() then raise exception 'Only the owner can change an agreement template.' using errcode = '42501'; end if;
  select coalesce(max(version), 0) + 1 into v_version from public.agreement_templates where name = btrim(p_name);
  update public.agreement_templates set active = false where name = btrim(p_name) and active;
  insert into public.agreement_templates (name, version, body) values (btrim(p_name), v_version, p_body) returning id into v_id;
  return v_id;
end $$;

create sequence if not exists public.envelope_number_seq;
create table if not exists public.signing_envelopes (
  id                 uuid primary key default gen_random_uuid(),
  ref                text not null unique default 'ENV-' || lpad(nextval('public.envelope_number_seq')::text, 5, '0'),
  template_id        uuid not null references public.agreement_templates(id),
  template_version   int not null,
  title              text not null,
  lead_id            uuid references public.leads(id),
  merchant_id        uuid references public.merchants(id),
  payee_kind         text check (payee_kind in ('iso', 'referral')),
  payee_id           uuid,
  prefill            jsonb not null default '{}'::jsonb,
  fields             jsonb not null default '{}'::jsonb,
  body               text not null,
  body_sha256        text not null,
  signer_name        text not null check (length(btrim(signer_name)) > 1),
  signer_email       text not null check (signer_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  signer_legal_name  text not null check (length(btrim(signer_legal_name)) > 1),
  status             text not null default 'draft'
                     check (status in ('draft', 'pending_approval', 'sent', 'viewed', 'signed', 'review', 'completed', 'declined', 'voided', 'expired')),
  approved_by        uuid references public.profiles(id),
  approved_at        timestamptz,
  expires_at         timestamptz,
  viewed_at          timestamptz,
  code_verified_at   timestamptz,
  consent_at         timestamptz,
  signed_at          timestamptz,
  signed_name        text,
  signed_legal_name  text,
  signed_email       text,
  signature_kind     text check (signature_kind in ('typed', 'drawn')),
  signed_ip          text,
  signed_agent       text,
  review_reason      text,
  status_note        text,
  completed_at       timestamptz,
  pdf_sha256         text,
  vault_document_id  uuid,
  private            boolean not null default false,
  created_by         uuid references public.profiles(id) default auth.uid(),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  check (num_nonnulls(lead_id, merchant_id, payee_id) = 1),
  check ((payee_kind is null) = (payee_id is null))
);
create index if not exists envelopes_status_idx on public.signing_envelopes (status, created_at desc);
create index if not exists envelopes_template_idx on public.signing_envelopes (template_id);
create index if not exists envelopes_lead_idx on public.signing_envelopes (lead_id);
create index if not exists envelopes_merchant_idx on public.signing_envelopes (merchant_id);
create index if not exists envelopes_approved_by_idx on public.signing_envelopes (approved_by);
create index if not exists envelopes_created_by_idx on public.signing_envelopes (created_by);
drop trigger if exists touch_envelopes on public.signing_envelopes;
create trigger touch_envelopes before update on public.signing_envelopes for each row execute function public.touch_updated_at();

create table if not exists public.signing_secrets (
  envelope_id      uuid primary key references public.signing_envelopes(id) on delete cascade,
  token_hash       text unique,
  code_hash        text,
  code_expires_at  timestamptz,
  code_attempts    int not null default 0,
  codes_sent       int not null default 0,
  code_window_at   timestamptz,
  session_hash     text,
  signature        text
);

create table if not exists public.signing_events (
  id           bigint generated always as identity primary key,
  envelope_id  uuid not null references public.signing_envelopes(id) on delete cascade,
  event        text not null,
  detail       text,
  ip           text,
  actor_id     uuid references public.profiles(id),
  created_at   timestamptz not null default now()
);
create index if not exists signing_events_envelope_idx on public.signing_events (envelope_id, id);
create index if not exists signing_events_actor_idx on public.signing_events (actor_id);
drop trigger if exists signing_events_append_only on public.signing_events;
create trigger signing_events_append_only before update on public.signing_events for each row execute function public.append_only();

create or replace function public.lead_or_merchant_private(p_lead uuid, p_merchant uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select not public.merchant_is_public(p_merchant) or (p_lead is not null and not public.lead_is_public(p_lead))
$$;

-- What intake already knows. Bank and tax numbers are never prefilled.
create or replace function public.envelope_prefill(p_lead_id uuid, p_merchant_id uuid, p_payee_kind text, p_payee_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_lead_id is not null then
    select jsonb_build_object('dba_name', dba_name, 'legal_name', coalesce(legal_name, dba_name), 'signer_name', coalesce(owner_name, contact_name, ''),
                              'signer_email', coalesce(contact_email, ''), 'phone', coalesce(contact_phone, '')) into v
      from public.leads where id = p_lead_id and (public.is_private_owner() or public.lead_is_public(id));
  elsif p_merchant_id is not null then
    select jsonb_build_object('dba_name', dba_name, 'legal_name', coalesce(legal_name, dba_name), 'signer_name', coalesce(contact_name, ''),
                              'signer_email', coalesce(contact_email, ''), 'phone', coalesce(contact_phone, ''), 'mid', mid) into v
      from public.merchants where id = p_merchant_id and public.staff_can_see_merchant(id);
  elsif p_payee_kind = 'iso' then
    select jsonb_build_object('dba_name', name, 'legal_name', name, 'signer_name', coalesce(contact_name, ''), 'signer_email', coalesce(contact_email, ''),
                              'split', default_split_pct || '%') into v from public.iso_partners where id = p_payee_id;
  else
    select jsonb_build_object('dba_name', name, 'legal_name', name, 'signer_name', coalesce(contact_name, ''), 'signer_email', coalesce(contact_email, '')) into v
      from public.referral_partners where id = p_payee_id;
  end if;
  if v is null then raise exception 'Record not found.'; end if;
  return v || jsonb_build_object('date', to_char(current_date, 'Mon DD, YYYY'));
end $$;

create or replace function public.render_template(p_body text, p_fields jsonb)
returns text language plpgsql immutable set search_path = public as $$
declare k text; v text := p_body; v_open text;
begin
  for k in select jsonb_object_keys(p_fields) loop v := replace(v, '{{' || k || '}}', coalesce(p_fields ->> k, '')); end loop;
  select string_agg(distinct x[1], ', ') into v_open from regexp_matches(v, '\{\{([a-z_]+)\}\}', 'g') x;
  if v_open is not null then raise exception 'Fill in these fields first: %', v_open using errcode = 'P0001'; end if;
  return v;
end $$;

create or replace function public.save_envelope(p_id uuid, p_template_id uuid, p_lead_id uuid, p_merchant_id uuid, p_payee_kind text, p_payee_id uuid, p_fields jsonb)
returns uuid language plpgsql security definer set search_path = public, extensions as $$
declare v_t public.agreement_templates; v_pre jsonb; v_body text; v_id uuid := p_id; e public.signing_envelopes; v_f jsonb;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_id is not null then
    select * into e from public.signing_envelopes where id = p_id for update;
    if not found or not public.item_visible(e.private, e.merchant_id) then raise exception 'Agreement not found.'; end if;
    if e.status not in ('draft', 'pending_approval') then raise exception 'This agreement was already sent. Void it and start a new one.' using errcode = 'P0001'; end if;
    p_template_id := e.template_id; v_pre := e.prefill;
  else
    v_pre := public.envelope_prefill(p_lead_id, p_merchant_id, p_payee_kind, p_payee_id);
  end if;
  select * into v_t from public.agreement_templates where id = p_template_id;
  if not found then raise exception 'Choose a template.' using errcode = 'P0001'; end if;
  v_f := v_pre || coalesce(p_fields, '{}');
  v_body := public.render_template(v_t.body, v_f);
  if p_id is null then
    insert into public.signing_envelopes (template_id, template_version, title, lead_id, merchant_id, payee_kind, payee_id, prefill, fields, body, body_sha256,
                                          signer_name, signer_email, signer_legal_name, private)
    values (v_t.id, v_t.version, v_t.name, p_lead_id, p_merchant_id, p_payee_kind, p_payee_id, v_pre, v_f, v_body, encode(sha256(convert_to(v_body, 'UTF8')), 'hex'),
            btrim(v_f ->> 'signer_name'), lower(btrim(v_f ->> 'signer_email')), btrim(v_f ->> 'legal_name'), public.lead_or_merchant_private(p_lead_id, p_merchant_id))
    returning id into v_id;
    insert into public.signing_events (envelope_id, event, detail, actor_id) values (v_id, 'created', v_t.name || ' v' || v_t.version, auth.uid());
  else
    update public.signing_envelopes set fields = v_f, body = v_body, body_sha256 = encode(sha256(convert_to(v_body, 'UTF8')), 'hex'), status = 'draft',
           signer_name = btrim(v_f ->> 'signer_name'), signer_email = lower(btrim(v_f ->> 'signer_email')), signer_legal_name = btrim(v_f ->> 'legal_name') where id = v_id;
    insert into public.signing_events (envelope_id, event, detail, actor_id) values (v_id, 'edited', 'Fields changed; approval is needed again', auth.uid());
  end if;
  return v_id;
end $$;

create or replace function public.submit_envelope(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes;
begin
  select * into e from public.signing_envelopes where id = p_id for update;
  if not found or not public.item_visible(e.private, e.merchant_id) then raise exception 'Agreement not found.'; end if;
  if e.status <> 'draft' then raise exception 'Only a draft can be submitted.' using errcode = 'P0001'; end if;
  update public.signing_envelopes set status = 'pending_approval' where id = p_id;
  insert into public.signing_events (envelope_id, event, actor_id) values (p_id, 'submitted', auth.uid());
  perform public.raise_alert('envelope:' || p_id, 'approval', 'info', case when e.private then 'private' else 'owner' end, null,
                             e.ref || ' is waiting for your approval', e.title, '/signing/' || p_id);
end $$;

-- p_body_sha256 is what the owner had on screen: a later edit cannot slip through.
create or replace function public.approve_envelope(p_id uuid, p_body_sha256 text, p_token_hash text, p_link text, p_days int default 14)
returns void language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes;
begin
  if not public.is_owner() then raise exception 'Only the owner can approve and send an agreement.' using errcode = '42501'; end if;
  select * into e from public.signing_envelopes where id = p_id for update;
  if not found or not public.item_visible(e.private, e.merchant_id) then raise exception 'Agreement not found.'; end if;
  if e.status <> 'pending_approval' then raise exception 'This agreement is not waiting for approval.' using errcode = 'P0001'; end if;
  if e.body_sha256 <> p_body_sha256 then raise exception 'The agreement changed after you opened it. Read it again before approving.' using errcode = 'P0001'; end if;
  if length(coalesce(p_token_hash, '')) <> 64 then raise exception 'Invalid link.'; end if;
  update public.signing_envelopes set status = 'sent', approved_by = auth.uid(), approved_at = now(), expires_at = now() + make_interval(days => greatest(1, least(p_days, 60))) where id = p_id;
  insert into public.signing_secrets (envelope_id, token_hash) values (p_id, p_token_hash)
  on conflict (envelope_id) do update set token_hash = excluded.token_hash, code_hash = null, session_hash = null, signature = null;
  insert into public.outbox_messages (to_email, subject, body, kind, secret)
  values (e.signer_email, 'Please sign: ' || e.title, format(E'Hello %s,\n\nMerchant Bloom has sent you an agreement to read and sign:\n%s\n\nYou will be asked for a one-time code sent to this address. The link works for %s days.', e.signer_name, p_link, p_days), 'signing_link', true);
  insert into public.signing_events (envelope_id, event, detail, actor_id) values (p_id, 'approved_and_sent', 'To ' || e.signer_email, auth.uid());
  update public.alerts set resolved_at = now() where dedupe_key = 'envelope:' || p_id and resolved_at is null;
end $$;

create or replace function public.void_envelope(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes;
begin
  select * into e from public.signing_envelopes where id = p_id for update;
  if not found or not public.item_visible(e.private, e.merchant_id) then raise exception 'Agreement not found.'; end if;
  if e.status = 'completed' then raise exception 'A completed agreement cannot be voided.' using errcode = 'P0001'; end if;
  if e.status not in ('draft', 'pending_approval') and not public.is_owner() then raise exception 'Only the owner can void a sent agreement.' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 3 then raise exception 'Give a reason.' using errcode = 'P0001'; end if;
  update public.signing_envelopes set status = 'voided', status_note = btrim(p_reason) where id = p_id;
  delete from public.signing_secrets where envelope_id = p_id;
  insert into public.signing_events (envelope_id, event, detail, actor_id) values (p_id, 'voided', btrim(p_reason), auth.uid());
end $$;

-- ---- Signer side: called only by the server, never by a browser -----------------
create or replace function public.signer_open(p_token_hash text, p_ip text, p_agent text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes;
begin
  select x.* into e from public.signing_envelopes x join public.signing_secrets s on s.envelope_id = x.id where s.token_hash = p_token_hash for update of x;
  if not found then return null; end if;
  if e.status in ('sent', 'viewed') and e.expires_at < now() then
    update public.signing_envelopes set status = 'expired' where id = e.id;
    insert into public.signing_events (envelope_id, event) values (e.id, 'expired');
    return jsonb_build_object('status', 'expired');
  end if;
  if e.status = 'sent' then
    update public.signing_envelopes set status = 'viewed', viewed_at = now() where id = e.id;
    insert into public.signing_events (envelope_id, event, detail, ip) values (e.id, 'link_opened', left(p_agent, 200), p_ip);
    e.status := 'viewed';
  end if;
  return jsonb_build_object('id', e.id, 'ref', e.ref, 'status', e.status, 'title', e.title,
    'email_hint', regexp_replace(e.signer_email, '^(.).*(@.*)$', '\1•••\2'));
end $$;

create or replace function public.signer_send_code(p_token_hash text, p_code_hash text, p_code text)
returns text language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes; s public.signing_secrets;
begin
  select * into s from public.signing_secrets where token_hash = p_token_hash for update;
  if not found then return 'invalid'; end if;
  select * into e from public.signing_envelopes where id = s.envelope_id;
  if e.status <> 'viewed' or e.expires_at < now() then return 'closed'; end if;
  if s.code_window_at > now() - interval '1 hour' and s.codes_sent >= 5 then return 'too_many'; end if;
  update public.signing_secrets set code_hash = p_code_hash, code_expires_at = now() + interval '10 minutes', code_attempts = 0,
         codes_sent = case when code_window_at > now() - interval '1 hour' then codes_sent + 1 else 1 end,
         code_window_at = case when code_window_at > now() - interval '1 hour' then code_window_at else now() end where envelope_id = e.id;
  insert into public.outbox_messages (to_email, subject, body, kind, secret)
  values (e.signer_email, 'Your signing code', 'Your one-time code is ' || p_code || '. It works for 10 minutes. If you did not ask for it, ignore this message.', 'signing_code', true);
  insert into public.signing_events (envelope_id, event) values (e.id, 'code_sent');
  return 'sent';
end $$;

create or replace function public.signer_verify_code(p_token_hash text, p_code_hash text, p_session_hash text, p_ip text)
returns text language plpgsql security definer set search_path = public as $$
declare s public.signing_secrets;
begin
  select * into s from public.signing_secrets where token_hash = p_token_hash for update;
  if not found then return 'invalid'; end if;
  if s.code_hash is null or s.code_expires_at < now() then return 'expired'; end if;
  if s.code_attempts >= 5 then return 'too_many'; end if;
  if s.code_hash <> p_code_hash then
    update public.signing_secrets set code_attempts = code_attempts + 1 where envelope_id = s.envelope_id;
    insert into public.signing_events (envelope_id, event, ip) values (s.envelope_id, 'wrong_code', p_ip);
    return 'wrong';
  end if;
  update public.signing_secrets set code_hash = null, session_hash = p_session_hash where envelope_id = s.envelope_id;
  update public.signing_envelopes set code_verified_at = now() where id = s.envelope_id;
  insert into public.signing_events (envelope_id, event, ip) values (s.envelope_id, 'code_verified', p_ip);
  return 'ok';
end $$;

create or replace function public.signer_document(p_token_hash text, p_session_hash text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('title', e.title, 'ref', e.ref, 'body', e.body, 'status', e.status, 'template_version', e.template_version)
    from public.signing_envelopes e join public.signing_secrets s on s.envelope_id = e.id
   where s.token_hash = p_token_hash and s.session_hash = p_session_hash and s.session_hash is not null
$$;

create or replace function public.norm_name(p text)
returns text language sql immutable set search_path = public as $$
  select btrim(regexp_replace(regexp_replace(lower(coalesce(p, '')), '[^a-z0-9 ]', '', 'g'), '\s+', ' ', 'g'))
$$;

create or replace function public.signer_complete(p_token_hash text, p_session_hash text, p_name text, p_legal_name text, p_email text, p_consent boolean,
                                                  p_kind text, p_signature text, p_ip text, p_agent text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes; s public.signing_secrets; v_bad text;
begin
  select * into s from public.signing_secrets where token_hash = p_token_hash for update;
  if not found or s.session_hash is null or s.session_hash is distinct from p_session_hash then return jsonb_build_object('result', 'invalid'); end if;
  select * into e from public.signing_envelopes where id = s.envelope_id for update;
  -- A repeated submit changes nothing.
  if e.status in ('signed', 'completed', 'review') then return jsonb_build_object('result', 'already', 'status', e.status, 'id', e.id); end if;
  if e.status <> 'viewed' or e.expires_at < now() then return jsonb_build_object('result', 'closed'); end if;
  if not coalesce(p_consent, false) then return jsonb_build_object('result', 'consent'); end if;
  if p_kind not in ('typed', 'drawn') or length(coalesce(p_signature, '')) < 2 or length(p_signature) > 400000 then return jsonb_build_object('result', 'signature'); end if;
  if encode(sha256(convert_to(e.body, 'UTF8')), 'hex') <> e.body_sha256 then v_bad := 'agreement text does not match what was approved'; end if;
  if not exists (select 1 from public.agreement_templates t where t.id = e.template_id and t.version = e.template_version) then v_bad := concat_ws('; ', v_bad, 'template version'); end if;
  if public.norm_name(p_name) <> public.norm_name(e.signer_name) then v_bad := concat_ws('; ', v_bad, format('signer name "%s" (expected "%s")', left(p_name, 100), e.signer_name)); end if;
  if public.norm_name(p_legal_name) <> public.norm_name(e.signer_legal_name) then v_bad := concat_ws('; ', v_bad, format('business name "%s" (expected "%s")', left(p_legal_name, 100), e.signer_legal_name)); end if;
  if lower(btrim(p_email)) <> e.signer_email then v_bad := concat_ws('; ', v_bad, 'e-mail address'); end if;
  update public.signing_envelopes set status = case when v_bad is null then 'signed' else 'review' end, review_reason = v_bad, consent_at = now(), signed_at = now(),
         signed_name = left(btrim(p_name), 200), signed_legal_name = left(btrim(p_legal_name), 200), signed_email = left(lower(btrim(p_email)), 200),
         signature_kind = p_kind, signed_ip = p_ip, signed_agent = left(p_agent, 300) where id = e.id;
  update public.signing_secrets set signature = p_signature where envelope_id = e.id;
  insert into public.signing_events (envelope_id, event, detail, ip) values (e.id, 'consent_and_signature', p_kind, p_ip);
  if v_bad is not null then
    insert into public.signing_events (envelope_id, event, detail) values (e.id, 'mismatch', v_bad);
    perform public.raise_alert('envelope-review:' || e.id, 'signing_review', 'warning', case when e.private then 'private' else 'owner' end, null,
                               e.ref || ': the signer''s details do not match', v_bad, '/signing/' || e.id);
  end if;
  return jsonb_build_object('result', case when v_bad is null then 'signed' else 'review' end, 'id', e.id);
end $$;

create or replace function public.signer_decline(p_token_hash text, p_session_hash text, p_reason text)
returns text language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  update public.signing_envelopes e set status = 'declined', status_note = left(btrim(p_reason), 500)
    from public.signing_secrets s where s.envelope_id = e.id and s.token_hash = p_token_hash and s.session_hash = p_session_hash and e.status = 'viewed' returning e.id into v_id;
  if v_id is null then return 'closed'; end if;
  insert into public.signing_events (envelope_id, event, detail) values (v_id, 'declined', left(btrim(p_reason), 500));
  return 'declined';
end $$;

create or replace function public.resolve_signing_review(p_id uuid, p_accept boolean, p_note text)
returns text language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes;
begin
  if not public.is_owner() then raise exception 'Only the owner can decide a signing review.' using errcode = '42501'; end if;
  select * into e from public.signing_envelopes where id = p_id for update;
  if not found or not public.item_visible(e.private, e.merchant_id) then raise exception 'Agreement not found.'; end if;
  if e.status <> 'review' then raise exception 'This agreement is not in review.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then raise exception 'Record how you checked the signer.' using errcode = 'P0001'; end if;
  update public.signing_envelopes set status = case when p_accept then 'signed' else 'voided' end, status_note = btrim(p_note) where id = p_id;
  if not p_accept then delete from public.signing_secrets where envelope_id = p_id; end if;
  insert into public.signing_events (envelope_id, event, detail, actor_id) values (p_id, case when p_accept then 'review_accepted' else 'review_rejected' end, btrim(p_note), auth.uid());
  update public.alerts set resolved_at = now() where dedupe_key = 'envelope-review:' || p_id and resolved_at is null;
  return case when p_accept then 'signed' else 'voided' end;
end $$;

-- ---------------------------------------------------------------------------
-- Vault
-- ---------------------------------------------------------------------------
create sequence if not exists public.vault_number_seq;
create table if not exists public.vault_documents (
  id                 uuid primary key default gen_random_uuid(),
  ref                text not null unique default 'V-' || lpad(nextval('public.vault_number_seq')::text, 5, '0'),
  kind               text not null check (kind in ('agreement', 'id', 'w9', 'bank_proof', 'other')),
  lead_id            uuid references public.leads(id),
  merchant_id        uuid references public.merchants(id),
  payee_kind         text check (payee_kind in ('iso', 'referral')),
  payee_id           uuid,
  envelope_id        uuid unique references public.signing_envelopes(id),
  payee_document_id  bigint references public.payee_documents(id),
  file_name          text not null,
  mime               text not null,
  size_bytes         int not null,
  sha256             text not null,
  status             text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  reviewed_by        uuid references public.profiles(id),
  reviewed_at        timestamptz,
  expires_on         date,
  private            boolean not null default false,
  uploaded_by        uuid references public.profiles(id),
  created_at         timestamptz not null default now(),
  retain_until       date not null default (current_date + interval '7 years')::date,
  purged_at          timestamptz,
  purged_by          uuid references public.profiles(id),
  purge_reason       text,
  check (num_nonnulls(lead_id, merchant_id, payee_id) = 1)
);
create index if not exists vault_lead_idx on public.vault_documents (lead_id);
create index if not exists vault_merchant_idx on public.vault_documents (merchant_id);
create index if not exists vault_payee_idx on public.vault_documents (payee_kind, payee_id);
create index if not exists vault_payee_doc_idx on public.vault_documents (payee_document_id);
create index if not exists vault_reviewed_by_idx on public.vault_documents (reviewed_by);
create index if not exists vault_uploaded_by_idx on public.vault_documents (uploaded_by);
create index if not exists vault_purged_by_idx on public.vault_documents (purged_by);
alter table public.signing_envelopes drop constraint if exists signing_envelopes_vault_document_id_fkey;
alter table public.signing_envelopes add constraint signing_envelopes_vault_document_id_fkey foreign key (vault_document_id) references public.vault_documents(id);
create index if not exists envelopes_vault_idx on public.signing_envelopes (vault_document_id);

create table if not exists public.vault_blobs (
  document_id  uuid primary key references public.vault_documents(id) on delete cascade,
  key_id       text not null,
  iv           text not null,
  tag          text not null,
  ciphertext   text not null
);
create table if not exists public.vault_reviewers (
  profile_id  uuid primary key references public.profiles(id) on delete cascade,
  granted_by  uuid references public.profiles(id) default auth.uid(),
  granted_at  timestamptz not null default now()
);
create index if not exists vault_reviewers_granted_by_idx on public.vault_reviewers (granted_by);
create table if not exists public.vault_access_log (
  id           bigint generated always as identity primary key,
  document_id  uuid,
  actor_id     uuid,
  allowed      boolean not null,
  created_at   timestamptz not null default now()
);
create index if not exists vault_access_doc_idx on public.vault_access_log (document_id);
create index if not exists vault_access_actor_idx on public.vault_access_log (actor_id);

create or replace function public.can_open_vault(p_document_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select d.purged_at is null and (public.is_private_owner()
                      or (not d.private and public.merchant_is_public(d.merchant_id)
                          and (public.is_owner() or (public.is_staff() and exists (select 1 from public.vault_reviewers r where r.profile_id = auth.uid())))))
                     from public.vault_documents d where d.id = p_document_id), false)
$$;

-- Returns false instead of raising, so the refused attempt stays in the log.
create or replace function public.open_vault_document(p_document_id uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare v_ok boolean := public.can_open_vault(p_document_id);
begin
  insert into public.vault_access_log (document_id, actor_id, allowed) values (p_document_id, auth.uid(), v_ok);
  return v_ok;
end $$;

create or replace function public.store_vault_document(p_actor uuid, p_doc jsonb, p_blob jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_payee_doc bigint;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if p_doc ->> 'payee_id' is not null and p_doc ->> 'kind' in ('id', 'agreement', 'w9', 'bank_proof') then
    insert into public.payee_documents (payee_kind, payee_id, doc_type, file_name) values (p_doc ->> 'payee_kind', (p_doc ->> 'payee_id')::uuid, p_doc ->> 'kind', 'In the vault')
    returning id into v_payee_doc;
    update public.payee_documents set uploaded_by = p_actor where id = v_payee_doc;
  end if;
  insert into public.vault_documents (kind, lead_id, merchant_id, payee_kind, payee_id, envelope_id, payee_document_id, file_name, mime, size_bytes, sha256, expires_on, private, uploaded_by)
  values (p_doc ->> 'kind', (p_doc ->> 'lead_id')::uuid, (p_doc ->> 'merchant_id')::uuid, p_doc ->> 'payee_kind', (p_doc ->> 'payee_id')::uuid, (p_doc ->> 'envelope_id')::uuid, v_payee_doc,
          left(p_doc ->> 'file_name', 200), p_doc ->> 'mime', (p_doc ->> 'size_bytes')::int, p_doc ->> 'sha256', (p_doc ->> 'expires_on')::date,
          public.lead_or_merchant_private((p_doc ->> 'lead_id')::uuid, (p_doc ->> 'merchant_id')::uuid), p_actor)
  returning id into v_id;
  insert into public.vault_blobs (document_id, key_id, iv, tag, ciphertext) values (v_id, p_blob ->> 'key_id', p_blob ->> 'iv', p_blob ->> 'tag', p_blob ->> 'ciphertext');
  return v_id;
end $$;

-- Seals a signed envelope exactly once, however often it is called.
create or replace function public.finalize_envelope(p_id uuid, p_doc jsonb, p_blob jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e public.signing_envelopes; v_doc uuid;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into e from public.signing_envelopes where id = p_id for update;
  if not found then raise exception 'Agreement not found.'; end if;
  if e.status = 'completed' then return jsonb_build_object('result', 'already', 'document_id', e.vault_document_id); end if;
  if e.status <> 'signed' then raise exception 'This agreement is not signed.' using errcode = 'P0001'; end if;
  v_doc := public.store_vault_document(e.created_by, p_doc || jsonb_build_object('kind', 'agreement', 'envelope_id', e.id, 'lead_id', e.lead_id, 'merchant_id', e.merchant_id,
                                       'payee_kind', e.payee_kind, 'payee_id', e.payee_id), p_blob);
  update public.vault_documents set status = 'verified', reviewed_by = e.approved_by, reviewed_at = now() where id = v_doc;
  update public.signing_envelopes set status = 'completed', completed_at = now(), pdf_sha256 = p_doc ->> 'sha256', vault_document_id = v_doc where id = p_id;
  -- The link itself keeps working so the signer sees "completed".
  update public.signing_secrets set signature = null, session_hash = null, code_hash = null where envelope_id = p_id;
  insert into public.signing_events (envelope_id, event, detail) values (p_id, 'completed', 'PDF SHA-256 ' || (p_doc ->> 'sha256'));
  return jsonb_build_object('result', 'completed', 'document_id', v_doc);
end $$;

create or replace function public.review_vault_document(p_id uuid, p_verified boolean)
returns void language plpgsql security definer set search_path = public as $$
declare d public.vault_documents;
begin
  if not public.can_open_vault(p_id) then raise exception 'Document not found.'; end if;
  update public.vault_documents set status = case when p_verified then 'verified' else 'rejected' end, reviewed_by = auth.uid(), reviewed_at = now() where id = p_id returning * into d;
  if d.payee_document_id is not null and public.is_owner() then
    perform public.verify_payee_document(d.payee_document_id, p_verified, 'Reviewed in the vault, ' || d.ref);
  end if;
end $$;

create or replace function public.purge_vault_document(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() or not public.can_open_vault(p_id) then raise exception 'Document not found.'; end if;
  if length(btrim(coalesce(p_reason, ''))) < 5 then raise exception 'Record why this file is being removed.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.vault_documents where id = p_id and retain_until > current_date) and p_reason not ilike 'legal request:%' then
    raise exception 'This file must be kept until its retention date. Start the reason with "Legal request:" to override.' using errcode = 'P0001';
  end if;
  delete from public.vault_blobs where document_id = p_id;
  update public.vault_documents set purged_at = now(), purged_by = auth.uid(), purge_reason = btrim(p_reason), file_name = 'removed' where id = p_id;
end $$;

-- ---------------------------------------------------------------------------
-- RLS, audit, grants
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['agreement_templates', 'signing_envelopes', 'signing_secrets', 'signing_events', 'vault_documents', 'vault_blobs', 'vault_reviewers', 'vault_access_log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  foreach t in array array['agreement_templates', 'vault_reviewers', 'vault_documents'] loop
    execute format('drop trigger if exists audit_%1$s on public.%1$I', t);
    execute format('create trigger audit_%1$s after insert or update or delete on public.%1$I for each row execute function public.write_audit()', t);
  end loop;
end $$;
create policy templates_select on public.agreement_templates for select to authenticated using (public.is_staff());
grant select on public.agreement_templates to authenticated;
create policy envelopes_select on public.signing_envelopes for select to authenticated using (public.item_visible(private, merchant_id));
grant select on public.signing_envelopes to authenticated;
create policy signing_events_select on public.signing_events for select to authenticated using (exists (select 1 from public.signing_envelopes e where e.id = envelope_id));
grant select on public.signing_events to authenticated;
create policy vault_documents_select on public.vault_documents for select to authenticated using (public.item_visible(private, merchant_id));
grant select (id, ref, kind, lead_id, merchant_id, payee_kind, payee_id, envelope_id, status, reviewed_by, reviewed_at, expires_on, private, created_at, retain_until, purged_at)
  on public.vault_documents to authenticated;
create policy vault_reviewers_select on public.vault_reviewers for select to authenticated using (public.is_owner());
create policy vault_reviewers_insert on public.vault_reviewers for insert to authenticated with check (public.is_owner());
create policy vault_reviewers_delete on public.vault_reviewers for delete to authenticated using (public.is_owner());
grant select, insert, delete on public.vault_reviewers to authenticated;
create policy vault_log_select on public.vault_access_log for select to authenticated using (public.is_owner());
grant select on public.vault_access_log to authenticated;
grant usage on all sequences in schema public to service_role;

do $$
declare f text;
begin
  foreach f in array array['lead_or_merchant_private(uuid, uuid)', 'render_template(text, jsonb)', 'norm_name(text)', 'signer_open(text, text, text)', 'signer_send_code(text, text, text)',
     'signer_verify_code(text, text, text, text)', 'signer_document(text, text)', 'signer_complete(text, text, text, text, text, boolean, text, text, text, text)', 'signer_decline(text, text, text)',
     'store_vault_document(uuid, jsonb, jsonb)', 'finalize_envelope(uuid, jsonb, jsonb)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['save_template(text, text)', 'envelope_prefill(uuid, uuid, text, uuid)', 'save_envelope(uuid, uuid, uuid, uuid, text, uuid, jsonb)', 'submit_envelope(uuid)',
     'approve_envelope(uuid, text, text, text, int)', 'void_envelope(uuid, text)', 'resolve_signing_review(uuid, boolean, text)', 'can_open_vault(uuid)', 'open_vault_document(uuid)',
     'review_vault_document(uuid, boolean)', 'purge_vault_document(uuid, text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;
