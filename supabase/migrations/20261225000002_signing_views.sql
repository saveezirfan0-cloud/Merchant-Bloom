-- Who sees which document [DS03], and corrections of a request that is already out [DS08].
--
-- A package is split into one DocuSign envelope for every group of documents that the same people may see.
-- Nobody is ever a recipient of an envelope that holds a document they may not see, so the separation does not
-- depend on DocuSign's "document visibility", which is an account setting and is limited with templates.
-- A package that everyone may see in full is still one envelope, with the same id as before.

create or replace function pg_temp.patch(p_fn text, p_old text, p_new text) returns void language plpgsql as $$
declare v_def text; v_oid oid; n int;
begin
  select count(*), min(oid::bigint)::oid into n, v_oid from pg_proc where pronamespace = 'public'::regnamespace and proname = p_fn;
  if n <> 1 then raise exception 'Expected one function named %, found %', p_fn, n; end if;
  v_def := pg_get_functiondef(v_oid);
  if (length(v_def) - length(replace(v_def, p_old, ''))) / length(p_old) <> 1 then raise exception 'Could not change %', p_fn; end if;
  execute replace(v_def, p_old, p_new);
end $$;

-- ================================================================ tables
-- planned: not out, may be sent. waiting: paid for and approved, goes out when the envelopes in waits_for are complete.
create table public.ds_parts (
  id uuid primary key, envelope_id uuid not null references public.ds_envelopes(id) on delete cascade, position int not null, documents int[] not null, waits_for int[] not null default '{}',
  status text not null default 'planned' check (status in ('planned', 'waiting', 'sending', 'sent', 'viewed', 'partly_signed', 'completed', 'declined', 'expired', 'voided', 'undelivered')),
  external_id text unique, tries int not null default 0, send_started_at timestamptz, sent_at timestamptz, completed_at timestamptz, last_event_at timestamptz, status_note text,
  filing text not null default 'none' check (filing in ('none', 'waiting', 'failed', 'filed')), filing_tries int not null default 0, certificate_id uuid references public.vault_documents(id),
  void_reason text, void_at timestamptz, unique (envelope_id, position)
);
create index ds_parts_status_idx on public.ds_parts (status);
create index ds_parts_certificate_idx on public.ds_parts (certificate_id);
create table public.ds_part_people (
  part_id uuid not null references public.ds_parts(id) on delete cascade, envelope_id uuid not null references public.ds_envelopes(id) on delete cascade, position int not null,
  status text not null default 'waiting' check (status in ('waiting', 'sent', 'viewed', 'signed', 'declined', 'undelivered')), status_at timestamptz, primary key (part_id, position)
);
create index ds_part_people_envelope_idx on public.ds_part_people (envelope_id);
create table public.ds_changes (
  id bigint generated always as identity primary key, envelope_id uuid not null references public.ds_envelopes(id) on delete cascade, kind text not null check (kind in ('person', 'expiry')),
  position int, old_name text, old_email text, name text, email text check (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'), old_expires_on date, expires_on date, reason text not null check (length(btrim(reason)) >= 5),
  status text not null check (status in ('pending_approval', 'sending', 'done', 'refused', 'rejected')), note text, started_at timestamptz,
  requested_by uuid default auth.uid() references public.profiles(id) on delete set null, created_at timestamptz not null default now(), decided_by uuid references public.profiles(id) on delete set null, decided_at timestamptz, done_at timestamptz,
  check (case kind when 'person' then position is not null and name is not null and email is not null else expires_on is not null end)
);
-- One correction at a time, so two of them cannot cross.
create unique index ds_changes_open_idx on public.ds_changes (envelope_id) where status in ('pending_approval', 'sending');
create index ds_changes_envelope_idx on public.ds_changes (envelope_id);

alter table public.ds_envelopes drop constraint ds_envelopes_status_check;
alter table public.ds_envelopes add constraint ds_envelopes_status_check check (status in ('draft', 'pending_approval', 'ready', 'sending', 'partly_sent', 'sent', 'viewed', 'partly_signed', 'completed', 'declined', 'expired', 'voided', 'undelivered'));
-- Two envelopes of one package can report the same event. Older events belong to the only envelope there was.
alter table public.ds_events add column part int;
alter table public.ds_events drop constraint ds_events_envelope_id_event_key_key;
create unique index ds_events_key_idx on public.ds_events (envelope_id, (coalesce(part, 1)), event_key);

-- ================================================================ the split
-- The first envelope keeps the id of the package and every id can be worked out again: it is how DocuSign is asked whether a send arrived.
create function public.ds_split(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.ds_parts where envelope_id = p_id and status <> 'planned') then raise exception 'This was already sent.' using errcode = 'P0001'; end if;
  delete from public.ds_parts where envelope_id = p_id;
  insert into public.ds_parts (id, envelope_id, position, documents)
  select case when n = 1 then p_id else md5(p_id || ':' || n)::uuid end, p_id, n, docs from (
    select row_number() over (order by min(doc)) n, array_agg(doc order by doc) docs from (
      select d.position doc, (select array_agg(r.position order by r.position) from public.ds_recipients r where r.envelope_id = p_id and (r.documents is null or d.position = any (r.documents))) who
        from public.ds_documents d where d.envelope_id = p_id) v group by who) g;
  insert into public.ds_part_people (part_id, envelope_id, position)
  select p.id, p_id, r.position from public.ds_parts p join public.ds_recipients r on r.envelope_id = p_id and (r.documents is null or p.documents[1] = any (r.documents)) where p.envelope_id = p_id;
  -- Inside an envelope DocuSign keeps the order. People who share no document go one after another as whole envelopes. Nobody waits for a copy.
  update public.ds_parts q set waits_for = w.list from (
    select b.part_id, array_agg(distinct p.position order by p.position) list
      from public.ds_part_people a join public.ds_recipients x on x.envelope_id = p_id and x.position = a.position and x.role <> 'copy' join public.ds_parts p on p.id = a.part_id
      join public.ds_part_people b on b.envelope_id = p_id and b.part_id <> a.part_id join public.ds_recipients y on y.envelope_id = p_id and y.position = b.position and x.routing < y.routing
     where a.envelope_id = p_id and not exists (select 1 from public.ds_part_people s join public.ds_part_people t on t.part_id = s.part_id where s.envelope_id = p_id and s.position = x.position and t.position = y.position)
     group by b.part_id) w where q.id = w.part_id;
end $$;

-- Existing packages: what was not sent yet is worked out, what is out becomes the one envelope of its package.
do $$
declare e public.ds_envelopes;
begin
  for e in select * from public.ds_envelopes loop
    if e.status in ('draft', 'pending_approval', 'ready') then perform public.ds_split(e.id); continue; end if;
    insert into public.ds_parts (id, envelope_id, position, documents, status, external_id, tries, send_started_at, sent_at, completed_at, last_event_at, status_note, filing, filing_tries)
    values (e.id, e.id, 1, coalesce((select array_agg(position order by position) from public.ds_documents where envelope_id = e.id), '{}'), e.status, e.external_id, 1, e.send_started_at, e.sent_at, e.completed_at, e.last_event_at, e.status_note, e.filing, e.filing_tries);
    insert into public.ds_part_people (part_id, envelope_id, position, status, status_at) select e.id, e.id, r.position, r.status, r.status_at from public.ds_recipients r where r.envelope_id = e.id;
  end loop;
end $$;

-- The package follows its envelopes: complete only when every one is, and pending while anything is still open.
create function public.ds_roll(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
declare v record; v_status text;
begin
  select count(*) n, count(*) filter (where status = 'planned') planned, count(*) filter (where status in ('planned', 'waiting')) inside, array_agg(status) s, array_agg(filing) f, max(filing_tries) tries, max(completed_at) done, max(last_event_at) seen, min(sent_at) sent,
         left(string_agg(case when (select count(*) from public.ds_parts where envelope_id = p_id) > 1 then 'Envelope ' || position || ': ' else '' end || status_note, '. ' order by position), 300) note
    into v from public.ds_parts where envelope_id = p_id;
  v_status := case when 'completed' = all (v.s) then 'completed' when 'voided' = any (v.s) then 'voided' when 'declined' = any (v.s) then 'declined' when 'expired' = any (v.s) then 'expired'
    when 'sending' = any (v.s) then 'sending' when v.inside = v.n then 'ready' when v.planned > 0 then 'partly_sent' when 'undelivered' = any (v.s) then 'undelivered'
    when v.s && '{completed,partly_signed}' then 'partly_signed' when 'viewed' = any (v.s) then 'viewed' else 'sent' end;
  update public.ds_envelopes set status = v_status, status_note = v.note, sent_at = coalesce(sent_at, v.sent), last_event_at = v.seen, completed_at = case when v_status = 'completed' then v.done end, filing_tries = v.tries,
         filing = case when 'failed' = any (v.f) then 'failed' when v_status <> 'completed' then 'none' when 'filed' = all (v.f) then 'filed' else 'waiting' end where id = p_id;
  update public.ds_recipients r set status = x.status, status_at = x.at from (
    select position, max(status_at) at, case when bool_or(status = 'undelivered') then 'undelivered' when bool_or(status = 'declined') then 'declined' when bool_and(status = 'signed') then 'signed' when bool_or(status in ('signed', 'viewed')) then 'viewed' when bool_or(status = 'sent') then 'sent' else 'waiting' end status
      from public.ds_part_people where envelope_id = p_id group by position) x
   where r.envelope_id = p_id and r.position = x.position and (r.status, r.status_at) is distinct from (x.status, x.at);
end $$;

-- ================================================================ preparing
select pg_temp.patch('ds_problems', $q$  if exists (select 1 from public.ds_recipients where envelope_id = p_id and documents is not null) then v := v || 'Someone may see only some of the documents. Send those in a separate envelope'::text; end if;$q$,
$q$  for r in select name from public.ds_recipients where envelope_id = p_id and documents = '{}' order by position loop v := v || (r.name || ' sees none of the documents. Choose at least one, or remove this person'); end loop;
  if exists (with recursive w(a, b) as (select position, unnest(waits_for) from public.ds_parts where envelope_id = p_id union select w.a, unnest(p.waits_for) from w join public.ds_parts p on p.envelope_id = p_id and p.position = w.b) select 1 from w where a = b) then
    v := v || 'The signing order cannot be kept: people who share no document would wait for each other. Give them the same order number, or let them see the same document'::text; end if;$q$);
select pg_temp.patch('ds_problems', $q$    if r.needs_company_signer and not exists (select 1 from public.ds_recipients where envelope_id = p_id and role = 'company_signer') then$q$,
$q$    if exists (select 1 from public.ds_recipients where envelope_id = p_id and role in ('signer', 'guarantor')) and not exists (select 1 from public.ds_recipients where envelope_id = p_id and role <> 'copy' and (documents is null or r.position = any (documents))) then v := v || (r.title || ': nobody who signs may see it'); end if;
    if r.needs_company_signer and not exists (select 1 from public.ds_recipients where envelope_id = p_id and role = 'company_signer' and (documents is null or r.position = any (documents))) then$q$);
select pg_temp.patch('ds_save', $q$  if v_id is null then
$q$, $q$  if nullif(p ->> 'replaces_id', '') is not null and not public.ds_visible((p ->> 'replaces_id')::uuid) then raise exception 'Envelope not found.'; end if;
  if v_id is null then
$q$);
-- An empty choice stays empty. Before, it became "everything".
select pg_temp.patch('ds_save', $q$then (select array_agg(x::int) from jsonb_array_elements_text(j -> 'documents') x) end);$q$, $q$then (select coalesce(array_agg(distinct x::int order by x::int), '{}') from jsonb_array_elements_text(j -> 'documents') x) end);$q$);
select pg_temp.patch('ds_save', $q$  update public.ds_envelopes set content_hash$q$, $q$  if exists (select 1 from public.ds_recipients r, unnest(r.documents) x where r.envelope_id = e.id and not exists (select 1 from public.ds_documents d where d.envelope_id = e.id and d.position = x)) then raise exception 'Choose documents of this package.' using errcode = 'P0001'; end if;
  update public.ds_recipients set documents = null where envelope_id = e.id and cardinality(documents) = (select count(*) from public.ds_documents where envelope_id = e.id);
  perform public.ds_split(e.id);
  update public.ds_envelopes set content_hash$q$);

