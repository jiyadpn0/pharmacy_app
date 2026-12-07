-- =====================================================================
-- FIX: two PCs saving at the same time received the SAME entry number.
--
-- Cause: for a NEW document the save RPCs kept the number sent by the PC
-- (the on-screen preview, e.g. 6) unless that number already existed on the
-- server. Two simultaneous saves both found "6" free, and the later insert
-- hit `ON CONFLICT (entry_no) DO UPDATE`, i.e. it could OVERWRITE the first.
--
-- Fix: for a NEW document the server now ALWAYS takes the next number from
-- public.allocate_entry_sequence(), which row-locks voucher_sequences. The
-- first save to reach the server gets 6, the second waits and gets 7.
-- The sequence bump happens in the same transaction as the save, so a failed
-- save rolls the number back (no gaps from failed saves).
--
-- Affects: sales, purchases, sales returns, purchase returns, stock adjustments.
-- Edits are unchanged (they keep their existing number).
--
-- Safe to run more than once. Take a backup first. Run in the SQL Editor.
-- It patches the functions that are LIVE in your project, and raises an
-- error (changing nothing for that function) if the expected code is not found.
-- =====================================================================

DO $$
DECLARE
    r        RECORD;
    def      TEXT;
    newdef   TEXT;
    patched  INT := 0;
    skipped  INT := 0;
BEGIN
    FOR r IN
        SELECT p.oid, p.proname
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname IN (
              'fn_process_sale_atomic',
              'fn_process_purchase_atomic',
              'fn_process_sales_return_atomic',
              'fn_process_purchase_return_atomic',
              'fn_process_stock_adjustment_atomic'
          )
        ORDER BY p.proname
    LOOP
        def    := pg_get_functiondef(r.oid);
        newdef := def;

        -- sales / purchase / sales return / purchase return
        newdef := replace(newdef,
            'IF v_entry_no = '''' OR v_existing_found THEN',
            'IF NOT v_is_edit THEN');
        -- stock adjustment
        newdef := replace(newdef,
            'IF v_entry_no = '''' OR v_entry_no = ''AUTO'' OR v_existing_found THEN',
            'IF NOT v_is_edit THEN');

        IF newdef = def THEN
            IF position('IF NOT v_is_edit THEN' IN def) > 0
               AND position('allocate_entry_sequence' IN def) > 0 THEN
                skipped := skipped + 1;
                RAISE NOTICE '% is already patched - skipped', r.proname;
            ELSE
                RAISE EXCEPTION
                    '% : expected allocation code not found. Nothing was changed. Send this function to support: SELECT pg_get_functiondef(''public.%''::regproc);',
                    r.proname, r.proname;
            END IF;
        ELSE
            EXECUTE newdef;
            patched := patched + 1;
            RAISE NOTICE '% patched', r.proname;
        END IF;
    END LOOP;

    RAISE NOTICE 'Done: % patched, % already patched.', patched, skipped;
END $$;


-- ---------------------------------------------------------------------
-- VERIFY (run after the block above). All 5 rows must say patched = true.
-- ---------------------------------------------------------------------
SELECT p.proname,
       position('IF NOT v_is_edit THEN' IN pg_get_functiondef(p.oid)) > 0 AS patched
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
      'fn_process_sale_atomic','fn_process_purchase_atomic',
      'fn_process_sales_return_atomic','fn_process_purchase_return_atomic',
      'fn_process_stock_adjustment_atomic')
ORDER BY p.proname;
