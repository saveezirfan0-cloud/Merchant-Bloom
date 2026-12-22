-- Statements by processor API [V10, X13]. One general pull per program: the owner describes the address, the paging and the
-- fields; the rows then take the same road as a file. Keys are never stored here: they are server environment variables.

-- Changes one passage of a function in its latest version and leaves the rest, module checks included, as it is.
create function pg_temp.patch(p_name text, p_old text, p_new text) returns void language plpgsql as $$
declare v text;
begin
  select pg_get_functiondef(p.oid) into strict v from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = p_name;
  if (length(v) - length(replace(v, p_old, ''))) / length(p_old) <> 1 then raise exception 'Expected one match in %: %', p_name, p_old; end if;
  execute replace(v, p_old, p_new);
end $$;

-- ================================================================ where an import and a layout came from
alter table public.residual_imports add column source text not null default 'file' check (source in ('file', 'api'));
alter table public.import_layouts add column source text not null default 'file' check (source in ('file', 'api'));
-- A program can have one file layout and one API layout next to each other.
drop index public.import_layouts_one_active;
create unique index import_layouts_one_active on public.import_layouts (processor_id, coalesce(program_id, '00000000-0000-0000-0000-000000000000'::uuid), source) where active;

select pg_temp.patch('import_statement', $a$  p           public.import_private_parts;
begin$a$, $b$  p           public.import_private_parts;
  v_source    text := case when public.is_backend() and p_meta ->> 'source' = 'api' then 'api' else 'file' end;
begin$b$);
select pg_temp.patch('import_statement', 'and program_id is not distinct from v_program and active;', 'and program_id is not distinct from v_program and source = v_source and active;');
select pg_temp.patch('import_statement', $a$'amount_unit', p_meta ->> 'amount_unit', 'program_id', v_program));$a$, $b$'amount_unit', p_meta ->> 'amount_unit', 'program_id', v_program, 'source', v_source));$b$);
select pg_temp.patch('import_statement', 'insert into public.import_layouts (processor_id, program_id, version, headers, mapping, amount_unit, created_by, note)', 'insert into public.import_layouts (source, processor_id, program_id, version, headers, mapping, amount_unit, created_by, note)');
select pg_temp.patch('import_statement', 'values (v_proc.id, v_program, (select coalesce(max(version), 0) + 1', 'values (v_source, v_proc.id, v_program, (select coalesce(max(version), 0) + 1');
select pg_temp.patch('import_statement', 'layout_id, layout_version, headers, program_id, partial)', 'layout_id, layout_version, headers, program_id, partial, source)');
select pg_temp.patch('import_statement', 'v_layout.id, v_layout.version, v_headers, v_program, v_partial)', 'v_layout.id, v_layout.version, v_headers, v_program, v_partial, v_source)');

-- A background import used to publish its lines at once. A pull never does: the owner publishes the month, as with an uploaded file.
select pg_temp.patch('post_statement_line', 'case when v_hold is null and public.is_backend() then now() end', $b$case when v_hold is null and public.is_backend() and p_import.source <> 'api' then now() end$b$);
-- An unknown account in a private program's file stays with that program, so nobody else sees the line.
select pg_temp.patch('post_statement_line', 'p_import.processor, p_import.processor_id, v_m.program_id, p_import.period', 'p_import.processor, p_import.processor_id, coalesce(v_m.program_id, case when not public.program_is_public(p_import.program_id) then p_import.program_id end), p_import.period');

drop function public.approve_layout(uuid, text[], jsonb, text, text, uuid);
create function public.approve_layout(p_processor_id uuid, p_headers text[], p_mapping jsonb, p_amount_unit text, p_note text, p_program_id uuid default null, p_source text default 'file')
returns integer language plpgsql security definer set search_path = public as $$
declare
  v_version int;
  v_headers text[];