-- ================================================================ sending
-- Reserves every envelope of the package that is not out yet. What went out before is never touched again.
create or replace function public.ds_begin_send(p_id uuid, p_hash text, p_accept_unknown boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; s public.ds_settings; v text[]; n int; v_left int;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'send');
  select * into e from public.ds_envelopes where id = p_id for update;
  if not found or not public.ds_visible(p_id) then raise exception 'Envelope not found.'; end if;
  if e.status in ('sending', 'sent', 'viewed', 'partly_signed', 'completed') then return jsonb_build_object('go', false, 'status', e.status); end if;
  if e.status not in ('ready', 'partly_sent') then raise exception 'This package is not ready to send.' using errcode = 'P0001'; end if;
  if p_hash is distinct from public.ds_hash(p_id) or (e.sensitive and e.approved_hash is distinct from p_hash) then raise exception 'The package changed. It needs a fresh approval.' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.ds_parts where envelope_id = p_id) then perform public.ds_split(p_id); end if;
  v := public.ds_problems(p_id); if cardinality(v) > 0 then raise exception '%', array_to_string(v, '. ') using errcode = 'P0001'; end if;
  if exists (select 1 from public.ds_parts where envelope_id = e.replaces_id and status in ('waiting', 'sending', 'sent', 'viewed', 'partly_signed', 'undelivered')) then raise exception 'The earlier package can still be signed. Void it first, so nobody signs both.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.ds_changes where envelope_id = p_id and status in ('pending_approval', 'sending')) then raise exception 'A correction is still open. Finish it first.' using errcode = 'P0001'; end if;
  select * into s from public.ds_settings for update;
  if not s.enabled or s.account_ref is null then raise exception 'DocuSign is not connected. The owner connects the company account in Settings.' using errcode = 'P0001'; end if;
  if s.environment <> e.environment then raise exception 'This package was prepared for the % account.', e.environment using errcode = 'P0001'; end if;
  select count(*) into n from public.ds_parts where envelope_id = p_id and status = 'planned'; v_left := s.allowance - s.used - n;
  if s.allowance is null and not (p_accept_unknown and public.is_owner()) then raise exception 'The remaining allowance is unknown. The owner has to confirm the possible charge.' using errcode = 'P0001'; end if;
  if v_left < 0 and coalesce(s.overage_approved_until, '-infinity') < public.eastern_today() then
    raise exception '% The owner has to approve extra envelopes first.', case when s.used >= s.allowance then 'The allowance is used up.' else format('This package needs %s envelopes and the allowance has %s left.', n, s.allowance - s.used) end using errcode = 'P0001'; end if;
  update public.ds_settings set used = used + n where id;
  if v_left <= s.warn_at then perform public.raise_alert('ds-allowance:' || coalesce(s.period_start::text, ''), 'signing', 'warning', 'owner', null, 'DocuSign allowance is running low', greatest(v_left, 0) || ' envelopes left', '/settings'); end if;
  update public.ds_parts p set status = case when w.held then 'waiting' else 'sending' end, send_started_at = case when not w.held then now() end, tries = tries + case when w.held then 0 else 1 end, status_note = null
    from (select q.id, exists (select 1 from public.ds_parts b where b.envelope_id = p_id and b.position = any (q.waits_for) and b.status <> 'completed') held from public.ds_parts q where q.envelope_id = p_id and q.status = 'planned') w where p.id = w.id;
  update public.ds_envelopes set send_started_at = now(), sent_by = auth.uid() where id = p_id;
  perform public.ds_roll(p_id);
  return jsonb_build_object('go', true);
