-- Logged-out visitors get no table or view at all, and no view accepts writes from a login.
do $$
declare v text;
begin
  select string_agg(relname, ', ' order by relname) into v from pg_class
   where relnamespace = 'public'::regnamespace and relkind in ('r', 'v', 'm', 'p')
     and has_table_privilege('anon', oid, 'select,insert,update,delete,truncate');
  if v is not null then raise exception 'FAIL: logged-out visitors have access to: %', v; end if;
  raise notice 'PASS: logged-out visitors have no access to any table or view';

  select string_agg(relname, ', ' order by relname) into v from pg_class
   where relnamespace = 'public'::regnamespace and relkind in ('v', 'm')
     and has_table_privilege('authenticated', oid, 'insert,update,delete,truncate');
  if v is not null then raise exception 'FAIL: a login can write through: %', v; end if;
  raise notice 'PASS: no view accepts writes from a login';
end $$;