begin
  if not public.is_owner() or not (public.is_private_owner() or (public.processor_is_open(p_processor_id) and public.program_is_public(p_program_id))) then
    raise exception 'Only the owner can approve a file layout.' using errcode = '42501';
  end if;
  if p_program_id is not null and not exists (select 1 from public.programs where id = p_program_id and processor_id = p_processor_id) then
    raise exception 'Unknown program for this processor.' using errcode = 'P0001';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 3 then
    raise exception 'Record why the new layout is correct.' using errcode = 'P0001';
  end if;
  select array_agg(h order by h) into v_headers from (select distinct lower(btrim(x)) h from unnest(p_headers) x) s;
  select coalesce(max(version), 0) + 1 into v_version from public.import_layouts where processor_id = p_processor_id;
  update public.import_layouts set active = false where processor_id = p_processor_id and program_id is not distinct from p_program_id and source = p_source and active;
  insert into public.import_layouts (processor_id, program_id, source, version, headers, mapping, amount_unit, created_by, note)
  values (p_processor_id, p_program_id, p_source, v_version, v_headers, coalesce(p_mapping, '{}'::jsonb), coalesce(p_amount_unit, 'dollars'),
          auth.uid(), btrim(p_note));
  update public.statement_exceptions set status = 'resolved', resolution = 'layout_approved', note = btrim(p_note),
         resolved_by = auth.uid(), resolved_at = now()
   where processor_id = p_processor_id and kind = 'layout_change' and status = 'open'
     and details -> 'headers' = to_jsonb(v_headers) and coalesce(details ->> 'source', 'file') = p_source
     and nullif(details ->> 'program_id', '')::uuid is not distinct from p_program_id;
  if p_source = 'api' then update public.processor_feeds set next_try_at = now() where program_id = p_program_id and status = 'held'; end if;
  return v_version;
end $$;
revoke all on function public.approve_layout(uuid, text[], jsonb, text, text, uuid, text) from public, anon;
grant execute on function public.approve_layout(uuid, text[], jsonb, text, text, uuid, text) to authenticated, service_role;

-- What arrives for an owner-only program on an open processor was readable by everyone who sees that processor.
create function public.import_is_public(p_import_id uuid) returns boolean language sql stable security definer set search_path = public as $$
  select public.program_is_public((select program_id from public.residual_imports where id = p_import_id))
$$;
revoke all on function public.import_is_public(uuid) from public, anon;
grant execute on function public.import_is_public(uuid) to authenticated, service_role;
create policy residual_imports_program on public.residual_imports as restrictive for select to authenticated using ((select public.is_private_owner()) or public.program_is_public(program_id));
create policy import_layouts_program on public.import_layouts as restrictive for select to authenticated using ((select public.is_private_owner()) or public.program_is_public(program_id));
create policy residual_import_files_program on public.residual_import_files as restrictive for select to authenticated using ((select public.is_private_owner()) or public.import_is_public(import_id));
create policy statement_exceptions_program on public.statement_exceptions as restrictive for select to authenticated
  using ((select public.is_private_owner()) or (public.import_is_public(import_id) and public.program_is_public(nullif(details ->> 'program_id', '')::uuid)));
select pg_temp.patch('core_row_is_private', $a$    when 'residual_imports' then
      return not public.processor_is_open(nullif(p_row ->> 'processor_id', '')::uuid);$a$, $b$    when 'residual_imports', 'import_layouts' then
      return not public.processor_is_open(nullif(p_row ->> 'processor_id', '')::uuid) or not public.program_is_public(nullif(p_row ->> 'program_id', '')::uuid);$b$);
select pg_temp.patch('core_row_is_private', $a$    when 'statement_exceptions' then
      return $a$, $b$    when 'statement_exceptions' then
      return not public.import_is_public(nullif(p_row ->> 'import_id', '')::uuid) or not public.program_is_public(nullif(p_row -> 'details' ->> 'program_id', '')::uuid) or $b$);

