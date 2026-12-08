-- =====================================================================
-- Stock start date: entries dated BEFORE it are accounts-only (they never change stock).
-- One rule for every entry type (purchase, sale, sales return, purchase return, damage, adjustment),
-- for save, edit and delete. Until a date is set nothing changes (every entry affects stock).
--
-- How it works (no stock code is rewritten):
--   * fn_entry_affects_stock(date) decides from the setting.
--   * Each entry / void function sets a transaction-local flag app.stock_effect = on/off at its start.
--   * Triggers on stock_batches / stock_ledger honour the flag: with it off, quantity changes are
--     ignored and no ledger rows are written. Stock-availability checks are skipped when it is off.
--   * An EDIT that moves an entry across the start date is rejected (STOCK_START_DATE_CROSSED).
-- Run AFTER stock_convergence_master.sql and the other fix_*.sql files. Safe to re-run.
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.app_settings (
    key TEXT PRIMARY KEY,
    value TEXT,
    updated_by TEXT,
    updated_at TIMESTAMPTZ DEFAULT NOW()
);
ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='app_settings' AND policyname='app_settings_read') THEN
    CREATE POLICY app_settings_read ON public.app_settings FOR SELECT TO authenticated USING (true);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.fn_stock_start_date() RETURNS DATE
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    SELECT NULLIF(TRIM(value), '')::DATE FROM public.app_settings WHERE key = 'stock_start_date';
$$;

