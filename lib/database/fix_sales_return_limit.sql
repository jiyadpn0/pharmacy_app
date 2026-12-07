-- =====================================================================
-- Sales return: cumulative return limit
-- Problem: a return was only checked against the quantity billed on the
-- original invoice, not against what had ALREADY been returned on it, so the
-- same goods could be returned repeatedly (refund + stock added each time).
-- Fix: in fn_process_sales_return_atomic, reject when
--   quantity returned earlier (other, non-deleted returns of the same invoice)
--   + quantity in this return  >  quantity sold on that invoice.
-- If the original invoice's lines are not on the server the check is skipped.
-- Safe to re-run (marker sr_limit). Run AFTER stock_convergence_master.sql and
-- fix_idempotency_lock.sql.
-- =====================================================================
DO $$
DECLARE
  v_oid OID;
  v_def TEXT;
  v_anchor TEXT := E'    FOR v_delta_rec IN';
  v_block TEXT := $blk$    -- sr_limit: cannot return more than was sold on the original invoice
    DECLARE
        v_chk RECORD;
        v_orig TEXT := TRIM(COALESCE(p_return->>'original_invoice_no', ''));
        v_sold INT;
        v_ret INT;
    BEGIN
        IF v_orig <> '' THEN
            FOR v_chk IN
                SELECT product_id AS pid, batch_norm AS bn, SUM(delta) AS new_qty
                FROM _sr_net_delta WHERE delta > 0
                GROUP BY product_id, batch_norm
            LOOP
                SELECT COALESCE(SUM(COALESCE(NULLIF(to_jsonb(si)->>'qty','')::INT, NULLIF(to_jsonb(si)->>'quantity','')::INT, 0)), 0)
                INTO v_sold
                FROM public.sales_items si
                WHERE si.invoice_no = v_orig
                  AND TRIM(si.product_id) = v_chk.pid
                  AND LOWER(TRIM(si.batch_number)) = v_chk.bn;
                IF v_sold = 0 THEN CONTINUE; END IF;

                SELECT COALESCE(SUM(COALESCE(NULLIF(to_jsonb(ri)->>'quantity','')::INT, NULLIF(to_jsonb(ri)->>'qty','')::INT, 0)), 0)
                INTO v_ret
                FROM public.sales_return_items ri
                JOIN public.sales_return_invoices rh ON rh.entry_no = ri.return_no
                WHERE rh.original_invoice_no = v_orig
                  AND COALESCE(rh.is_deleted, 0) = 0
                  AND rh.entry_no <> v_entry_no
                  AND (v_fy = '' OR COALESCE(rh.financial_year, '') = v_fy)
                  AND TRIM(ri.product_id) = v_chk.pid
                  AND LOWER(TRIM(ri.batch_number)) = v_chk.bn;

                IF v_chk.new_qty + v_ret > v_sold THEN
                    RETURN jsonb_build_object(
                        'success', false,
                        'reason', 'RETURN_EXCEEDS_SOLD',
                        'product_id', v_chk.pid,
                        'batch_number', v_chk.bn,
                        'message', 'Return exceeds quantity sold on invoice ' || v_orig
                                   || ' (batch ' || v_chk.bn || '): sold ' || v_sold
                                   || ', already returned ' || v_ret || ', this return ' || v_chk.new_qty || '.'
                    );
                END IF;
            END LOOP;
        END IF;
    END;

$blk$;
BEGIN
  SELECT p.oid INTO v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'fn_process_sales_return_atomic';
  IF v_oid IS NULL THEN RAISE EXCEPTION 'fn_process_sales_return_atomic not found'; END IF;
  v_def := pg_get_functiondef(v_oid);
  IF position('sr_limit' IN v_def) > 0 THEN
    RAISE NOTICE 'already patched'; RETURN;
  END IF;
  IF position(v_anchor IN v_def) = 0 THEN
    RAISE EXCEPTION 'anchor not found (nothing changed)';
  END IF;
  v_def := substr(v_def, 1, position(v_anchor IN v_def) - 1) || v_block || substr(v_def, position(v_anchor IN v_def));
  EXECUTE v_def;
  RAISE NOTICE 'sales return limit applied';
END $$;