-- ================================================================ the feeds
create table public.processor_feeds (
  program_id     uuid primary key references public.programs(id) on delete cascade,
  enabled        boolean not null default false,
  url            text not null,
  auth           text not null check (auth in ('bearer', 'header', 'basic')),
  auth_header    text,
  body           text not null check (body in ('json', 'csv')),
  rows_path      text,
  paging         text not null check (paging in ('none', 'cursor', 'page')),
  page_param     text,
  cursor_path    text,
  period_param   text not null,
  period_format  text not null check (period_format in ('YYYY-MM', 'YYYYMM', 'YYYY-MM-DD', 'MM/YYYY')),
  fields         jsonb not null,
  amount_unit    text not null check (amount_unit in ('dollars', 'cents')),
  every_hours    int not null default 24 check (every_hours between 1 and 168),
  version        int not null default 1,
  updated_by     uuid references public.profiles(id) on delete set null,
  updated_at     timestamptz not null default now(),
  -- How it is going.
  status         text not null default 'new' check (status in ('new', 'ok', 'limited', 'failing', 'expired', 'held')),
  problem        text,
  tries          int not null default 0,
  failing_since  timestamptz,
  next_try_at    timestamptz not null default now(),
  last_try_at    timestamptz,
  last_ok_at     timestamptz,
  last_ok_period date,
  check (auth <> 'header' or auth_header is not null),
  check (paging = 'none' or page_param is not null),
  check (paging <> 'cursor' or (cursor_path is not null and body = 'json'))
);
create index processor_feeds_updated_by_idx on public.processor_feeds (updated_by);
create table public.feed_runs (
  id          uuid primary key default gen_random_uuid(),
  program_id  uuid not null references public.processor_feeds(program_id) on delete cascade,
  period      date not null,
  version     int not null,
  started_by  uuid references public.profiles(id) on delete set null,
  started_at  timestamptz not null default now(),
  lease_until timestamptz not null default now() + interval '3 minutes',
  finished_at timestamptz,
  outcome     text not null default 'running' check (outcome in ('running', 'done', 'same', 'empty', 'limited', 'failed', 'expired', 'held', 'dropped')),
  message     text,
  import_id   uuid references public.residual_imports(id)
);
create unique index feed_runs_one_running on public.feed_runs (program_id) where outcome = 'running';
create index feed_runs_program_idx on public.feed_runs (program_id, started_at desc);
create index feed_runs_started_by_idx on public.feed_runs (started_by);
create index feed_runs_import_idx on public.feed_runs (import_id);
alter table public.processor_feeds enable row level security;
alter table public.feed_runs enable row level security;
revoke all on public.processor_feeds, public.feed_runs from anon, authenticated;
grant select on public.processor_feeds, public.feed_runs to authenticated;
grant all on public.processor_feeds, public.feed_runs to service_role;
-- The settings are for the designated owner with two-step sign-in. Everyone else reads feed_status().
create policy processor_feeds_owner on public.processor_feeds for select to authenticated using ((select public.is_private_owner()));
create policy feed_runs_owner on public.feed_runs for select to authenticated using ((select public.is_private_owner()));
-- Settings are in the history, the five-minute bookkeeping is not.
create trigger audit_processor_feeds after insert or delete or update of enabled, url, fields, every_hours on public.processor_feeds for each row execute function public.write_audit();
select pg_temp.patch('audit_table_modules', $a$'sheet_sources', 'sheet_rows') then$a$, $b$'sheet_sources', 'sheet_rows', 'processor_feeds') then$b$);
select pg_temp.patch('audit_row_is_private', $a$'ds_settings', 'sheet_sources',$a$, $b$'ds_settings', 'sheet_sources', 'processor_feeds',$b$);

create function public.feed_ready(p_program_id uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.connection_routes where program_id = p_program_id and route in ('api', 'both') and api_status = 'confirmed')
$$;

create function public.save_feed(p_program_id uuid, p jsonb) returns void language plpgsql security definer set search_path = public as $$
declare
  o public.processor_feeds; n public.processor_feeds; v_same boolean; k text;