CREATE OR REPLACE FUNCTION public.fn_set_stock_start_date(p_date TEXT, p_by TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
BEGIN
    IF COALESCE(TRIM(p_date), '') <> '' THEN PERFORM TRIM(p_date)::DATE; END IF;   -- reject bad dates
    INSERT INTO public.app_settings (key, value, updated_by, updated_at)
    VALUES ('stock_start_date', COALESCE(TRIM(p_date), ''), p_by, NOW())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = NOW();
    RETURN jsonb_build_object('success', true, 'stock_start_date', NULLIF(TRIM(COALESCE(p_date,'')), ''));
END $$;

-- true = the entry changes stock. Unreadable dates count as "changes stock" (safe default).
CREATE OR REPLACE FUNCTION public.fn_entry_affects_stock(p_date TEXT) RETURNS BOOLEAN
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE v_start DATE; v_d DATE;
BEGIN
    v_start := public.fn_stock_start_date();
    IF v_start IS NULL THEN RETURN true; END IF;
    BEGIN
        v_d := LEFT(TRIM(COALESCE(p_date, '')), 10)::DATE;
    EXCEPTION WHEN OTHERS THEN
        RETURN true;
    END;
    RETURN v_d >= v_start;
END $$;

-- current transaction's flag (default on)
CREATE OR REPLACE FUNCTION public.fn_stock_on() RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$ SELECT COALESCE(current_setting('app.stock_effect', true), 'on') <> 'off'; $$;

-- Sets the flag for this transaction. Returns 'cross' when an edit would move an entry across the start date.
CREATE OR REPLACE FUNCTION public.fn_apply_stock_effect(p_table TEXT, p_key_col TEXT, p_key TEXT, p_new_date TEXT, p_is_edit BOOLEAN)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE v_old_date TEXT; v_new BOOLEAN; v_old BOOLEAN;
BEGIN
    v_new := public.fn_entry_affects_stock(p_new_date);
    IF p_is_edit AND COALESCE(p_key, '') <> '' THEN
        EXECUTE format('SELECT date::text FROM public.%I WHERE %I = %L LIMIT 1', p_table, p_key_col, p_key) INTO v_old_date;
        IF v_old_date IS NOT NULL THEN
            v_old := public.fn_entry_affects_stock(v_old_date);
            IF v_old <> v_new THEN RETURN 'cross'; END IF;
        END IF;
    END IF;
    PERFORM set_config('app.stock_effect', CASE WHEN v_new THEN 'on' ELSE 'off' END, true);
    RETURN CASE WHEN v_new THEN 'on' ELSE 'off' END;
END $$;

-- Triggers: with the flag off, quantity changes are ignored and no ledger rows are written.
CREATE OR REPLACE FUNCTION public.trg_stock_batches_honour_flag() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF COALESCE(current_setting('app.stock_effect', true), 'on') = 'off' THEN
        IF TG_OP = 'UPDATE' THEN NEW.current_quantity := OLD.current_quantity;
        ELSE NEW.current_quantity := 0; END IF;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_stock_batches_flag ON public.stock_batches;
CREATE TRIGGER trg_stock_batches_flag BEFORE INSERT OR UPDATE ON public.stock_batches
    FOR EACH ROW EXECUTE FUNCTION public.trg_stock_batches_honour_flag();

CREATE OR REPLACE FUNCTION public.trg_stock_ledger_honour_flag() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF COALESCE(current_setting('app.stock_effect', true), 'on') = 'off' THEN RETURN NULL; END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_stock_ledger_flag ON public.stock_ledger;
CREATE TRIGGER trg_stock_ledger_flag BEFORE INSERT ON public.stock_ledger
    FOR EACH ROW EXECUTE FUNCTION public.trg_stock_ledger_honour_flag();

-- Patch every entry / void function: set the flag first, skip availability checks when off.
DO $$
DECLARE
  r RECORD;
  v_def TEXT;
  v_pos INT;
  v_snip TEXT;
  v_marker TEXT := 'stock_start_date_flag';
  v_anchor TEXT;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    -- fn, header table, key column, key expression, date expression, is_edit expression
    ('fn_process_sale_atomic',            'sales_invoices',          'entry_no', E'COALESCE(p_invoice->>''entry_no'', p_invoice->>''invoice_no'', '''')', 'p_invoice->>''date''',    E'COALESCE((p_invoice->>''is_edit'')::BOOLEAN, false)'),
    ('fn_process_purchase_atomic',        'purchase_entries',        'entry_no', E'COALESCE(p_purchase->>''entry_no'', '''')',                          'p_purchase->>''date''',   E'COALESCE((p_purchase->>''is_edit'')::BOOLEAN, false)'),
    ('fn_process_sales_return_atomic',    'sales_return_invoices',   'entry_no', E'COALESCE(p_return->>''entry_no'', '''')',                            'p_return->>''date''',     E'COALESCE((p_return->>''is_edit'')::BOOLEAN, false)'),
    ('fn_process_purchase_return_atomic', 'purchase_return_entries', 'entry_no', E'COALESCE(p_return->>''entry_no'', '''')',                            'p_return->>''date''',     E'COALESCE((p_return->>''is_edit'')::BOOLEAN, false)'),
    ('fn_process_stock_adjustment_atomic','stock_adjustments',       'entry_no', E'COALESCE(p_adjustment->>''entry_no'', '''')',                        'p_adjustment->>''date''', E'COALESCE((p_adjustment->>''is_edit'')::BOOLEAN, false)'),
    ('fn_process_stock_write_off_atomic', 'stock_write_offs',        'id',       E'COALESCE(p_write_off->>''id'', '''')',                               'p_write_off->>''date''',  'false'),
    -- voids: the date comes from the stored entry
    ('fn_void_sale_atomic',               'sales_invoices',          'entry_no', 'p_entry_no', NULL, 'false'),
    ('fn_void_purchase_atomic',           'purchase_entries',        'entry_no', 'p_entry_no', NULL, 'false'),
    ('fn_void_sales_return_atomic',       'sales_return_invoices',   'entry_no', 'p_entry_no', NULL, 'false'),
    ('fn_void_purchase_return_atomic',    'purchase_return_entries', 'entry_no', 'p_entry_no', NULL, 'false'),
    ('fn_void_stock_adjustment_atomic',   'stock_adjustments',       'entry_no', 'p_entry_no', NULL, 'false'),
    ('fn_void_stock_write_off_atomic',    'stock_write_offs',        'id',       'p_id',       NULL, 'false')
  ) AS t(fn, tbl, keycol, keyexpr, dateexpr, editexpr)
  LOOP
    SELECT pg_get_functiondef(p.oid) INTO v_def FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = r.fn;
    IF v_def IS NULL THEN RAISE EXCEPTION '% not found', r.fn; END IF;
    IF position(v_marker IN v_def) > 0 THEN RAISE NOTICE '% already patched', r.fn; CONTINUE; END IF;

    IF r.dateexpr IS NULL THEN
      -- void: date of the stored entry
      v_snip := format($f$    -- stock_start_date_flag
    DECLARE v_sse TEXT; v_sd TEXT;
    BEGIN
        EXECUTE format('SELECT date::text FROM public.%%I WHERE %%I = %%L LIMIT 1', %L, %L, %s) INTO v_sd;
        v_sse := public.fn_apply_stock_effect(%L, %L, %s, v_sd, false);
    END;
$f$, r.tbl, r.keycol, r.keyexpr, r.tbl, r.keycol, r.keyexpr);
    ELSE
      v_snip := format($f$    -- stock_start_date_flag
    DECLARE v_sse TEXT;
    BEGIN
        v_sse := public.fn_apply_stock_effect(%L, %L, %s, %s, %s);
        IF v_sse = 'cross' THEN
            RETURN jsonb_build_object('success', false, 'reason', 'STOCK_START_DATE_CROSSED',
                'message', 'This edit moves the entry across the stock start date, which would change stock history. Delete it and enter a new entry instead.');
        END IF;
    END;
$f$, r.tbl, r.keycol, r.keyexpr, r.dateexpr, r.editexpr);
    END IF;

    -- the main body's BEGIN is the only unindented one (function text may use Windows line ends)
    v_anchor := CASE WHEN position(E'\nBEGIN\r\n' IN v_def) > 0 THEN E'\nBEGIN\r\n' ELSE E'\nBEGIN\n' END;
    v_pos := position(v_anchor IN v_def);
    IF v_pos = 0 THEN RAISE EXCEPTION 'BEGIN anchor not found in %', r.fn; END IF;
    v_def := substr(v_def, 1, v_pos + length(v_anchor) - 1) || v_snip || substr(v_def, v_pos + length(v_anchor));
    v_def := regexp_replace(v_def, 'IF v_avail_qty', 'IF public.fn_stock_on() AND v_avail_qty', 'g');
    EXECUTE v_def;
    RAISE NOTICE '% patched', r.fn;
  END LOOP;
END $$;
