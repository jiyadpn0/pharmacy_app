-- =====================================================================
-- Idempotency lock for the atomic save functions
-- Problem: two requests with the SAME idempotency key arriving at the same
-- moment both passed the "already processed?" check and both saved, so a
-- double-click / network retry could charge stock twice.
-- Fix: take a transaction-level advisory lock on the key before the check.
-- The second request waits, then finds the stored result and returns it.
-- Safe to re-run: functions that already contain the marker are skipped.
-- Run AFTER stock_convergence_master.sql and fix_entry_number_race.sql.
-- =====================================================================
DO $$
DECLARE
  r RECORD;
  v_def TEXT;
  v_new TEXT;
  v_anchor TEXT := 'IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '''' THEN';
  v_lock   TEXT := E'-- idem_lock: serialise duplicate requests with the same key\n    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '''' THEN\n      PERFORM pg_advisory_xact_lock(hashtext(''idem:'' || p_idempotency_key));\n    END IF;\n    ';
  v_done INT := 0;
BEGIN
  FOR r IN
    SELECT p.oid, p.proname
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('fn_process_sale_atomic','fn_process_purchase_atomic',
                        'fn_process_sales_return_atomic','fn_process_purchase_return_atomic',
                        'fn_process_stock_adjustment_atomic','fn_process_stock_write_off_atomic')
  LOOP
    v_def := pg_get_functiondef(r.oid);
    IF position('idem_lock' IN v_def) > 0 THEN
      RAISE NOTICE '% already has the idempotency lock', r.proname;
      CONTINUE;
    END IF;
    IF position(v_anchor IN v_def) = 0 THEN
      RAISE EXCEPTION '% has no idempotency check to protect (nothing changed)', r.proname;
    END IF;
    -- replace only the FIRST occurrence
    v_new := substr(v_def, 1, position(v_anchor IN v_def) - 1) || v_lock
             || substr(v_def, position(v_anchor IN v_def));
    EXECUTE v_new;
    v_done := v_done + 1;
    RAISE NOTICE 'patched %', r.proname;
  END LOOP;
  RAISE NOTICE 'idempotency lock applied to % function(s)', v_done;
END $$;
