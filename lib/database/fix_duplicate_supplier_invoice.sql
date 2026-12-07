-- =====================================================================
-- Purchase: block the same supplier invoice being entered twice
-- Problem: nothing on the server stopped two PCs (or one PC twice) from saving
-- the same supplier invoice number, so stock was added twice. The only guard was
-- a red box on one PC's screen.
-- Fix: in fn_process_purchase_atomic, reject a NEW purchase (or an edit that
-- changes the supplier / invoice number) when another active purchase with the
-- same supplier + invoice number exists in the same financial year.
-- A transaction advisory lock on supplier+invoice makes two simultaneous saves
-- queue up, so the second one sees the first and is rejected.
-- Blank invoice numbers are not checked. The check runs before a number is
-- allocated, so a rejected save does not use up an entry number.
-- Safe to re-run (marker dup_sup_inv). Run AFTER stock_convergence_master.sql and
-- fix_idempotency_lock.sql.
-- =====================================================================
DO $$
DECLARE
  v_oid OID;
  v_def TEXT;
  v_anchor TEXT := E'    IF v_entry_no <> '''' THEN';
  v_block TEXT := $blk$    -- dup_sup_inv: same supplier + invoice number cannot be entered twice
    DECLARE
        v_chk_sup TEXT := LOWER(TRIM(COALESCE(p_purchase->>'supplier_name', '')));
        v_chk_inv TEXT := LOWER(TRIM(COALESCE(p_purchase->>'sup_inv_no', '')));
        v_old_sup TEXT;
        v_old_inv TEXT;
        v_dup_entry TEXT;
        v_check BOOLEAN := true;
    BEGIN
        IF v_chk_sup = '' OR v_chk_inv = '' THEN
            v_check := false;
        ELSIF v_is_edit AND v_entry_no <> '' THEN
            SELECT LOWER(TRIM(COALESCE(supplier_name, ''))), LOWER(TRIM(COALESCE(sup_inv_no, '')))
            INTO v_old_sup, v_old_inv
            FROM public.purchase_entries WHERE entry_no = v_entry_no;
            IF FOUND AND v_old_sup = v_chk_sup AND v_old_inv = v_chk_inv THEN
                v_check := false;  -- editing a bill without changing supplier / invoice number
            END IF;
        END IF;

        IF v_check THEN
            PERFORM pg_advisory_xact_lock(hashtext('supinv:' || v_chk_sup || '|' || v_chk_inv || '|' || v_fy));
            SELECT entry_no INTO v_dup_entry
            FROM public.purchase_entries
            WHERE LOWER(TRIM(COALESCE(supplier_name, ''))) = v_chk_sup
              AND LOWER(TRIM(COALESCE(sup_inv_no, ''))) = v_chk_inv
              AND COALESCE(financial_year, '') = v_fy
              AND COALESCE(is_deleted, 0) = 0
              AND entry_no <> v_entry_no
            LIMIT 1;
            IF v_dup_entry IS NOT NULL THEN
                RETURN jsonb_build_object(
                    'success', false,
                    'reason', 'DUPLICATE_SUPPLIER_INVOICE',
                    'entry_no', v_dup_entry,
                    'message', 'Supplier invoice ' || (p_purchase->>'sup_inv_no') || ' is already entered as Purchase #'
                               || v_dup_entry || '. Nothing was saved.'
                );
            END IF;
        END IF;
    END;

$blk$;
BEGIN
  SELECT p.oid INTO v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'fn_process_purchase_atomic';
  IF v_oid IS NULL THEN RAISE EXCEPTION 'fn_process_purchase_atomic not found'; END IF;
  v_def := pg_get_functiondef(v_oid);
  IF position('dup_sup_inv' IN v_def) > 0 THEN
    RAISE NOTICE 'already patched'; RETURN;
  END IF;
  IF position(v_anchor IN v_def) = 0 THEN
    RAISE EXCEPTION 'anchor not found (nothing changed)';
  END IF;
  v_def := substr(v_def, 1, position(v_anchor IN v_def) - 1) || v_block || substr(v_def, position(v_anchor IN v_def));
  EXECUTE v_def;
  RAISE NOTICE 'duplicate supplier invoice check applied';
END $$;