begin
  if not public.is_private_owner() then raise exception 'Only the designated owner, signed in with two steps, can set up a feed.' using errcode = '42501'; end if;
  if not exists (select 1 from public.programs where id = p_program_id) then raise exception 'Program not found.' using errcode = 'P0001'; end if;
  select * into o from public.processor_feeds where program_id = p_program_id for update;
  n := jsonb_populate_record(null::public.processor_feeds, (select coalesce(jsonb_object_agg(key, value), '{}') from jsonb_each(jsonb_strip_nulls(p))
         where key = any (array['enabled', 'url', 'auth', 'auth_header', 'body', 'rows_path', 'paging', 'page_param', 'cursor_path', 'period_param', 'period_format', 'fields', 'amount_unit', 'every_hours'])));
  if n.url is null or n.url !~ '^https://([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9](/[^\s#@\\]*)?$' or length(n.url) > 500 then
    raise exception 'The address must start with https:// and a full name, such as https://api.example.com/residuals. No port, no number address.' using errcode = 'P0001'; end if;
  if n.url ~* '[?&][^=&]*(key|token|secret|password|passwd|pwd|auth|signature)[^=&]*=' then
    raise exception 'Do not put a key in the address. Keys are kept on the server only.' using errcode = 'P0001'; end if;
  if n.auth = 'header' and (coalesce(n.auth_header, '') !~ '^[A-Za-z][A-Za-z0-9-]{0,60}$' or lower(n.auth_header) in ('host', 'connection', 'cookie', 'content-length', 'transfer-encoding', 'te', 'upgrade', 'accept')) then
    raise exception 'Enter the name of the header that carries the key, such as X-Api-Key.' using errcode = 'P0001'; end if;
  if coalesce(n.period_param, '') !~ '^[A-Za-z0-9_.-]{1,60}$' or (n.paging <> 'none' and coalesce(n.page_param, '') !~ '^[A-Za-z0-9_.-]{1,60}$') then
    raise exception 'Enter the names of the month and page settings as the processor spells them.' using errcode = 'P0001'; end if;
  if n.paging = 'cursor' and (n.cursor_path is null or n.body <> 'json') then
    raise exception 'Paging with a next-page mark needs a JSON answer and the field that holds the mark.' using errcode = 'P0001'; end if;
  if jsonb_typeof(n.fields) is distinct from 'object' or coalesce(btrim(n.fields ->> 'mid'), '') = '' or coalesce(btrim(n.fields ->> 'amount'), '') = '' then
    raise exception 'Name at least the fields that hold the MID and the residual amount.' using errcode = 'P0001'; end if;
  for k in select jsonb_object_keys(n.fields) loop
    if k <> all (array['mid', 'amount', 'dba_name', 'volume', 'transactions', 'line_type', 'source_line_id', 'earned_at', 'period']) or length(n.fields ->> k) not between 1 and 120 then
      raise exception 'Unknown column "%".', left(k, 40) using errcode = 'P0001'; end if;
  end loop;
  if n.enabled and not public.feed_ready(p_program_id) then
    raise exception 'First record the processor''s confirmed access and choose the API route.' using errcode = 'P0001'; end if;
  v_same := o.program_id is not null and (o.url, o.auth, o.auth_header, o.body, o.rows_path, o.paging, o.page_param, o.cursor_path, o.period_param, o.period_format, o.fields, o.amount_unit)
            is not distinct from (n.url, n.auth, n.auth_header, n.body, n.rows_path, n.paging, n.page_param, n.cursor_path, n.period_param, n.period_format, n.fields, n.amount_unit);
  insert into public.processor_feeds (program_id, enabled, url, auth, auth_header, body, rows_path, paging, page_param, cursor_path, period_param, period_format, fields, amount_unit, every_hours, updated_by)
  values (p_program_id, coalesce(n.enabled, false), n.url, n.auth, n.auth_header, n.body, n.rows_path, n.paging, n.page_param, n.cursor_path, n.period_param, n.period_format, n.fields, n.amount_unit, coalesce(n.every_hours, 24), auth.uid())
  on conflict (program_id) do update set enabled = excluded.enabled, url = excluded.url, auth = excluded.auth, auth_header = excluded.auth_header, body = excluded.body, rows_path = excluded.rows_path, paging = excluded.paging,
    page_param = excluded.page_param, cursor_path = excluded.cursor_path, period_param = excluded.period_param, period_format = excluded.period_format, fields = excluded.fields, amount_unit = excluded.amount_unit,
    every_hours = excluded.every_hours, updated_by = excluded.updated_by, updated_at = now(), version = o.version + (not v_same)::int,
    -- Someone changed something, so it is tried again; only a wait the processor asked for still counts.
    next_try_at = case when o.status = 'limited' then o.next_try_at else now() end;
  -- Other settings are another route: it needs a new test.
  if not v_same then update public.connection_routes set tested_at = null, updated_at = now() where program_id = p_program_id and route in ('api', 'both') and tested_at is not null; end if;
