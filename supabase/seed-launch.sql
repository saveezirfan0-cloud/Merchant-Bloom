-- Synthetic demo data for the Launch screens. Hand-written; every name and figure is fictional.
-- Run AFTER seed.sql and `npm run demo:users` (it assigns work to the demo logins). Safe to run again: it does nothing the second time.
do $$
declare
  o uuid := (select id from public.profiles where email = 'owner.demo@example.com');
  s uuid := (select id from public.profiles where email = 'staff.demo@example.com');
  north uuid := (select id from public.processors where name = 'Northline Processing');
  harbor uuid := (select id from public.processors where name = 'Harbor Pay');
  np uuid; hp uuid; box uuid; bakery uuid; salon uuid; cafe uuid; p uuid; a uuid; b uuid; t text;
begin
  if o is null or s is null or north is null then raise exception 'Run seed.sql and npm run demo:users first.'; end if;
  if exists (select 1 from public.agreement_templates) then raise notice 'Launch demo data is already there.'; return; end if;
  select id into np from public.programs where processor_id = north order by created_at limit 1;
  select id into hp from public.programs where processor_id = harbor order by created_at limit 1;
  select id into bakery from public.merchants where dba_name = 'Ironwood Bakery';
  select id into salon from public.merchants where dba_name = 'Riverbend Salon';
  select id into cafe from public.merchants where dba_name = 'Meadow Coffee House';

  update public.merchants set assigned_to = s where mid in (select mid from public.merchants where status = 'active' order by dba_name limit 20);
  update public.ops_settings set case_owner = s, backup_person = o;
  insert into public.reminder_prefs (profile_id, morning_agenda, end_of_day) values (o, true, true), (s, true, false) on conflict do nothing;

  insert into public.meetings (title, with_name, location, starts_at, ends_at, owner_id, merchant_id) values
    ('Quarterly review', 'Alpha Payments (demo)', 'Video call', date_trunc('hour', now()) + interval '3 hours', date_trunc('hour', now()) + interval '4 hours', o, null),
    ('Terminal training', 'Ironwood Bakery', 'On site', date_trunc('day', now()) + interval '1 day 15 hours', date_trunc('day', now()) + interval '1 day 16 hours', s, bakery),
    ('Pricing questions', 'Riverbend Salon', 'Phone', date_trunc('hour', now()) - interval '1 day', date_trunc('hour', now()) - interval '23 hours', s, salon);
  insert into public.tasks (title, details, assigned_to, due_on, recurrence, merchant_id, created_by) values
    ('Send the new fee letter', 'Demo task', s, current_date, 'none', bakery, o), ('Check statement arrivals', 'Every processor, once a week', s, current_date + 2, 'weekly', null, o),
    ('Call back about the refund', 'Demo task', s, current_date - 1, 'none', salon, o), ('Review partner statements', 'Before the payout run', o, current_date + 1, 'monthly', null, o);
  insert into public.cases (kind, subject, description, merchant_id, assigned_to, backup_to, due_at, priority, dispute_ref, dispute_reason, dispute_amount, created_by) values
    ('dispute', 'Cardholder does not recognize a sale', 'Send the signed receipt and delivery record.', bakery, s, o, now() + interval '3 days', 'high', 'DEMO-CB-1042', 'Transaction not recognized', 184.50, s),
    ('equipment', 'Terminal prints blank receipts', 'Paper changed, still blank. Replacement ordered.', cafe, s, o, now() + interval '1 day', 'normal', null, null, null, s),
    ('support', 'Asks for a lower monthly fee', null, salon, s, o, now() - interval '5 hours', 'normal', null, null, null, s);

  insert into public.mailbox_accounts (address, provider, assigned_to, backup_to, created_by) values ('support.demo@example.com', 'demo', s, o, o) returning id into box;
  perform public.ingest_mail(box, jsonb_build_array(
    jsonb_build_object('message_id', 'demo-seed-1', 'thread_key', 'demo-seed-1', 'from_email', (select contact_email from public.merchants where id = cafe), 'from_name', 'Meadow Coffee House', 'subject', 'Deposit looks short this week', 'body', 'Hello, Tuesday''s deposit is lower than our sales report. Can you check?'),
    jsonb_build_object('message_id', 'demo-seed-2', 'thread_key', 'demo-seed-2', 'from_email', 'unknown.sender@example.com', 'subject', 'Change our bank account', 'body', 'Please send deposits to a new account from tomorrow. MID ' || (select mid from public.merchants where id = bakery))), now()::text);

  insert into public.agreements (party, processor_id, title, starts_on, ends_on, notice_days, auto_renews, created_by) values
    ('processor', north, 'Northline reseller agreement (demo)', current_date - 700, current_date + 45, 60, true, o), ('processor', harbor, 'Harbor Pay reseller agreement (demo)', current_date - 200, current_date + 530, 90, false, o);
  insert into public.agreements (party, iso_partner_id, title, starts_on, ends_on, notice_days, auto_renews, created_by)
    select 'iso', id, name || ' partner agreement', current_date - 300, current_date + 65, 30, true, o from public.iso_partners where code = 'ALPHA';
  insert into public.agreement_templates (name, version, body, created_by) values ('Merchant application (demo)', 1,
    E'MERCHANT APPLICATION AGREEMENT (SAMPLE TEXT, NOT LEGAL ADVICE)\n\nThis agreement is between Merchant Bloom CC LLC and {{legal_name}}, doing business as {{dba_name}}.\n\n1. Services. Merchant Bloom arranges card processing for the business through its processor.\n\n2. Fees. The business pays the fees in the schedule provided with this agreement.\n\n3. Information. {{signer_name}} confirms that the information given is accurate and that they may sign for the business.\n\n4. Term. This agreement starts on the date it is signed.', o);

  insert into public.business_expenses (kind, incurred_on, amount, description, merchant_id, created_by)
    select x.k, (m + interval '4 days')::date, x.a, x.d, null, o from generate_series(date '2026-10-01', date '2026-11-01', '1 month') m, (values ('salary', 1200.00, 'Support salary (demo)'), ('overhead', 210.00, 'Software and phones (demo)')) x(k, a, d);
  insert into public.business_expenses (kind, incurred_on, amount, description, merchant_id, created_by) values
    ('service', '2026-11-12', 320.00, 'Two on-site visits and a terminal (demo)', cafe, o), ('service', '2026-11-18', 45.00, 'Terminal shipping (demo)', bakery, o);

  insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from, created_by)
    select np, 'iso', id, 0.10, date '2026-01-01', o from public.iso_partners where code = 'ALPHA';
  insert into public.item_rates (program_id, payee_kind, payee_id, rate, effective_from, created_by) values (np, 'staff', s, 0.05, date '2026-01-01', o);
  perform public.import_items(north, (select jsonb_agg(jsonb_build_object('item', 'DEMO-' || g, 'mid', (select mid from public.merchants where id = cafe), 'status', case when g = 9 then 'declined' else 'success' end, 'amount', '25.00', 'date', '2026-11-' || lpad((g + 9)::text, 2, '0'))) from generate_series(1, 12) g));

  insert into public.schedule_audits (processor_id, item, period, units, billed_rate, contract_rate, share_pct, source_ref, status, created_by) values
    (harbor, 'Authorization fee', '2026-10-01', 4200, 0.12, 0.10, 50, 'Schedule A, page 2 (demo)', 'disputed', o), (north, 'Batch fee', '2026-11-01', 180, 0.30, 0.25, 60, 'Fee schedule, section 4 (demo)', 'open', o);
  insert into public.portfolios (name, asking_price, attrition_pct, monthly_cost, notes, created_by) values ('Lakeside book (demo)', 24000, 1.5, 150, 'Seller''s list, not checked yet', o) returning id into p;
  insert into public.portfolio_accounts (portfolio_id, mid, dba_name, monthly_residual, verified, transfer_right, evidence) values
    (p, '877000000101', 'Lakeside Deli (demo)', 640, true, true, 'Three processor statements'), (p, '877000000102', 'Lakeside Motors (demo)', 910, true, false, 'Processor statements'),
    (p, '877000000103', 'Lakeside Books (demo)', 380, false, true, null), (p, '877000000104', 'Lakeside Grill (demo)', 1240, true, true, 'Three processor statements');
  insert into public.continuity_contacts (area, primary_name, standby_name, how_to_reach, instructions, created_by) values
    ('Imports and statements', 'Sam Staff (demo)', 'Olivia Owner (demo)', 'Phone list in the office safe', 'Import by hand from the processor portal', o), ('Hosting and backups', 'Olivia Owner (demo)', 'Outside support (demo)', 'support@example.com', 'Follow the runbook', o);
  insert into public.rehearsals (kind, backup_ref, minutes, passed, result, checklist, created_by) values ('restore', 'merchant-bloom_demo.dump', 24, true, 'Sample entry: counts and fingerprints matched', '["Row counts and fingerprints matched"]', o);
  insert into public.migration_batches (name, source, notes, created_by) values ('History 2026 (demo)', 'Spreadsheets', 'Sample migration', o) returning id into b;
  insert into public.migration_items (batch_id, processor_id, period, source_file, source_rows, source_total, import_id)
    select b, i.processor_id, i.period, i.file_name, i.total_rows, (select sum(original_amount) from public.residual_lines where import_id = i.id), i.id
      from public.residual_imports i where i.voided_at is null and i.processor_id is not null and i.period >= '2026-09-01' on conflict do nothing;
  insert into public.legacy_totals (batch_id, kind, processor_id, period, key, amount)
    select b, 'mid', v.processor_id, v.period, v.mid, sum(v.current_amount) - case when v.mid = (select mid from public.merchants where id = cafe) then 5 else 0 end
      from public.residuals_view v where v.period = '2026-11-01' group by v.processor_id, v.period, v.mid;
end $$;
