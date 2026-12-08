-- Purchase return EDIT and DELETE failed with: column pm.name does not exist
-- (product_master's column is product_name). Found by tools/virtual_multi_pc_simulator.py.
-- Patches both live functions in place. Safe to re-run.
DO $$
DECLARE
  v_fn TEXT;
  v_def TEXT;
BEGIN
  FOREACH v_fn IN ARRAY ARRAY['fn_process_purchase_return_atomic', 'fn_void_purchase_return_atomic'] LOOP
    SELECT pg_get_functiondef(p.oid) INTO v_def
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = v_fn;
    IF v_def IS NULL THEN RAISE EXCEPTION '% not found', v_fn; END IF;
    IF position('pm.name' IN v_def) > 0 THEN
      EXECUTE replace(v_def, 'pm.name', 'pm.product_name');
      RAISE NOTICE '% patched', v_fn;
    ELSE
      RAISE NOTICE '% already fine', v_fn;
    END IF;
  END LOOP;
END $$;