end $$;

-- After every try: the state, the next try, and at most one open alert.
create function public.feed_after(p_program_id uuid, p_outcome text, p_message text, p_period date, p_retry int) returns void language plpgsql security definer set search_path = public as $$
declare
  f public.processor_feeds; v_ok boolean := p_outcome in ('done', 'same', 'empty'); v_name text; v_fallback text; v_pub boolean := public.program_is_public(p_program_id); v_key text;
begin
  update public.processor_feeds set
         status = case when v_ok then 'ok' when p_outcome = 'failed' then 'failing' else p_outcome end, problem = case when not v_ok then p_message end,
         tries = case when v_ok then 0 else tries + 1 end, failing_since = case when not v_ok then coalesce(failing_since, now()) end, last_try_at = now(),
         last_ok_at = case when v_ok then now() else last_ok_at end, last_ok_period = case when p_outcome in ('done', 'same') then greatest(last_ok_period, p_period) else last_ok_period end,
         next_try_at = now() + case when v_ok then make_interval(hours => every_hours) when p_outcome in ('expired', 'held') then interval '24 hours'
                                    else greatest(make_interval(secs => least(greatest(coalesce(p_retry, 0), 0), 604800)), make_interval(mins => 15 * (2 ^ least(tries, 4))::int)) end
   where program_id = p_program_id returning * into f;
  v_key := case when f.status in ('expired', 'held') then 'feed-' || f.status || ':' || p_program_id
                when f.status in ('limited', 'failing') and f.failing_since <= now() - interval '24 hours' then 'feed-late:' || p_program_id end;
  update public.alerts set resolved_at = now() where kind = 'feed_access' and resolved_at is null and right(dedupe_key, 36) = p_program_id::text and dedupe_key is distinct from v_key
     and (dedupe_key not like 'feed-rejected:%' or p_outcome = 'done');  -- only a new pull shows that the rows are right now
  if v_key is null then return; end if;
  select p.name || ' (' || g.name || ')', r.fallback into v_name, v_fallback from public.programs g join public.processors p on p.id = g.processor_id join public.connection_routes r on r.program_id = g.id where g.id = p_program_id;
  perform public.raise_alert(v_key, 'feed_access', case when f.status = 'expired' then 'critical' else 'warning' end, case when v_pub then 'owner' else 'private' end, null,
    v_name || case f.status when 'expired' then ': the processor refused our access' when 'held' then ': a pull is on hold' else ': no answer for a day' end,
    p_message || ' Last good pull: ' || coalesce(to_char(f.last_ok_at at time zone 'America/New_York', 'Mon DD, HH12:MI AM'), 'never') || '. Until it works: ' || v_fallback, '/connections');
end $$;

-- A run that never reported back (server stopped, or a backup taken halfway) saved nothing. It is closed before anything new starts.
create function public.feed_sweep(p_program_id uuid default null) returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select x.program_id, x.id, x.period from public.feed_runs x join public.processor_feeds f on f.program_id = x.program_id
            where x.outcome = 'running' and x.lease_until < now() and (p_program_id is null or x.program_id = p_program_id) for update of f, x loop
    update public.feed_runs set outcome = 'failed', finished_at = now(), message = 'The pull stopped halfway. Nothing was saved.' where id = r.id;
    perform public.feed_after(r.program_id, 'failed', 'The pull stopped halfway. Nothing was saved.', r.period, null);
  end loop;
