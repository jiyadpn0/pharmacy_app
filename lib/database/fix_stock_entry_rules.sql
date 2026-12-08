-- =====================================================================
-- Stock rules, part 2: per-entry "affect stock?" choice + inventory baseline.
-- Run AFTER fix_stock_start_date.sql and fix_stock_start_date_apply.sql. Safe to re-run.
--
-- Order of priority for every entry (save, edit, delete):
--   1. The owner's explicit choice on that entry ('on' / 'off', saved in entry_stock_effect).
--   2. Otherwise the stock start date: entries dated before it never change stock.
--   3. No start date set: the entry changes stock.
-- Inventory baseline: when the shelf count is imported and accepted, the count is saved as the
--   baseline, the start date becomes the count date, and every entry that already exists on or after
--   that date is marked 'off' (the count already includes it). Only entries made afterwards move stock.
-- =====================================================================

CREATE TABLE IF NOT EXISTS public.entry_stock_effect (
    tbl TEXT NOT NULL,
    entry_key TEXT NOT NULL,
    effect TEXT NOT NULL CHECK (effect IN ('on', 'off')),
    set_by TEXT,
    set_at TIMESTAMPTZ DEFAULT NOW(),
    PRIMARY KEY (tbl, entry_key)
);
ALTER TABLE public.entry_stock_effect ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='entry_stock_effect' AND policyname='entry_stock_effect_read') THEN
    CREATE POLICY entry_stock_effect_read ON public.entry_stock_effect FOR SELECT TO authenticated USING (true);
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.stock_baseline (
    product_id TEXT NOT NULL,
    batch_key TEXT NOT NULL,          -- LOWER(TRIM(batch_number))
    qty INT NOT NULL DEFAULT 0,
    baseline_date TEXT NOT NULL,
    run_id TEXT,
    PRIMARY KEY (product_id, batch_key)
);
ALTER TABLE public.stock_baseline ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='stock_baseline' AND policyname='stock_baseline_read') THEN
    CREATE POLICY stock_baseline_read ON public.stock_baseline FOR SELECT TO authenticated USING (true);
  END IF;
END $$;

