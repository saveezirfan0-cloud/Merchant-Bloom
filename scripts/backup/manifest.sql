-- Fingerprint of every business table: row count + a hash of the full contents.
-- Two databases with the same manifest hold the same data. Safe to run in the
-- Supabase SQL editor. Left out: rate_limit_hits and job_heartbeats (they change constantly).
set timezone = 'UTC';
select t.name || '|' || (xpath('/row/f/text()', query_to_xml(format(
         'select count(*) || %L || md5(coalesce(string_agg(md5(to_jsonb(x)::text), %L order by md5(to_jsonb(x)::text)), %L)) as f from %s x',
         '|', ',', '', t.name), false, true, '')))[1]::text as fingerprint
  from (select format('%I.%I', schemaname, tablename) as name from pg_tables
         where schemaname = 'public' and tablename not in ('rate_limit_hits', 'job_heartbeats')
        union all select 'auth.users' union all select 'auth.identities') t
 order by 1;