end $$;

create function public.feed_payload(p_run uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select to_jsonb(f) || jsonb_build_object('run', r.id, 'period', r.period) from public.feed_runs r join public.processor_feeds f on f.program_id = r.program_id where r.id = p_run and r.outcome = 'running' and public.is_backend()
$$;

-- "Fetch now". A person's request also ends a hold or a refused access: it is tried at once.
create function public.start_feed_run(p_program_id uuid, p_period date) returns uuid language plpgsql security definer set search_path = public as $$
declare f public.processor_feeds; v_id uuid; v_period date := date_trunc('month', p_period)::date;
begin
  if not public.is_owner() or not (public.is_private_owner() or public.program_is_public(p_program_id)) then raise exception 'Only the owner can start a pull.' using errcode = '42501'; end if;
  perform public.feed_sweep(p_program_id);
  select * into f from public.processor_feeds where program_id = p_program_id for update;
  if not found then raise exception 'This feed is not set up yet.' using errcode = 'P0001'; end if;
  if not public.feed_ready(p_program_id) then raise exception 'Waiting for the processor''s written access. Import the file until then.' using errcode = 'P0001'; end if;
  if v_period is null or v_period > public.eastern_today() then raise exception 'Choose a month that has started.' using errcode = 'P0001'; end if;
  if public.is_period_locked(v_period) then raise exception '% is closed.', to_char(v_period, 'Mon YYYY') using errcode = 'P0001'; end if;
  if f.status = 'limited' and f.next_try_at > now() then raise exception 'The processor asked us to wait until %.', to_char(f.next_try_at at time zone 'America/New_York', 'Mon DD, HH12:MI AM') using errcode = 'P0001'; end if;
  if exists (select 1 from public.feed_runs where program_id = p_program_id and outcome = 'running') then raise exception 'A pull is already running. Wait a few minutes.' using errcode = 'P0001'; end if;
  insert into public.feed_runs (program_id, period, version, started_by) values (p_program_id, v_period, f.version, auth.uid()) returning id into v_id;
  return v_id;
end $$;

-- "Test connection" gets the settings and leaves no trace in the feed.
create function public.feed_test_settings(p_program_id uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare f public.processor_feeds;
begin
  if not public.is_private_owner() then raise exception 'Only the designated owner, signed in with two steps, can test a feed.' using errcode = '42501'; end if;
  select * into f from public.processor_feeds where program_id = p_program_id;
  if not found then raise exception 'Save the settings first.' using errcode = 'P0001'; end if;
  if not public.feed_ready(p_program_id) then raise exception 'Waiting for the processor''s written access. Nothing was sent.' using errcode = 'P0001'; end if;
  if f.status = 'limited' and f.next_try_at > now() then raise exception 'The processor asked us to wait until %.', to_char(f.next_try_at at time zone 'America/New_York', 'Mon DD, HH12:MI AM') using errcode = 'P0001'; end if;
  return to_jsonb(f) || jsonb_build_object('period', (date_trunc('month', public.eastern_today()) - interval '1 month')::date);
end $$;

-- The scheduled job takes the feed that has waited longest. Last month is read again until it is closed, so late changes come in.
create function public.feed_claim() returns jsonb language plpgsql security definer set search_path = public as $$
declare f public.processor_feeds; v_id uuid; v_period date := (date_trunc('month', public.eastern_today()) - interval '1 month')::date;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  perform public.feed_sweep();
  -- A program that became private takes its alerts along; a feed that was switched off has none.
  update public.alerts set audience = 'private', read_by = null, read_at = null where kind = 'feed_access' and audience <> 'private' and not public.program_is_public(right(dedupe_key, 36)::uuid);
  update public.alerts a set resolved_at = now() where a.kind = 'feed_access' and a.resolved_at is null
     and not exists (select 1 from public.processor_feeds x where x.program_id = right(a.dedupe_key, 36)::uuid and x.enabled and public.feed_ready(x.program_id));
  if public.is_period_locked(v_period) then return null; end if;
  select x.* into f from public.processor_feeds x
   where x.enabled and x.next_try_at <= now() and public.feed_ready(x.program_id) and not exists (select 1 from public.feed_runs r where r.program_id = x.program_id and r.outcome = 'running')
     -- A pull the owner voided is not brought back by the clock. "Fetch now" does that.
     and not coalesce((select i.voided_at is not null from public.residual_imports i where i.source = 'api' and i.program_id = x.program_id and i.period = v_period order by i.created_at desc, i.voided_at nulls first limit 1), false)
   order by x.next_try_at limit 1 for update skip locked;
  if not found then return null; end if;
  insert into public.feed_runs (program_id, period, version) values (f.program_id, v_period, f.version) returning id into v_id;
  return public.feed_payload(v_id);
end $$;

-- The end of a run, once. Rows go through import_statement like a file, in the same transaction, so a run is either whole or nothing.
create function public.feed_settle(p_run uuid, p jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r public.feed_runs; f public.processor_feeds; g record; i public.residual_imports; v jsonb; v_out text := p ->> 'outcome'; v_msg text := left(p ->> 'message', 400); v_heads text[]; v_l public.import_layouts; v_import uuid; v_ask int;
begin
  if not public.is_backend() then raise exception 'Not allowed.' using errcode = '42501'; end if;
  select x.* into f from public.processor_feeds x where x.program_id = (select program_id from public.feed_runs where id = p_run) for update;
  select * into r from public.feed_runs where id = p_run for update;
  if not found then raise exception 'Run not found.'; end if;
  if r.outcome <> 'running' then return jsonb_build_object('outcome', r.outcome, 'message', r.message, 'again', true); end if;
  if v_out not in ('rows', 'limited', 'failed', 'expired', 'held') then raise exception 'Unknown outcome.'; end if;
  if f.version <> r.version or not public.feed_ready(r.program_id) then
    v_out := 'dropped'; v_msg := 'The settings changed during the pull. Nothing was saved.';
  elsif v_out = 'rows' and jsonb_array_length(p -> 'rows') = 0 then
    v_out := 'empty'; v_msg := 'The processor has no rows for ' || to_char(r.period, 'Mon YYYY') || ' yet.';
  elsif v_out = 'rows' then
    select pr.id, pr.name into g from public.programs x join public.processors pr on pr.id = x.processor_id where x.id = r.program_id;
    select array_agg(h order by h) into v_heads from (select distinct lower(btrim(x)) h from jsonb_array_elements_text(p -> 'headers') x) s;
    select * into v_l from public.import_layouts where processor_id = g.id and program_id = r.program_id and source = 'api' and active;
    -- One question per changed layout and month, however often it is tried.
    if v_l.headers is distinct from v_heads and exists (select 1 from public.statement_exceptions where processor_id = g.id and kind = 'layout_change' and period = r.period and created_at >= v_l.created_at
         and details ->> 'source' = 'api' and details ->> 'program_id' = r.program_id::text and details -> 'headers' = to_jsonb(v_heads)) then
      v := '{"status":"layout_changed"}';
    else
      begin
        v := public.import_statement('API pull ' || to_char(r.period, 'YYYY-MM') || '.csv', p ->> 'sha256', g.name, r.period, p -> 'rows',
               jsonb_strip_nulls(jsonb_build_object('source', 'api', 'program_id', r.program_id, 'headers', p -> 'headers', 'mapping', f.fields, 'amount_unit', f.amount_unit, 'original', p -> 'original')));
      exception when raise_exception then v := jsonb_build_object('status', 'refused', 'message', sqlerrm);
        when others then v := jsonb_build_object('status', 'broken', 'message', 'The rows could not be saved (' || sqlstate || ').'); end;
    end if;
    case v ->> 'status'
      when 'ok' then
        -- These counts leave private accounts out, like the import page.
        select * into i from public.residual_imports where id = (v ->> 'import_id')::uuid;
        v_out := 'done'; v_import := i.id;
        select count(*) into v_ask from public.statement_exceptions e where e.import_id = i.id and e.status = 'open' and public.merchant_is_public(e.merchant_id);
        v_msg := to_char(r.period, 'Mon YYYY') || ': ' || i.inserted_rows || ' new line(s), ' || i.duplicate_rows || ' already on file' || case when v_ask > 0 then ', ' || v_ask || ' question(s) under Exceptions' else '' end
              || case when i.revision_rows > 0 then ', ' || i.revision_rows || ' changed amount(s) for approval' else '' end || case when i.error_rows > 0 then ', ' || i.error_rows || ' rejected' else '' end || '.';
      when 'duplicate_file' then v_out := 'same'; v_import := (v ->> 'import_id')::uuid; v_msg := to_char(r.period, 'Mon YYYY') || ': nothing changed since the last pull.';
      when 'layout_changed' then v_out := 'held'; v_msg := 'The processor changed its fields. Nothing was saved. Approve the new layout under Exceptions, or correct the feed settings.';
      when 'refused' then v_out := 'held'; v_msg := left((v ->> 'message') || ' Nothing was saved.', 400);
      else v_out := 'failed'; v_msg := v ->> 'message'; end case;
  end if;
  update public.feed_runs set outcome = v_out, message = v_msg, import_id = v_import, finished_at = now() where id = p_run;
  if v_out = 'dropped' then update public.processor_feeds set next_try_at = now() where program_id = r.program_id;
  else perform public.feed_after(r.program_id, v_out, v_msg, r.period, (p ->> 'retry_after')::int); end if;
  if i.error_rows > 0 then
    perform public.raise_alert('feed-rejected:' || r.program_id, 'feed_access', 'warning', case when public.program_is_public(r.program_id) then 'owner' else 'private' end, null,
      g.name || ': the pull left out ' || i.error_rows || ' row(s)', v_msg || ' The reasons are on the import page.', '/imports');
  end if;
  return jsonb_build_object('outcome', v_out, 'message', v_msg, 'import_id', v_import);
end $$;

-- What everyone who may see the program can see about its feed: how it goes, not the address or the settings.
create function public.feed_status() returns table (program_id uuid, ready boolean, set_up boolean, enabled boolean, status text, problem text, running boolean, last_try_at timestamptz, last_ok_at timestamptz, last_ok_period date, next_try_at timestamptz, last_message text, last_import_id uuid)
language sql stable security definer set search_path = public as $$
  select g.id, public.feed_ready(g.id), f.program_id is not null, coalesce(f.enabled, false), f.status, f.problem, coalesce(x.outcome = 'running' and x.lease_until > now(), false), f.last_try_at, f.last_ok_at, f.last_ok_period, f.next_try_at, x.message, x.import_id
    from public.programs g left join public.processor_feeds f on f.program_id = g.id
    left join lateral (select * from public.feed_runs r where r.program_id = g.id order by r.started_at desc limit 1) x on true
   where public.is_private_owner() or (public.is_staff() and public.module_ok('residuals', 'view') and public.program_is_public(g.id))
$$;

revoke all on function public.feed_ready(uuid), public.feed_after(uuid, text, text, date, int), public.feed_sweep(uuid), public.save_feed(uuid, jsonb), public.start_feed_run(uuid, date), public.feed_test_settings(uuid),
  public.feed_status(), public.feed_payload(uuid), public.feed_claim(), public.feed_settle(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.save_feed(uuid, jsonb), public.start_feed_run(uuid, date), public.feed_test_settings(uuid), public.feed_status() to authenticated;
grant execute on function public.feed_payload(uuid), public.feed_claim(), public.feed_settle(uuid, jsonb) to service_role;

drop function pg_temp.patch(text, text, text);
