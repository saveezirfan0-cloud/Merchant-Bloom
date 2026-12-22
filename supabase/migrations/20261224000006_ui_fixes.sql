-- One register entry per device: a serial number is unique, whatever its capital letters.
do $$
declare v_twice text;
begin
  select string_agg(format('%s (%s times)', s, n), ', ' order by s) into v_twice
    from (select lower(serial) s, count(*) n from public.terminals group by 1 having count(*) > 1) d;
  if v_twice is not null then
    raise exception 'These serial numbers are in the device register more than once: %. Correct or merge them, then run this migration again.', v_twice;
  end if;
end $$;
drop index if exists public.terminals_serial_idx;
create unique index terminals_serial_idx on public.terminals (lower(serial));
