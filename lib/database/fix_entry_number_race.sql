-- =====================================================================
-- FIX: two PCs saving at the same time got the SAME entry number.
--
-- Cause (confirmed on the live project): the five save functions
-- (fn_process_sale_atomic, fn_process_purchase_atomic,
--  fn_process_sales_return_atomic, fn_process_purchase_return_atomic,
--  fn_process_stock_adjustment_atomic) used the number sent by the PC
-- (the on-screen preview). If that number already existed, the sale/return
-- functions treated the save as an EDIT of the other PC's bill.
--
-- Fix: for a NEW document the server ignores the number sent by the PC and
-- takes the next one from public.allocate_entry_sequence(), which row-locks
-- voucher_sequences. First save gets 6, the second waits and gets 7. The
-- number is allocated in the same transaction as the save, so a failed save
-- does not burn a number.
--
-- Compatible with the OLD app (sends a number + is_edit=false -> ignored) and
-- the NEW 4.6.2 app (sends an empty number). Edits are untouched.
--
-- HOW TO RUN: Supabase > SQL Editor > paste this whole file > Run.
-- The block is all-or-nothing: if anything does not match, it raises an error
-- and changes NOTHING. A copy of your current functions is saved in
-- public._fn_backup_entry_fix BEFORE any change (rollback at the bottom).
-- Safe to run more than once.
-- =====================================================================

DO $do$
DECLARE
    r        RECORD;
    v_def    TEXT;
    v_count  INT;
    v_n      INT;
    v_old    TEXT;
    v_new    TEXT;
