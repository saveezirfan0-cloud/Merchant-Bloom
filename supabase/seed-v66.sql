-- Synthetic demo data for the V6.6 screens. Hand-written; every name and figure is fictional.
-- Run AFTER seed.sql, `npm run demo:users` and seed-launch.sql. Safe to run again: it does nothing the second time.
do $$
declare
  o uuid := (select id from public.profiles where email = 'owner.demo@example.com'); s uuid := (select id from public.profiles where email = 'staff.demo@example.com');
  north uuid := (select id from public.processors where name = 'Northline Processing'); np uuid; hp uuid; g uuid; e uuid; e2 uuid; s1 uuid; s2 uuid; c uuid; a uuid; a2 uuid; m uuid; cafe uuid; bakery uuid; salon uuid; t uuid; t2 uuid; k uuid; src uuid; r uuid; pk uuid;
  owner_claims text; staff_claims text;
begin
  if o is null or s is null or not exists (select 1 from public.agreement_templates) then raise exception 'Run seed-launch.sql first.'; end if;
  if exists (select 1 from public.merchant_groups) then raise notice 'V6.6 demo data is already there.'; return; end if;
  owner_claims := json_build_object('sub', o, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint + 60)::text; staff_claims := json_build_object('sub', s, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint + 60)::text;
  select id into np from public.programs where processor_id = north order by created_at limit 1; select id into hp from public.programs where processor_id = (select id from public.processors where name = 'Harbor Pay') order by created_at limit 1;
  select id into cafe from public.merchants where dba_name = 'Meadow Coffee House'; select id into bakery from public.merchants where dba_name = 'Ironwood Bakery'; select id into salon from public.merchants where dba_name = 'Riverbend Salon';
  perform set_config('request.jwt.claims', owner_claims, true);

  -- Companies, locations and people
  insert into public.merchant_groups (name, notes, created_by) values ('Meadow Family (demo)', 'Two companies with the same owners', o) returning id into g;
  insert into public.legal_entities (legal_name, entity_type, street, city, state, postal_code, website) values ('Meadow Coffee Holdings LLC (demo)', 'llc', '14 Sample Street', 'Springfield', 'NY', '10001', 'https://meadow.example.com') returning id into e;
  insert into public.legal_entities (legal_name, entity_type, street, city, state, postal_code) values ('Kestrel Carts Inc (demo)', 'corporation', '88 Example Avenue', 'Springfield', 'NY', '10002') returning id into e2;
  perform public.set_relationship('entity_group', e, g, current_date, 'Demo'); perform public.set_relationship('entity_group', e2, g, current_date, 'Demo');
  insert into public.sites (name, street, city, state, postal_code, phone, created_by) values ('Main Street (demo)', '14 Sample Street', 'Springfield', 'NY', '10001', '555-0100', o) returning id into s1;
  insert into public.sites (name, street, city, state, postal_code, phone, created_by) values ('Harbor kiosk (demo)', '2 Example Pier', 'Springfield', 'NY', '10003', '555-0101', o) returning id into s2;
  perform public.set_relationship('site_entity', s1, e, current_date, 'Demo'); perform public.set_relationship('site_entity', s2, e2, current_date, 'Demo');
  update public.merchants set legal_entity_id = e, site_id = s1 where id = cafe;
  insert into public.contacts (full_name, email, phone, created_by) values ('Olive Meadow (demo)', 'olive.meadow@example.com', '555-0110', o) returning id into c;
  insert into public.contact_links (contact_id, link_kind, link_id, role, created_by) values (c, 'merchant', cafe, 'owner', o), (c, 'legal_entity', e, 'signer', o), (c, 'legal_entity', e2, 'owner', o);
  insert into public.communications (contact_id, link_kind, link_id, method, direction, happened_at, notes, follow_up_on, actor) values (c, 'merchant', cafe, 'call', 'in', now() - interval '3 hours', 'Asked about a short deposit. Will send the statement.', current_date + 2, s);
  update public.staff_records set department_id = (select id from public.departments order by name limit 1), job_title = 'Account manager' where profile_id = s;

  -- Applications in three stages
  a := (public.create_application(jsonb_build_object('legal_entity_id', e2, 'site_id', s2, 'program_id', np, 'dba_name', 'Kestrel Coffee Cart (demo)', 'assigned_to', s, 'lead_id', (select id from public.leads where dba_name like 'Kestrel%' limit 1))) ->> 'id')::uuid;
  insert into public.contact_links (contact_id, link_kind, link_id, role, created_by) values (c, 'application', a, 'signer', o);
  perform public.save_application(a, 1, (select data from public.applications where id = a) || '{"industry":{"v":"Coffee cart","s":"known"},"mcc":{"v":"5814","s":"known"},"monthly_volume":{"v":"18000","s":"known"},"monthly_count":{"v":"2400","s":"known"},"average_ticket":{"v":"7.50","s":"known"},"high_ticket":{"v":"60","s":"known"},"entry_swiped":{"v":"95","s":"known"},"entry_keyed":{"v":"5","s":"known"},"entry_online":{"v":"0","s":"known"},"tax_ref":{"v":"","s":"unknown"}}'::jsonb);
  perform public.move_application(a, 'incomplete', current_date, 'Waiting for ID and bank proof');
  update public.applications set next_action = 'Collect ID and bank proof', next_action_due = current_date + 3 where id = a;
  insert into public.revenue_estimates (application_id, monthly_amount, basis, rate_status, source_date, created_by) values (a, 85, 'Similar coffee carts on this program', 'estimated', current_date, o);
  insert into public.program_rules (program_id, kind, mode, value, source_ref, evidence_on, created_by) values (np, 'state', 'allow', 'NY, NJ, CT, PA', 'Program guide, page 3 (demo)', current_date - 20, o), (np, 'max_ticket', 'limit', '2500', 'Program guide, page 5 (demo)', current_date - 20, o), (np, 'mcc', 'block', '7995', 'Program guide, page 4 (demo)', current_date - 20, o);
  a2 := (public.create_application(jsonb_build_object('legal_entity_id', e, 'site_id', s1, 'program_id', hp, 'dba_name', 'Meadow Online (demo)', 'product', 'ach')) ->> 'id')::uuid;

  -- Rates: what the merchant pays and what the processor charges
  r := public.save_rate_schedule(jsonb_build_object('program_id', np, 'side', 'merchant', 'name', 'Standard retail (demo)', 'model', 'interchange_plus', 'effective_from', '2026-01-01', 'source_ref', 'Merchant agreement, page 2 (demo)', 'source_date', '2026-01-01', 'lines', '[{"fee":"discount","pct":"0.35"},{"fee":"authorization","amount":"0.10"},{"fee":"monthly","amount":"15"},{"fee":"batch","amount":"0.25"},{"fee":"pci","amount":"9.95"}]'::jsonb)); perform public.approve_rate_schedule(r);
  r := public.save_rate_schedule(jsonb_build_object('program_id', np, 'side', 'buy', 'name', 'Northline buy rates (demo)', 'model', 'interchange_plus', 'effective_from', '2026-01-01', 'source_ref', 'Schedule A, page 1 (demo)', 'source_date', '2026-01-01', 'lines', '[{"fee":"discount","pct":"0.05"},{"fee":"authorization","amount":"0.04"},{"fee":"monthly","amount":"5"},{"fee":"batch","amount":"0.10"},{"fee":"pci","state":"unknown"}]'::jsonb)); perform public.approve_rate_schedule(r);

  -- Cases with steps, as staff
  perform set_config('request.jwt.claims', staff_claims, true);
  k := public.open_case(jsonb_build_object('type_code', 'technical_issue', 'subject', 'Terminal drops the connection (demo)', 'merchant_id', cafe, 'assigned_to', s, 'backup_to', o, 'priority', 'high', 'open_key', 'demo-v66-1'));
  perform public.case_step((select x.case_task_id from public.case_checks x join public.case_tasks y on y.id = x.case_task_id where y.case_id = k order by x.id limit 1), 'check', (select x.id::text from public.case_checks x join public.case_tasks y on y.id = x.case_task_id where y.case_id = k order by x.id limit 1));
  perform public.open_case(jsonb_build_object('type_code', 'account_closure', 'subject', 'Closing at the end of the lease (demo)', 'merchant_id', salon, 'assigned_to', s, 'open_key', 'demo-v66-2', 'template_id', (select id from public.case_templates where type_code = 'account_closure' and active order by is_default desc, name limit 1)));
  insert into public.bank_references (merchant_id, purpose, holder, bank_name, account_type, last4, external_ref, source, effective_on, entered_by) values (cafe, 'settlement', 'Meadow Coffee Holdings LLC (demo)', 'First Sample Bank', 'checking', '4821', 'Processor portal, bank page (demo)', 'Signed change form (demo)', current_date, s);

  -- Devices
  insert into public.terminals (serial, model, device_type, status) values ('DEMO-T-1001', 'Counter 5 (demo)', 'terminal', 'stock') returning id into t; insert into public.terminals (serial, model, device_type, status) values ('DEMO-T-1002', 'Counter 5 (demo)', 'terminal', 'stock') returning id into t2;
  insert into public.terminals (serial, model, device_type, status) values ('DEMO-P-2001', 'Pad 2 (demo)', 'pin_pad', 'stock');
  perform public.move_terminal(t, 'installed', current_date - 40, cafe, null, null, 'First install'); perform public.move_terminal(t2, 'shipped', current_date - 2, cafe, 'Sample Carrier', 'DEMO-TRACK-1', 'Replacement');
  insert into public.terminal_costs (terminal_id, merchant_id, kind, amount, incurred_on, source_ref) values (t, cafe, 'device', 240, current_date - 40, 'Invoice 1001 (demo)'), (t, cafe, 'merchant_payment', 100, current_date - 38, 'Payment 77 (demo)'), (t2, cafe, 'device', 240, current_date - 2, 'Invoice 1002 (demo)'), (t2, cafe, 'freight', 18.5, current_date - 2, 'Shipping label (demo)');

  -- DocuSign: prepared, never sent
  perform set_config('request.jwt.claims', owner_claims, true);
  pk := public.save_ds_template('{"name":"Merchant processing agreement (demo)","kind":"processing_agreement","external_id":"demo-template-1","sensitive":true,"needs_company_signer":true,"fields":[{"key":"legal_name","label":"Legal name","required":true},{"key":"dba_name","label":"Trading name","required":true},{"key":"tax_ref","label":"Tax ID"}]}');
  k := public.ds_save(jsonb_build_object('title', 'Processing agreement for Meadow Coffee House (demo)', 'link_kind', 'merchant', 'link_id', cafe, 'expires_on', current_date + 30, 'remind_days', 3, 'documents', jsonb_build_array(jsonb_build_object('template_id', pk, 'title', 'Processing agreement', 'prefill', '{"legal_name":"Meadow Coffee Holdings LLC (demo)","dba_name":"Meadow Coffee House"}'::jsonb)),
    'recipients', '[{"name":"Olive Meadow (demo)","email":"olive.meadow@example.com","role":"signer","routing":"1"},{"name":"Olivia Owner (demo)","email":"owner.demo@example.com","role":"company_signer","routing":"2"}]'::jsonb));
  perform public.ds_submit(k);

  -- Workbook: one accepted row, one waiting change, one new row
  insert into public.sheet_sources (name, file_ref, tab, key_column, columns, every_hours, enabled, last_ok_at, created_by) values ('Processor contacts (demo)', 'demo-sheet', 'Processors', 'Processor', '{Processor,Support phone,Cutoff time,Portal}', 24, false, now() - interval '5 hours', o) returning id into src;
  insert into public.sheet_rows (source_id, row_key, current, incoming, state) values
    (src, 'Northline Processing', '{"Processor":"Northline Processing","Support phone":"555-0142","Cutoff time":"8:00 PM ET","Portal":"https://portal.example.com"}', '{"Processor":"Northline Processing","Support phone":"555-0142","Cutoff time":"9:00 PM ET","Portal":"https://portal.example.com"}', 'changed'),
    (src, 'Harbor Pay', '{"Processor":"Harbor Pay","Support phone":"555-0177","Cutoff time":"6:00 PM ET","Portal":"https://harbor.example.com"}', null, 'accepted'), (src, 'Lakeside Gateway', null, '{"Processor":"Lakeside Gateway","Support phone":"555-0190","Cutoff time":"","Portal":""}', 'new');

  update public.agreements set etf_kind = 'amount', etf_amount = 2500, etf_expires_on = current_date + 300, reserve_terms = '5% rolling, six months (demo)', settlement_terms = 'Next business day (demo)' where title = 'Harbor Pay reseller agreement (demo)';
  -- Months before the newest one count as settled before the CRM, so its statement can be closed in the demo.
  perform public.set_opening_balance(x.kind, x.id, (select max(period) from public.residual_lines), 0)
     from (select 'iso' kind, id from public.iso_partners union all select 'referral', id from public.referral_partners) x
    where not exists (select 1 from public.payee_periods q where q.payee_kind = x.kind and q.payee_id = x.id);
  perform public.record_milestone(cafe, 'first_transaction', '2026-10-02', 'Processor portal, batch 1 (demo)');
  perform set_config('request.jwt.claims', '', true);
end $$;

-- Find the open follow-ups now, so the list is not empty before the first scheduled run
select set_config('request.jwt.claims', '{"role":"service_role"}', false);
select public.run_work_monitors();
select set_config('request.jwt.claims', '', false);