-- Terminals compare this value to know when to pull the rules again.
CREATE OR REPLACE FUNCTION public.fn_bump_stock_rules_version() RETURNS VOID
LANGUAGE sql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    INSERT INTO public.app_settings (key, value, updated_at)
    VALUES ('stock_rules_version', to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'), NOW())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = NOW();
$$;

CREATE OR REPLACE FUNCTION public.fn_stock_rules_info() RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    SELECT jsonb_build_object(
        'start_date', (SELECT NULLIF(TRIM(value), '') FROM public.app_settings WHERE key = 'stock_start_date'),
        'version',    (SELECT value FROM public.app_settings WHERE key = 'stock_rules_version'),
        'baseline_date', (SELECT MAX(baseline_date) FROM public.stock_baseline));
$$;

-- Effective choice for one entry: explicit choice, else the date rule.
CREATE OR REPLACE FUNCTION public.fn_effect_for(p_tbl TEXT, p_key TEXT, p_date TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    SELECT COALESCE((SELECT e.effect = 'on' FROM public.entry_stock_effect e WHERE e.tbl = p_tbl AND e.entry_key = p_key),
                    public.fn_entry_affects_stock(p_date));
$$;

-- Same signature as before plus an optional override; old 5-argument calls keep working.
DROP FUNCTION IF EXISTS public.fn_apply_stock_effect(TEXT, TEXT, TEXT, TEXT, BOOLEAN);
CREATE OR REPLACE FUNCTION public.fn_apply_stock_effect(p_table TEXT, p_key_col TEXT, p_key TEXT, p_new_date TEXT, p_is_edit BOOLEAN, p_override TEXT DEFAULT NULL)
RETURNS TEXT LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE v_old_date TEXT; v_new BOOLEAN; v_old BOOLEAN; v_stored TEXT; v_ov TEXT;
BEGIN
    v_ov := CASE WHEN LOWER(COALESCE(p_override, '')) IN ('on', 'off') THEN LOWER(p_override) ELSE NULL END;
    IF COALESCE(p_key, '') <> '' THEN
        SELECT effect INTO v_stored FROM public.entry_stock_effect WHERE tbl = p_table AND entry_key = p_key;
    END IF;
    v_new := CASE WHEN v_ov IS NOT NULL THEN v_ov = 'on'
                  WHEN v_stored IS NOT NULL THEN v_stored = 'on'
                  ELSE public.fn_entry_affects_stock(p_new_date) END;
    IF p_is_edit AND COALESCE(p_key, '') <> '' THEN
        EXECUTE format('SELECT date::text FROM public.%I WHERE %I = %L LIMIT 1', p_table, p_key_col, p_key) INTO v_old_date;
        IF v_old_date IS NOT NULL THEN
            v_old := COALESCE(v_stored = 'on', public.fn_entry_affects_stock(v_old_date));
            IF v_old <> v_new THEN RETURN 'cross'; END IF;
        END IF;
    END IF;
    PERFORM set_config('app.stock_effect', CASE WHEN v_new THEN 'on' ELSE 'off' END, true);
    PERFORM set_config('app.stock_override', COALESCE(v_ov, ''), true);
    RETURN CASE WHEN v_new THEN 'on' ELSE 'off' END;
END $$;

-- When a save carried an explicit choice, remember it on the saved entry (the entry number may only
-- be known once the row is inserted, so this runs on the header tables).
CREATE OR REPLACE FUNCTION public.trg_remember_stock_effect() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE v_ov TEXT; v_key TEXT;
BEGIN
    v_ov := COALESCE(current_setting('app.stock_override', true), '');
    IF v_ov IN ('on', 'off') THEN
        v_key := CASE WHEN TG_TABLE_NAME = 'stock_write_offs' THEN to_jsonb(NEW)->>'id' ELSE to_jsonb(NEW)->>'entry_no' END;
        IF COALESCE(v_key, '') <> '' THEN
            INSERT INTO public.entry_stock_effect (tbl, entry_key, effect, set_by)
            VALUES (TG_TABLE_NAME, v_key, v_ov, 'entry')
            ON CONFLICT (tbl, entry_key) DO UPDATE SET effect = EXCLUDED.effect, set_at = NOW();
            PERFORM public.fn_bump_stock_rules_version();
        END IF;
    END IF;
    RETURN NEW;
END $$;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['sales_invoices','purchase_entries','sales_return_invoices','purchase_return_entries','stock_adjustments','stock_write_offs'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS trg_remember_stock_effect ON public.%I', t);
    EXECUTE format('CREATE TRIGGER trg_remember_stock_effect AFTER INSERT OR UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_remember_stock_effect()', t);
  END LOOP;
END $$;

-- Pass the payload's "stock_effect" into every save function (void functions use the stored choice).
DO $$
DECLARE
  r RECORD; v_def TEXT; v_marker TEXT := 'stock_entry_override'; v_n INT;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('fn_process_sale_atomic', 'p_invoice'), ('fn_process_purchase_atomic', 'p_purchase'),
    ('fn_process_sales_return_atomic', 'p_return'), ('fn_process_purchase_return_atomic', 'p_return'),
    ('fn_process_stock_adjustment_atomic', 'p_adjustment'), ('fn_process_stock_write_off_atomic', 'p_write_off')
  ) AS t(fn, payload)
  LOOP
    SELECT pg_get_functiondef(p.oid) INTO v_def FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = r.fn;
    IF v_def IS NULL THEN RAISE EXCEPTION '% not found', r.fn; END IF;
    IF position(v_marker IN v_def) > 0 THEN RAISE NOTICE '% already patched', r.fn; CONTINUE; END IF;
    IF position('stock_start_date_flag' IN v_def) = 0 THEN RAISE EXCEPTION '% was not patched by fix_stock_start_date.sql', r.fn; END IF;
    -- the original call ends with ", <edit expr>);" ; add the override before the closing bracket
    v_def := regexp_replace(v_def,
        '(v_sse := public\.fn_apply_stock_effect\([^;]*?)\);',
        '\1, ' || r.payload || E'->>''stock_effect''); -- stock_entry_override');
    IF position(v_marker IN v_def) = 0 THEN RAISE EXCEPTION 'call not found in %', r.fn; END IF;
    EXECUTE v_def;
    RAISE NOTICE '% patched', r.fn;
  END LOOP;
END $$;

-- Stock computed from documents: explicit choice first, then the date rule; plus the baseline.
CREATE OR REPLACE FUNCTION public.fn_stock_compute(p_start DATE)
RETURNS TABLE(product_id TEXT, batch_key TEXT, qty BIGINT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    WITH mv AS (
        SELECT TRIM(i.product_id) AS pid, LOWER(TRIM(COALESCE(i.batch_number, i.batch))) AS bk,
               (COALESCE(i.quantity, i.qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1)
                + COALESCE(i.loose_qty, 0)
                + COALESCE(i.f_qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1))::BIGINT AS q
        FROM public.purchase_items i JOIN public.purchase_entries h ON h.entry_no = i.entry_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND public.fn_effect_for('purchase_entries', h.entry_no::text, h.date::text)
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(COALESCE(i.batch_number, i.batch))),
               -(COALESCE(i.quantity, i.qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1)
                + COALESCE(i.loose_qty, 0)
                + COALESCE(i.f_qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1))::BIGINT
        FROM public.purchase_return_items i JOIN public.purchase_return_entries h ON h.entry_no = i.entry_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND public.fn_effect_for('purchase_return_entries', h.entry_no::text, h.date::text)
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(i.batch_number)),
               -(COALESCE(i.quantity, i.qty, 0) + COALESCE(i.f_qty, 0))::BIGINT
        FROM public.sales_items i JOIN public.sales_invoices h ON h.entry_no = i.invoice_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND COALESCE(i.is_deleted, 0) = 0
          AND public.fn_effect_for('sales_invoices', h.entry_no::text, h.date::text)
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(i.batch_number)), COALESCE(i.quantity, i.qty, 0)::BIGINT
        FROM public.sales_return_items i JOIN public.sales_return_invoices h ON h.entry_no = i.return_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND public.fn_effect_for('sales_return_invoices', h.entry_no::text, h.date::text)
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(i.batch_number)), COALESCE(i.qty, 0)::BIGINT
        FROM public.stock_adjustment_items i JOIN public.stock_adjustments h ON h.entry_no = i.adjustment_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND public.fn_effect_for('stock_adjustments', h.entry_no::text, h.date::text)
        UNION ALL
        SELECT TRIM(w.product_id), LOWER(TRIM(w.batch_number)), -COALESCE(w.quantity, 0)::BIGINT
        FROM public.stock_write_offs w
        WHERE COALESCE(w.is_deleted, 0) = 0 AND public.fn_effect_for('stock_write_offs', w.id::text, w.date::text)
        UNION ALL
        SELECT TRIM(b.product_id), b.batch_key, b.qty::BIGINT
        FROM public.stock_baseline b
        WHERE p_start IS NOT NULL AND b.baseline_date = p_start::text
    )
    SELECT pid, bk, SUM(q)::BIGINT FROM mv WHERE pid <> '' GROUP BY pid, bk;
