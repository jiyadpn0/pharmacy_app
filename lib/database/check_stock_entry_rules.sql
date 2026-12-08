-- Self-check for fix_stock_entry_rules.sql. Changes nothing: it always ends with an error that rolls
-- everything back. Success looks like:  ERROR: SELFTEST OK ...   (any other message = a problem).
DO $$
DECLARE
  v_start TEXT; r TEXT; b BOOLEAN; n INT; j JSONB;
BEGIN
  -- 1. every function exists and the six save functions carry the override hook
  FOR r IN SELECT unnest(ARRAY['fn_process_sale_atomic','fn_process_purchase_atomic','fn_process_sales_return_atomic',
                               'fn_process_purchase_return_atomic','fn_process_stock_adjustment_atomic','fn_process_stock_write_off_atomic']) LOOP
    IF position('stock_entry_override' IN (SELECT pg_get_functiondef(p.oid) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname='public' AND p.proname = r)) = 0 THEN
      RAISE EXCEPTION 'SELFTEST FAIL: % does not read the stock_effect override', r;
    END IF;
  END LOOP;
  PERFORM public.fn_stock_rules_info();
  PERFORM public.fn_baseline_preview('2026-01-01');

  -- 2. date rule + explicit choice (using a start date of 2026-12-01, restored by the rollback)
  PERFORM public.fn_set_stock_start_date('2026-12-01', 'selftest');
  IF public.fn_effect_for('purchase_entries', 'SELFTEST-1', '2026-11-15') THEN RAISE EXCEPTION 'SELFTEST FAIL: old-dated entry should be accounts-only'; END IF;
  IF NOT public.fn_effect_for('purchase_entries', 'SELFTEST-1', '2026-12-05') THEN RAISE EXCEPTION 'SELFTEST FAIL: new-dated entry should change stock'; END IF;
  PERFORM public.fn_set_entry_stock_effect('[{"tbl":"purchase_entries","key":"SELFTEST-1","effect":"on"}]'::jsonb, 'selftest');
  IF NOT public.fn_effect_for('purchase_entries', 'SELFTEST-1', '2026-11-15') THEN RAISE EXCEPTION 'SELFTEST FAIL: explicit YES should win over the date'; END IF;
  PERFORM public.fn_set_entry_stock_effect('[{"tbl":"purchase_entries","key":"SELFTEST-1","effect":"off"}]'::jsonb, 'selftest');
  IF public.fn_effect_for('purchase_entries', 'SELFTEST-1', '2026-12-05') THEN RAISE EXCEPTION 'SELFTEST FAIL: explicit NO should win over the date'; END IF;

  -- 3. fn_apply_stock_effect: override beats the date, flag is set for the transaction, bad values ignored
  r := public.fn_apply_stock_effect('purchase_entries', 'entry_no', '', '2026-11-15', false, 'on');
  IF r <> 'on' OR public.fn_stock_on() IS NOT TRUE THEN RAISE EXCEPTION 'SELFTEST FAIL: override on gave %', r; END IF;
  r := public.fn_apply_stock_effect('purchase_entries', 'entry_no', '', '2026-12-05', false, 'off');
  IF r <> 'off' OR public.fn_stock_on() THEN RAISE EXCEPTION 'SELFTEST FAIL: override off gave %', r; END IF;
  r := public.fn_apply_stock_effect('purchase_entries', 'entry_no', '', '2026-11-15', false, 'banana');
  IF r <> 'off' THEN RAISE EXCEPTION 'SELFTEST FAIL: bad override should fall back to the date rule, got %', r; END IF;
  r := public.fn_apply_stock_effect('purchase_entries', 'entry_no', '', '2026-11-15', false);   -- old 5-argument form
  IF r <> 'off' THEN RAISE EXCEPTION 'SELFTEST FAIL: 5-argument call gave %', r; END IF;

  -- 4. baseline: starts a rebuild from the counted stock and fixes the start date
  PERFORM public.fn_set_stock_start_date('', 'selftest');
  j := public.fn_apply_inventory_baseline('2026-12-08', 'selftest', NULL);
  IF (j->>'success') <> 'true' THEN RAISE EXCEPTION 'SELFTEST FAIL: baseline did not apply: %', j; END IF;
  j := public.fn_stock_rebase_preview('2026-12-08');
  IF (j->>'batches_changed')::INT <> 0 THEN RAISE EXCEPTION 'SELFTEST FAIL: rebuilding right after a baseline changed % batches (should be 0)', j->>'batches_changed'; END IF;
  BEGIN
    PERFORM public.fn_apply_stock_start_date('2026-12-09', 'selftest');
    RAISE EXCEPTION 'SELFTEST FAIL: moving the date away from the baseline should be refused';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT LIKE 'BASELINE_FIXED%' THEN RAISE; END IF;
  END;

  RAISE EXCEPTION 'SELFTEST OK - all checks passed (nothing was changed)';
END $$;