end $$;
-- p_id here and in ds_payload and ds_filed is one envelope of the package.
create or replace function public.ds_sent(p_id uuid, p_external text, p_error text default null, p_certain boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare p public.ds_parts; n int := 1; m int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform 1 from public.ds_envelopes where id = (select envelope_id from public.ds_parts where id = p_id) for update;
  select * into p from public.ds_parts where id = p_id for update; if not found or p.status <> 'sending' then return; end if;
  if p_external is not null then
    update public.ds_parts set status = 'sent', external_id = p_external, sent_at = now(), status_note = null where id = p_id;
    -- Kept on the package for the first envelope, so the version of the app before this one still finds it.
    update public.ds_envelopes set external_id = p_external where id = p_id;
    insert into public.ds_events (envelope_id, part, event_key, event, happened_at) values (p.envelope_id, p.position, 'sent', 'sent', now()) on conflict do nothing;
    update public.ds_part_people x set status = 'sent', status_at = now() from public.ds_recipients r where x.part_id = p_id and x.status = 'waiting' and r.envelope_id = p.envelope_id and r.position = x.position
       and r.routing = (select min(o.routing) from public.ds_recipients o join public.ds_part_people y on y.part_id = p_id and y.position = o.position where o.envelope_id = p.envelope_id);
  elsif p_certain then
    -- DocuSign refused it, so nothing went out and the envelope is not used.
    update public.ds_parts set status = case when void_reason is null then 'planned' else 'voided' end, send_started_at = null, status_note = left(p_error, 300) where id = p_id;
    -- When nothing of the package is out, it can be edited again, so nothing stays reserved.
    if not exists (select 1 from public.ds_parts where envelope_id = p.envelope_id and status not in ('planned', 'waiting')) then
      update public.ds_parts set status = 'planned' where envelope_id = p.envelope_id and status = 'waiting'; get diagnostics m = row_count; n := n + m;
    end if;
    update public.ds_settings set used = greatest(used - n, 0) where id;
  else update public.ds_parts set status_note = 'No clear answer from DocuSign. Checking before anything is sent again.' where id = p_id; end if;
  perform public.ds_roll(p.envelope_id);
end $$;
-- Takes the envelopes whose turn has come. They were approved, confirmed and counted together with the first one.
create function public.ds_next() returns setof uuid language plpgsql security definer set search_path = public as $$
declare r record; e public.ds_envelopes; n int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  for r in select id, envelope_id from public.ds_parts where status = 'waiting' order by envelope_id, position loop
    select * into e from public.ds_envelopes where id = r.envelope_id for update;
    continue when e.status in ('declined', 'voided', 'expired', 'sending') or not exists (select 1 from public.ds_parts where id = r.id and status = 'waiting');
    if e.expires_on <= public.eastern_today() then
      update public.ds_parts set status = 'expired', status_note = 'The expiry date passed before its turn' where envelope_id = e.id and status = 'waiting'; get diagnostics n = row_count;
      update public.ds_settings set used = greatest(used - n, 0) where id;
      perform public.ds_roll(e.id); continue;
    end if;
    continue when exists (select 1 from public.ds_parts p join public.ds_parts b on b.envelope_id = e.id and b.position = any (p.waits_for) where p.id = r.id and b.status <> 'completed')
      or exists (select 1 from public.ds_changes where envelope_id = e.id and status in ('pending_approval', 'sending'))
      or not exists (select 1 from public.ds_settings where enabled and account_ref is not null and environment = e.environment);
    update public.ds_parts set status = 'sending', send_started_at = now(), tries = tries + 1 where id = r.id;
    update public.ds_envelopes set send_started_at = now() where id = e.id;
    perform public.ds_roll(e.id); return next r.id;
  end loop;
end $$;
-- What the server sends or files: one envelope with only its own documents and people. When a package is split, the subject names only those documents.
create or replace function public.ds_payload(p_id uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select case when public.is_backend() then to_jsonb(e) || jsonb_build_object('id', p.id, 'envelope_id', e.id, 'part', p.position, 'status', p.status, 'external_id', p.external_id, 'send_started_at', p.send_started_at, 'sent_at', p.sent_at, 'tries', p.tries,
    'ref', e.ref || case when c.n > 1 then '-' || p.position else '' end, 'title', case when c.n > 1 then (select left(string_agg(d.title, ', ' order by d.position), 100) from public.ds_documents d where d.envelope_id = e.id and d.position = any (p.documents)) else e.title end,
    'documents', (select jsonb_agg(to_jsonb(d) || jsonb_build_object('external_id', t.external_id, 'fields', t.fields, 'kind', t.kind) order by d.position) from public.ds_documents d join public.ds_templates t on t.id = d.template_id where d.envelope_id = e.id and d.position = any (p.documents)),
    'recipients', (select jsonb_agg(to_jsonb(r) - 'documents' || jsonb_build_object('status', x.status) order by r.routing, r.position) from public.ds_recipients r join public.ds_part_people x on x.part_id = p.id and x.position = r.position where r.envelope_id = e.id), 'account_ref', (select account_ref from public.ds_settings)) end
    from public.ds_parts p join public.ds_envelopes e on e.id = p.envelope_id cross join lateral (select count(*) n from public.ds_parts where envelope_id = e.id) c where p.id = p_id
$$;

-- ================================================================ what DocuSign reports
-- p_recipient: the person's number in the package, which stays the same when the address is corrected, or the address.
create or replace function public.ds_event(p_external text, p_account text, p_environment text, p_key text, p_event text, p_at timestamptz, p_recipient text default null, p_detail text default null) returns text
language plpgsql security definer set search_path = public as $$
declare p public.ds_parts; v_rank int; v_new int; v_applied boolean; v_status text; v_who int[]; v_email text;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  if not exists (select 1 from public.ds_settings where account_ref = p_account and environment = p_environment) then return 'wrong_account'; end if;
  perform 1 from public.ds_envelopes where id = (select envelope_id from public.ds_parts where external_id = p_external) for update;
  select * into p from public.ds_parts where external_id = p_external for update; if not found then return 'unknown_envelope'; end if;
  if exists (select 1 from public.ds_events where envelope_id = p.envelope_id and coalesce(part, 1) = p.position and event_key = p_key) then return 'duplicate'; end if;
  select coalesce(array_agg(x.position), '{}'), max(r.email) into v_who, v_email from public.ds_part_people x join public.ds_recipients r on r.envelope_id = x.envelope_id and r.position = x.position where x.part_id = p.id and p_recipient in (x.position::text, r.email, lower(r.email));
  if p_recipient is not null and v_who = '{}' then return 'unknown_recipient'; end if;
  v_status := case p_event when 'delivered' then 'viewed' when 'signed' then 'partly_signed' when 'completed' then 'completed' when 'declined' then 'declined' when 'expired' then 'expired' when 'voided' then 'voided' when 'undelivered' then 'undelivered' when 'sent' then 'sent' end;
  v_rank := case p.status when 'sent' then 1 when 'undelivered' then 0 when 'viewed' then 2 when 'partly_signed' then 3 else 9 end; v_new := case v_status when 'sent' then 1 when 'undelivered' then 2 when 'viewed' then 2 when 'partly_signed' then 3 when 'declined' then 8 when 'expired' then 8 when 'voided' then 8 when 'completed' then 8 else 0 end;
  if p_event = 'completed' and exists (select 1 from public.ds_part_people x join public.ds_recipients r on r.envelope_id = x.envelope_id and r.position = x.position where x.part_id = p.id and r.role <> 'copy' and x.status <> 'signed' and x.position <> all (v_who)) then v_status := null; v_new := 0; end if;
  v_applied := v_new > v_rank;
  insert into public.ds_events (envelope_id, part, event_key, event, recipient, happened_at, detail, applied) values (p.envelope_id, p.position, p_key, p_event, coalesce(v_email, p_recipient), p_at, left(p_detail, 300), v_applied or p_recipient is not null);
  if p_recipient is not null then
    update public.ds_part_people set status = case p_event when 'delivered' then 'viewed' when 'signed' then 'signed' when 'completed' then 'signed' when 'declined' then 'declined' when 'undelivered' then 'undelivered' when 'sent' then 'sent' else status end, status_at = p_at
     where part_id = p.id and position = any (v_who) and status not in ('signed', 'declined') and not (status = 'viewed' and p_event in ('sent'));
  end if;
  if v_applied then
    update public.ds_parts set status = v_status, last_event_at = p_at, completed_at = case when v_status = 'completed' then p_at else completed_at end, filing = case when v_status = 'completed' then 'waiting' else filing end, status_note = left(p_detail, 300) where id = p.id;
  end if;
  perform public.ds_roll(p.envelope_id);
  return case when v_applied then 'applied' else 'recorded' end;
end $$;
create or replace function public.ds_filed(p_id uuid, p_documents jsonb, p_error text default null) returns void
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; p public.ds_parts; j jsonb;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into e from public.ds_envelopes where id = (select envelope_id from public.ds_parts where id = p_id) for update;
  select * into p from public.ds_parts where id = p_id for update;
  if not found or p.status <> 'completed' or p.filing = 'filed' then return; end if;
  if p_error is not null then update public.ds_parts set filing = 'failed', filing_tries = filing_tries + 1, status_note = left(p_error, 300) where id = p_id; perform public.ds_roll(e.id); return; end if;
  if not exists (select 1 from jsonb_array_elements(p_documents) x where x ->> 'part' = 'certificate')
     or (select array_agg((x ->> 'position')::int order by (x ->> 'position')::int) from jsonb_array_elements(p_documents) x where x ->> 'part' = 'document') is distinct from p.documents then raise exception 'The certificate or a document is missing.' using errcode = 'P0001'; end if;
  for j in select * from jsonb_array_elements(p_documents) loop
    if not exists (select 1 from public.vault_documents d join public.vault_blobs b on b.document_id = d.id where d.id = (j ->> 'vault_document_id')::uuid and d.sha256 = j ->> 'sha256') then raise exception 'A document was not stored correctly.' using errcode = 'P0001'; end if;
    if j ->> 'part' = 'document' then update public.ds_documents set vault_document_id = (j ->> 'vault_document_id')::uuid where envelope_id = e.id and position = (j ->> 'position')::int;
    else update public.ds_parts set certificate_id = (j ->> 'vault_document_id')::uuid where id = p_id; end if;
    insert into public.ds_events (envelope_id, part, event_key, event, happened_at, detail) values (e.id, p.position, 'filed:' || (j ->> 'part') || ':' || coalesce(j ->> 'position', ''), 'filed', now(), (j ->> 'part') || ' ' || (select ref from public.vault_documents where id = (j ->> 'vault_document_id')::uuid)) on conflict do nothing;
  end loop;
  update public.ds_parts set filing = 'filed', status_note = null where id = p_id;
  perform public.ds_roll(e.id);
  if e.assigned_to is not null and (select filing from public.ds_envelopes where id = e.id) = 'filed' then perform public.raise_alert('ds-done:' || e.id, 'signing', 'info', case when e.private then 'private' else 'user' end, case when e.private then null else e.assigned_to end, 'An agreement is signed and filed', e.ref, '/signing/docusign/' || e.id); end if;
end $$;

-- ================================================================ remind, void, correct
-- Remind and resend are routine. Voiding ends a request, so it belongs to the designated owner. What is signed by everyone stays signed.
create or replace function public.ds_authorize(p_id uuid, p_action text, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; v jsonb; n int;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'send');
  select * into e from public.ds_envelopes where id = p_id for update; if not found or not public.ds_visible(p_id) then raise exception 'Envelope not found.'; end if;
  if p_action not in ('resend', 'void') then raise exception 'Unknown action.'; end if;
  if not exists (select 1 from public.ds_parts where envelope_id = p_id and (status in ('sent', 'viewed', 'partly_signed', 'undelivered') and (p_action = 'void' or void_reason is null) or p_action = 'void' and e.status not in ('draft', 'pending_approval', 'ready') and status in ('planned', 'waiting', 'sending')))
     or p_action = 'resend' and e.status in ('declined', 'voided', 'expired') then raise exception 'Only a pending request can be changed. A completed agreement stays as it is.' using errcode = 'P0001'; end if;
  if p_action = 'void' and not public.is_private_owner() then raise exception 'Only the designated owner can void a request.' using errcode = '42501'; end if;
  if p_action = 'void' and length(btrim(coalesce(p_reason, ''))) < 5 then raise exception 'Give the reason. The signers will see it.' using errcode = 'P0001'; end if;
  insert into public.ds_events (envelope_id, event_key, event, happened_at, detail, actor) values (p_id, p_action || ':' || to_char(now(), 'YYYYMMDDHH24MI'), p_action || '_requested', now(), nullif(btrim(p_reason), ''), auth.uid()) on conflict do nothing;
  if not found then raise exception 'That was just done.' using errcode = 'P0001'; end if;
  if p_action = 'void' then
    -- What never went out ends here and is not used. What is out, or may be out, is marked, and the server keeps at it until DocuSign confirms.
    select count(*) into n from public.ds_parts where envelope_id = p_id and status = 'waiting'; update public.ds_settings set used = greatest(used - n, 0) where id and n > 0;
    update public.ds_parts set status = case when status in ('planned', 'waiting') then 'voided' else status end, void_reason = btrim(p_reason), void_at = now(), status_note = case when status in ('planned', 'waiting') then 'Voided before it was sent' else status_note end
     where envelope_id = p_id and status in ('planned', 'waiting', 'sending', 'sent', 'viewed', 'partly_signed', 'undelivered');
    update public.ds_changes set status = 'rejected', note = 'The package was voided' where envelope_id = p_id and status in ('pending_approval', 'sending');
    update public.alerts set resolved_at = now() where dedupe_key = 'ds-change:' || p_id and resolved_at is null;
    perform public.ds_roll(p_id);
  end if;
  select jsonb_agg(jsonb_build_object('id', id, 'position', position, 'external_id', external_id) order by position) into v from public.ds_parts where envelope_id = p_id and status in ('sent', 'viewed', 'partly_signed', 'undelivered');
  return jsonb_build_object('external_id', v -> 0 ->> 'external_id', 'environment', e.environment, 'parts', coalesce(v, '[]'));
end $$;
-- p: {kind: person, position, name, email, reason} or {kind: expiry, expires_on, reason}.
-- A package that needed the designated owner's approval needs it again for the correction. Returns whether the server may go ahead now.
create function public.ds_change(p_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.ds_envelopes; r public.ds_recipients; c public.ds_changes; v_name text := btrim(p ->> 'name'); v_email text := lower(btrim(p ->> 'email')); v_on date := nullif(p ->> 'expires_on', '')::date; v_go boolean;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'send');
  select * into e from public.ds_envelopes where id = p_id for update; if not found or not public.ds_visible(p_id) then raise exception 'Envelope not found.'; end if;
  if e.status = 'sending' then raise exception 'DocuSign has not confirmed the send yet. Try again in a few minutes.' using errcode = 'P0001'; end if;
  if e.status not in ('sent', 'viewed', 'partly_signed', 'undelivered', 'partly_sent') or exists (select 1 from public.ds_parts where envelope_id = p_id and void_reason is not null) then raise exception 'Only a pending request can be corrected. A completed agreement stays as it is.' using errcode = 'P0001'; end if;
  if length(btrim(coalesce(p ->> 'reason', ''))) < 5 then raise exception 'Give the reason for the correction.' using errcode = 'P0001'; end if;
  if exists (select 1 from public.ds_changes where envelope_id = p_id and status in ('pending_approval', 'sending')) then raise exception 'Another correction is still open. Finish it first.' using errcode = 'P0001'; end if;
  v_go := not e.sensitive or public.is_private_owner();
  if p ->> 'kind' = 'person' then
    select * into r from public.ds_recipients where envelope_id = p_id and position = (p ->> 'position')::int; if not found then raise exception 'Choose a person.' using errcode = 'P0001'; end if;
    if not exists (select 1 from public.ds_part_people x join public.ds_parts q on q.id = x.part_id where q.envelope_id = p_id and x.position = r.position and x.status <> 'signed' and q.status <> 'completed') then raise exception '% has already signed. That cannot be changed.', r.name using errcode = 'P0001'; end if;
    if length(coalesce(v_name, '')) < 2 or coalesce(v_email, '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Give a name and a valid email address.' using errcode = 'P0001'; end if;
    if (v_name, v_email) = (r.name, r.email) then raise exception 'Nothing is different.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.ds_recipients where envelope_id = p_id and position <> r.position and lower(email) = v_email and lower(name) <> lower(v_name)) then raise exception 'Two people share one email address.' using errcode = 'P0001'; end if;
    insert into public.ds_changes (envelope_id, kind, position, old_name, old_email, name, email, reason, status) values (p_id, 'person', r.position, r.name, r.email, v_name, v_email, btrim(p ->> 'reason'), 'pending_approval') returning * into c;
  elsif p ->> 'kind' = 'expiry' then
    if v_on is null or v_on <= public.eastern_today() then raise exception 'Choose an expiry date after today.' using errcode = 'P0001'; end if;
    if v_on = e.expires_on then raise exception 'Nothing is different.' using errcode = 'P0001'; end if;
    insert into public.ds_changes (envelope_id, kind, old_expires_on, expires_on, reason, status) values (p_id, 'expiry', e.expires_on, v_on, btrim(p ->> 'reason'), 'pending_approval') returning * into c;
  else raise exception 'Unknown correction.'; end if;
  insert into public.ds_events (envelope_id, event_key, event, recipient, happened_at, detail, actor) values (p_id, 'change:' || c.id || ':asked', 'correction_requested', r.email, now(),
    case c.kind when 'person' then r.name || ', ' || r.email || ' becomes ' || c.name || ', ' || c.email else 'Expiry ' || c.old_expires_on || ' becomes ' || c.expires_on end || '. Reason: ' || c.reason, auth.uid());
  if v_go then update public.ds_changes set status = 'sending', started_at = now(), decided_by = case when e.sensitive then auth.uid() end, decided_at = case when e.sensitive then now() end where id = c.id;
  else perform public.raise_alert('ds-change:' || p_id, 'signing', 'info', 'private', null, 'A correction is waiting for your approval', e.ref, '/signing/docusign/' || p_id); end if;
  return jsonb_build_object('go', v_go, 'id', c.id);
end $$;
create function public.ds_decide_change(p_change bigint, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.ds_changes;
begin
  if not public.is_staff() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.require_module('documents', 'send');
  perform 1 from public.ds_envelopes where id = (select envelope_id from public.ds_changes where id = p_change) for update;
  select * into c from public.ds_changes where id = p_change for update; if not found or not public.ds_visible(c.envelope_id) then raise exception 'Correction not found.'; end if;
  if not public.is_private_owner() and (coalesce(p_ok, true) or c.requested_by is distinct from auth.uid()) then raise exception 'Only the designated owner approves this correction.' using errcode = '42501'; end if;
  if c.status <> 'pending_approval' then raise exception 'This was already decided.' using errcode = 'P0001'; end if;
  if c.kind = 'expiry' and p_ok and c.expires_on <= public.eastern_today() then raise exception 'Choose an expiry date after today.' using errcode = 'P0001'; end if;
  update public.ds_changes set status = case when p_ok then 'sending' else 'rejected' end, started_at = case when p_ok then now() end, decided_by = auth.uid(), decided_at = now(), note = nullif(btrim(p_note), '') where id = p_change;
  insert into public.ds_events (envelope_id, event_key, event, recipient, happened_at, detail, actor) values (c.envelope_id, 'change:' || c.id || ':decided', case when p_ok then 'correction_approved' else 'correction_rejected' end, c.old_email, now(), nullif(btrim(p_note), ''), auth.uid());
  update public.alerts set resolved_at = now() where dedupe_key = 'ds-change:' || c.envelope_id and resolved_at is null;
  return jsonb_build_object('go', p_ok, 'id', p_change);
end $$;
-- The server reports back. p_parts: the envelopes that hold the correction now. Without a clear answer it stays open and is checked again.
create function public.ds_change_done(p_change bigint, p_parts int[], p_error text default null, p_certain boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare c public.ds_changes; e public.ds_envelopes; v_same boolean;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select * into e from public.ds_envelopes where id = (select envelope_id from public.ds_changes where id = p_change) for update;
  select * into c from public.ds_changes where id = p_change for update; if not found or c.status <> 'sending' then return; end if;
  if p_error is not null and not p_certain then update public.ds_changes set note = 'No clear answer from DocuSign. It is checked again.' where id = p_change; return; end if;
  if p_error is null or cardinality(p_parts) > 0 then
    v_same := e.approved_hash = public.ds_hash(e.id);
    if c.kind = 'person' then
      update public.ds_recipients set name = c.name, email = c.email where envelope_id = e.id and position = c.position;
      update public.ds_part_people x set status = 'sent', status_at = now() from public.ds_parts q where q.id = x.part_id and q.envelope_id = e.id and q.position = any (p_parts) and x.position = c.position and x.status = 'undelivered';
      update public.ds_parts q set status = 'sent' where q.envelope_id = e.id and q.status = 'undelivered' and q.position = any (p_parts) and not exists (select 1 from public.ds_part_people x where x.part_id = q.id and x.status = 'undelivered');
    else update public.ds_envelopes set expires_on = c.expires_on where id = e.id; end if;
    -- The corrected package is what was approved now, so the rest of it can still go out.
    update public.ds_envelopes set content_hash = public.ds_hash(id), approved_hash = case when v_same then public.ds_hash(id) else approved_hash end where id = e.id;
  end if;
  update public.ds_changes set status = case when p_error is null then 'done' else 'refused' end, done_at = now(), note = left(p_error, 300) where id = p_change;
  insert into public.ds_events (envelope_id, event_key, event, recipient, happened_at, detail) values (e.id, 'change:' || c.id || ':done', case when p_error is null then 'corrected' else 'correction_refused' end, c.email, now(), left(p_error, 300));
  perform public.ds_roll(e.id);
end $$;

-- ================================================================ follow-ups
select pg_temp.patch('current_issues', $q$    from public.ds_envelopes e cross join t join ru on ru.k = 'signing'
   where e.filing = 'failed'$q$, $q$    from public.ds_envelopes e cross join t join ru on ru.k = 'signing'
    cross join lateral (select exists (select 1 from public.ds_parts p where p.envelope_id = e.id and p.void_at < now() - interval '30 minutes' and p.status in ('sent', 'viewed', 'partly_signed', 'undelivered')) or exists (select 1 from public.ds_changes c where c.envelope_id = e.id and c.status = 'sending' and c.started_at < now() - interval '30 minutes') stuck) u
   where e.filing = 'failed' or u.stuck or (e.status = 'partly_sent' and e.send_started_at < now() - interval '30 minutes')$q$);
select pg_temp.patch('current_issues', $q$when e.status = 'sending' then 'unclear' else 'stalled' end$q$, $q$when e.status = 'sending' or u.stuck then 'unclear' when e.status = 'partly_sent' then 'partly_sent' else 'stalled' end$q$);
select pg_temp.patch('current_issues', $q$when e.status = 'sending' then 'no clear answer from DocuSign' else$q$, $q$when e.status = 'sending' or u.stuck then 'no clear answer from DocuSign' when e.status = 'partly_sent' then 'only a part of the package went out' else$q$);

-- ================================================================ security
select pg_temp.patch('audit_row_is_private', $q$when 'ds_documents', 'ds_recipients' then$q$, $q$when 'ds_documents', 'ds_recipients', 'ds_parts', 'ds_changes' then$q$);
do $$
declare v text; t text; f text;
begin
  v := pg_get_functiondef('public.audit_table_modules(text)'::regprocedure);
  if position(E'\'ds_recipients\')' in v) = 0 then raise exception 'Could not change audit_table_modules'; end if;
  execute replace(v, E'\'ds_recipients\')', E'\'ds_recipients\', \'ds_parts\', \'ds_changes\')');
  foreach t in array array['ds_parts', 'ds_part_people', 'ds_changes'] loop
    execute format('alter table public.%I enable row level security', t); execute format('revoke all on public.%I from anon, authenticated', t); execute format('grant all on public.%I to service_role', t); execute format('grant select on public.%I to authenticated', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.ds_visible(envelope_id))', t || '_select', t);
    execute format('create policy %I on public.%I as restrictive for select to authenticated using ((select public.module_ok(''documents'', ''view'')))', t || '_module_view', t);
    if t <> 'ds_part_people' then execute format('create trigger audit_%s after insert or update or delete on public.%I for each row execute function public.write_audit()', t, t); end if;
  end loop;
  foreach f in array array['ds_split(uuid)', 'ds_roll(uuid)', 'ds_next()', 'ds_change_done(bigint, int[], text, boolean)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f); execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['ds_change(uuid, jsonb)', 'ds_decide_change(bigint, boolean, text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f); execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;

drop function pg_temp.patch(text, text, text);