$$;

-- Setting the date by hand must not break a baseline: the baseline fixes the start date.
CREATE OR REPLACE FUNCTION public.fn_apply_stock_start_date(p_date TEXT, p_by TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE
    v_run TEXT := 'REBASE-' || to_char(NOW(), 'YYYYMMDDHH24MISS');
    v_changed INT; v_neg INT; v_bd TEXT;
BEGIN
    IF COALESCE(TRIM(p_date), '') <> '' THEN PERFORM TRIM(p_date)::DATE; END IF;
    SELECT MAX(baseline_date) INTO v_bd FROM public.stock_baseline;
    IF v_bd IS NOT NULL AND COALESCE(TRIM(p_date), '') <> '' AND TRIM(p_date) <> v_bd THEN
        RAISE EXCEPTION 'BASELINE_FIXED: the start date is fixed to % by the inventory baseline. Clear the date first to remove the baseline.', v_bd;
    END IF;
    LOCK TABLE public.stock_batches IN SHARE ROW EXCLUSIVE MODE;
    IF COALESCE(TRIM(p_date), '') = '' THEN DELETE FROM public.stock_baseline; END IF;
    INSERT INTO public.app_settings (key, value, updated_by, updated_at)
    VALUES ('stock_start_date', COALESCE(TRIM(p_date), ''), p_by, NOW())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = NOW();

    CREATE TEMP TABLE _rb ON COMMIT DROP AS
    SELECT b.id, b.product_id, b.batch_number, b.current_quantity AS old_q,
           CASE WHEN b.id = (SELECT MIN(b2.id) FROM public.stock_batches b2
                             WHERE TRIM(b2.product_id) = TRIM(b.product_id) AND LOWER(TRIM(b2.batch_number)) = LOWER(TRIM(b.batch_number)))
                THEN COALESCE(c.qty, 0)::INT ELSE 0 END AS new_q
    FROM public.stock_batches b
    LEFT JOIN public.fn_stock_compute(NULLIF(TRIM(COALESCE(p_date, '')), '')::DATE) c
           ON c.product_id = TRIM(b.product_id) AND c.batch_key = LOWER(TRIM(b.batch_number));

    SELECT COUNT(*) FILTER (WHERE new_q < 0) INTO v_neg FROM _rb;
    IF v_neg > 0 THEN
        RAISE EXCEPTION 'REBASE_NEGATIVE: % batches would go below zero. Enter opening stock (stock adjustments dated on/after the start date) first.', v_neg;
    END IF;

    INSERT INTO public.stock_rebase_log (run_id, product_id, batch_number, batch_row_id, old_quantity, new_quantity, start_date, done_by)
    SELECT v_run, product_id, batch_number, id, old_q, new_q, COALESCE(TRIM(p_date), ''), p_by FROM _rb WHERE old_q <> new_q;
    UPDATE public.stock_batches b SET current_quantity = r.new_q, updated_at = NOW()
    FROM _rb r WHERE r.id = b.id AND r.old_q <> r.new_q;
    GET DIAGNOSTICS v_changed = ROW_COUNT;
    PERFORM public.fn_bump_stock_rules_version();
    RETURN jsonb_build_object('success', true, 'run_id', v_run, 'batches_changed', v_changed,
                              'stock_start_date', NULLIF(TRIM(COALESCE(p_date, '')), ''));
END $$;

-- Marks entries (bulk imports) as changing / not changing stock. p_rows: [{"tbl":"purchase_entries","key":"12","effect":"off"}]
CREATE OR REPLACE FUNCTION public.fn_set_entry_stock_effect(p_rows JSONB, p_by TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE r JSONB; n INT := 0;
BEGIN
    FOR r IN SELECT * FROM jsonb_array_elements(COALESCE(p_rows, '[]'::jsonb)) LOOP
        IF r->>'tbl' NOT IN ('sales_invoices','purchase_entries','sales_return_invoices','purchase_return_entries','stock_adjustments','stock_write_offs')
           OR r->>'effect' NOT IN ('on', 'off') OR COALESCE(r->>'key', '') = '' THEN CONTINUE; END IF;
        INSERT INTO public.entry_stock_effect (tbl, entry_key, effect, set_by)
        VALUES (r->>'tbl', r->>'key', r->>'effect', p_by)
        ON CONFLICT (tbl, entry_key) DO UPDATE SET effect = EXCLUDED.effect, set_by = EXCLUDED.set_by, set_at = NOW();
        n := n + 1;
    END LOOP;
    IF n > 0 THEN PERFORM public.fn_bump_stock_rules_version(); END IF;
    RETURN jsonb_build_object('success', true, 'rows', n);
END $$;

-- Preview of an inventory baseline: what the cloud holds right now.
CREATE OR REPLACE FUNCTION public.fn_baseline_preview(p_date TEXT)
RETURNS JSONB LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    SELECT jsonb_build_object('success', true,
        'cloud_units', (SELECT COALESCE(SUM(current_quantity), 0) FROM public.stock_batches),
        'cloud_batches', (SELECT COUNT(*) FROM public.stock_batches),
        'entries_marked', (
            (SELECT COUNT(*) FROM public.sales_invoices WHERE LEFT(date::text, 10) >= TRIM(p_date)) +
            (SELECT COUNT(*) FROM public.purchase_entries WHERE LEFT(date::text, 10) >= TRIM(p_date)) +
            (SELECT COUNT(*) FROM public.sales_return_invoices WHERE LEFT(date::text, 10) >= TRIM(p_date)) +
            (SELECT COUNT(*) FROM public.purchase_return_entries WHERE LEFT(date::text, 10) >= TRIM(p_date)) +
            (SELECT COUNT(*) FROM public.stock_adjustments WHERE LEFT(date::text, 10) >= TRIM(p_date)) +
            (SELECT COUNT(*) FROM public.stock_write_offs WHERE LEFT(date::text, 10) >= TRIM(p_date))));
$$;

-- Accept the stock now in the cloud as the baseline. Call it after the imported inventory has synced;
-- p_expected_units is the total the importing PC holds, and the call is refused if the cloud differs.
CREATE OR REPLACE FUNCTION public.fn_apply_inventory_baseline(p_date TEXT, p_by TEXT DEFAULT NULL, p_expected_units BIGINT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE
    v_run TEXT := 'BASELINE-' || to_char(NOW(), 'YYYYMMDDHH24MISS');
    v_units BIGINT; v_marked INT := 0; v_n INT; t TEXT; v_key TEXT;
BEGIN
    IF COALESCE(TRIM(p_date), '') = '' THEN RAISE EXCEPTION 'BASELINE_DATE_REQUIRED'; END IF;
    PERFORM TRIM(p_date)::DATE;
    LOCK TABLE public.stock_batches IN SHARE ROW EXCLUSIVE MODE;
    SELECT COALESCE(SUM(current_quantity), 0) INTO v_units FROM public.stock_batches;
    IF p_expected_units IS NOT NULL AND v_units <> p_expected_units THEN
        RAISE EXCEPTION 'BASELINE_NOT_SYNCED: the cloud holds % units but this PC holds %. Wait for sync to finish and try again.', v_units, p_expected_units;
    END IF;

    -- entries that already exist on/after the date are included in the count
    FOREACH t IN ARRAY ARRAY['sales_invoices','purchase_entries','sales_return_invoices','purchase_return_entries','stock_adjustments','stock_write_offs'] LOOP
        v_key := CASE WHEN t = 'stock_write_offs' THEN 'id' ELSE 'entry_no' END;
        EXECUTE format($q$INSERT INTO public.entry_stock_effect (tbl, entry_key, effect, set_by)
                          SELECT %L, %I::text, 'off', %L FROM public.%I WHERE LEFT(date::text, 10) >= %L
                          ON CONFLICT (tbl, entry_key) DO UPDATE SET effect = 'off', set_by = EXCLUDED.set_by, set_at = NOW()$q$,
                       t, v_key, COALESCE(p_by, 'baseline'), t, TRIM(p_date));
        GET DIAGNOSTICS v_n = ROW_COUNT;
        v_marked := v_marked + v_n;
    END LOOP;

    DELETE FROM public.stock_baseline;
    INSERT INTO public.stock_baseline (product_id, batch_key, qty, baseline_date, run_id)
    SELECT TRIM(product_id), LOWER(TRIM(batch_number)), SUM(current_quantity)::INT, TRIM(p_date), v_run
    FROM public.stock_batches WHERE COALESCE(TRIM(product_id), '') <> ''
    GROUP BY TRIM(product_id), LOWER(TRIM(batch_number));

    INSERT INTO public.app_settings (key, value, updated_by, updated_at)
    VALUES ('stock_start_date', TRIM(p_date), p_by, NOW())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = NOW();

    INSERT INTO public.stock_rebase_log (run_id, product_id, batch_number, batch_row_id, old_quantity, new_quantity, start_date, done_by)
    VALUES (v_run, '*BASELINE*', '*', NULL, v_units, v_units, TRIM(p_date), p_by);
    PERFORM public.fn_bump_stock_rules_version();
    RETURN jsonb_build_object('success', true, 'run_id', v_run, 'units', v_units, 'entries_marked', v_marked, 'stock_start_date', TRIM(p_date));
END $$;