BEGIN
    -- The counter function must exist
    IF NOT EXISTS (
        SELECT 1 FROM pg_proc
        WHERE proname = 'allocate_entry_sequence' AND pronamespace = 'public'::regnamespace
    ) THEN
        RAISE EXCEPTION 'public.allocate_entry_sequence() does not exist on this project. Nothing was changed.';
    END IF;

    -- Load the live definitions
    CREATE TEMP TABLE _fn_defs (fn TEXT PRIMARY KEY, def TEXT) ON COMMIT DROP;
    INSERT INTO _fn_defs
    SELECT p.proname, replace(pg_get_functiondef(p.oid), E'\r\n', E'\n')
    FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace
      AND p.proname IN (
          'fn_process_sale_atomic',
          'fn_process_purchase_atomic',
          'fn_process_sales_return_atomic',
          'fn_process_purchase_return_atomic',
          'fn_process_stock_adjustment_atomic');

    SELECT count(*) INTO v_n FROM _fn_defs;
    IF v_n <> 5 THEN
        RAISE EXCEPTION 'Expected 5 save functions, found %. Nothing was changed.', v_n;
    END IF;

    -- Skip any function that is already patched (makes re-running safe)
    DELETE FROM _fn_defs WHERE def LIKE '%allocate_entry_sequence%';
    GET DIAGNOSTICS v_n = ROW_COUNT;
    IF v_n > 0 THEN
        RAISE NOTICE '% function(s) already patched - skipped', v_n;
    END IF;

    -- Save a copy of what is live right now (for rollback)
    CREATE TABLE IF NOT EXISTS public._fn_backup_entry_fix (
        fn TEXT, def TEXT, saved_at TIMESTAMPTZ DEFAULT now());
    ALTER TABLE public._fn_backup_entry_fix ENABLE ROW LEVEL SECURITY;
    REVOKE ALL ON public._fn_backup_entry_fix FROM anon, authenticated;
    INSERT INTO public._fn_backup_entry_fix (fn, def) SELECT fn, def FROM _fn_defs;

    -- Apply each patch. Every anchor must match EXACTLY once.
    FOR r IN
        SELECT * FROM (VALUES

        -- ---------------- SALES ----------------
        ('fn_process_sale_atomic',
         $q$v_is_deleted INT;$q$,
         $q$v_is_deleted INT;
    v_is_edit BOOLEAN;$q$),

        ('fn_process_sale_atomic',
         $q$    v_is_deleted := COALESCE(NULLIF(p_invoice->>'is_deleted', '')::INT, 0);$q$,
         $q$    v_is_deleted := COALESCE(NULLIF(p_invoice->>'is_deleted', '')::INT, 0);
    v_is_edit := COALESCE(NULLIF(p_invoice->>'is_edit', '')::BOOLEAN, false);

    -- NEW sale: ignore the number sent by the PC; take the next one from the locked counter.
    IF v_is_deleted = 0 AND (v_entry_no = '' OR (NOT v_is_edit AND (p_invoice -> 'is_edit') IS NOT NULL)) THEN
        v_entry_no := public.allocate_entry_sequence('sales_invoices', TRIM(COALESCE(p_invoice->>'financial_year', '')))::TEXT;
    END IF;$q$),

        -- ---------------- PURCHASES ----------------
        ('fn_process_purchase_atomic',
         $q$    v_is_edit := COALESCE((p_purchase->>'is_edit')::BOOLEAN, false);$q$,
         $q$    v_is_edit := COALESCE((p_purchase->>'is_edit')::BOOLEAN, false);

    -- NEW purchase: take the next number from the locked counter.
    IF v_entry_no = '' OR (NOT v_is_edit AND (p_purchase -> 'is_edit') IS NOT NULL) THEN
        v_entry_no := public.allocate_entry_sequence('purchase_entries', TRIM(COALESCE(p_purchase->>'financial_year', '')))::TEXT;
    END IF;$q$),

        -- ---------------- SALES RETURNS ----------------
        ('fn_process_sales_return_atomic',
         $q$v_reversal_qty INT;$q$,
         $q$v_reversal_qty INT;
    v_is_edit BOOLEAN;$q$),

        ('fn_process_sales_return_atomic',
         $q$    v_user_id := TRIM(COALESCE(p_return->>'done_by', 'Cashier'));$q$,
         $q$    v_user_id := TRIM(COALESCE(p_return->>'done_by', 'Cashier'));
    v_is_edit := COALESCE(NULLIF(p_return->>'is_edit', '')::BOOLEAN, false);

    -- NEW sales return: take the next number from the locked counter.
    IF v_entry_no = '' OR (NOT v_is_edit AND (p_return -> 'is_edit') IS NOT NULL) THEN
        v_entry_no := public.allocate_entry_sequence('sales_return_invoices', TRIM(COALESCE(p_return->>'financial_year', '')))::TEXT;
    END IF;$q$),

        -- ---------------- PURCHASE RETURNS ----------------
        ('fn_process_purchase_return_atomic',
         $q$v_reversal_qty INT;$q$,
         $q$v_reversal_qty INT;
    v_is_edit BOOLEAN;$q$),

        ('fn_process_purchase_return_atomic',
         $q$    v_user_id := TRIM(COALESCE(p_return->>'done_by', 'Admin'));$q$,
         $q$    v_user_id := TRIM(COALESCE(p_return->>'done_by', 'Admin'));
    v_is_edit := COALESCE(NULLIF(p_return->>'is_edit', '')::BOOLEAN, false);

    -- NEW purchase return: take the next number from the locked counter.
    IF v_entry_no = '' OR (NOT v_is_edit AND (p_return -> 'is_edit') IS NOT NULL) THEN
        v_entry_no := public.allocate_entry_sequence('purchase_return_entries', TRIM(COALESCE(p_return->>'financial_year', '')))::TEXT;
    END IF;$q$),

        -- ---------------- STOCK ADJUSTMENTS ----------------
        ('fn_process_stock_adjustment_atomic',
         $q$v_response JSONB;$q$,
         $q$v_response JSONB;
    v_is_edit BOOLEAN;$q$),

        ('fn_process_stock_adjustment_atomic',
         $q$    v_user_id := TRIM(COALESCE(p_adjustment->>'done_by', 'Admin'));$q$,
         $q$    v_user_id := TRIM(COALESCE(p_adjustment->>'done_by', 'Admin'));
    v_is_edit := COALESCE(NULLIF(p_adjustment->>'is_edit', '')::BOOLEAN, false);

    -- NEW adjustment: take the next number from the locked counter.
    IF v_entry_no = '' OR v_entry_no = 'AUTO' OR (NOT v_is_edit AND (p_adjustment -> 'is_edit') IS NOT NULL) THEN
        v_entry_no := public.allocate_entry_sequence('stock_adjustments', TRIM(COALESCE(p_adjustment->>'financial_year', '')))::TEXT;
    END IF;$q$)

        ) AS t(fn, old_txt, new_txt)
    LOOP
        SELECT def INTO v_def FROM _fn_defs WHERE fn = r.fn;
        IF NOT FOUND THEN CONTINUE; END IF;   -- already patched

        -- Normalise Windows line endings so anchors match the stored function text.
        v_old := replace(r.old_txt, chr(13) || chr(10), chr(10));
        v_new := replace(r.new_txt, chr(13) || chr(10), chr(10));
        v_count := (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old);
        IF v_count <> 1 THEN
            RAISE EXCEPTION '% : expected code was found % times (need exactly 1). Nothing was changed. Send this function to support.', r.fn, v_count;
        END IF;

        UPDATE _fn_defs SET def = replace(def, v_old, v_new) WHERE fn = r.fn;
    END LOOP;

    -- Install the patched functions
    FOR r IN SELECT fn, def FROM _fn_defs ORDER BY fn LOOP
        EXECUTE r.def;
        RAISE NOTICE '% patched', r.fn;
    END LOOP;
END
$do$;


-- ---------------------------------------------------------------------
-- VERIFY (run after the block above). All 5 rows must say patched = true.
-- ---------------------------------------------------------------------
SELECT p.proname,
       position('allocate_entry_sequence' IN pg_get_functiondef(p.oid)) > 0 AS patched
FROM pg_proc p
WHERE p.pronamespace = 'public'::regnamespace
  AND p.proname IN (
      'fn_process_sale_atomic','fn_process_purchase_atomic',
      'fn_process_sales_return_atomic','fn_process_purchase_return_atomic',
      'fn_process_stock_adjustment_atomic')
ORDER BY p.proname;


-- ---------------------------------------------------------------------
-- ROLLBACK (only if you need to undo). Restores the ORIGINAL functions
-- from the copy saved above. Run this block on its own.
-- ---------------------------------------------------------------------
-- DO $$
-- DECLARE r RECORD;
-- BEGIN
--   FOR r IN SELECT DISTINCT ON (fn) fn, def
--            FROM public._fn_backup_entry_fix ORDER BY fn, saved_at ASC
--   LOOP
--     EXECUTE r.def;
--   END LOOP;
-- END $$;
