-- =====================================================================
-- Setting the stock start date for real: preview + apply (with stock rebase)
--
-- Why: the start date only changes how NEW entries act. Stock already on the shelf was built from
-- every earlier entry, so when the date is set the stored batch quantities must be rebuilt from the
-- entries dated on/after it (opening-stock adjustments + everything later). Same formulas the app's
-- local rebuild uses. Run AFTER fix_stock_start_date.sql. Safe to re-run.
--
-- Cut-over flow for the shop: 1) count the shelves, 2) enter the count as Stock Adjustment entries
-- dated on/after the chosen date, 3) preview, 4) apply.
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.stock_rebase_log (
    id BIGSERIAL PRIMARY KEY,
    run_id TEXT,
    product_id TEXT,
    batch_number TEXT,
    batch_row_id TEXT,
    old_quantity INT,
    new_quantity INT,
    start_date TEXT,
    done_by TEXT,
    done_at TIMESTAMPTZ DEFAULT NOW()
);
ALTER TABLE public.stock_rebase_log ENABLE ROW LEVEL SECURITY;

-- Computed stock per product + batch from the entries that count for stock when the start date is p_start.
CREATE OR REPLACE FUNCTION public.fn_stock_compute(p_start DATE)
RETURNS TABLE(product_id TEXT, batch_key TEXT, qty BIGINT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
    WITH ok_date AS (SELECT 1),
    mv AS (
        SELECT TRIM(i.product_id) AS pid, LOWER(TRIM(COALESCE(i.batch_number, i.batch))) AS bk,
               (COALESCE(i.quantity, i.qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1)
                + COALESCE(i.loose_qty, 0)
                + COALESCE(i.f_qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1))::BIGINT AS q
        FROM public.purchase_items i JOIN public.purchase_entries h ON h.entry_no = i.entry_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND (p_start IS NULL OR public.fn_entry_affects_stock(h.date::text))
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(COALESCE(i.batch_number, i.batch))),
               -(COALESCE(i.quantity, i.qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1)
                + COALESCE(i.loose_qty, 0)
                + COALESCE(i.f_qty, 0) * GREATEST(COALESCE(NULLIF(i.packin, 0), NULLIF(i.packing, 0), 1), 1))::BIGINT
        FROM public.purchase_return_items i JOIN public.purchase_return_entries h ON h.entry_no = i.entry_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND (p_start IS NULL OR public.fn_entry_affects_stock(h.date::text))
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(i.batch_number)),
               -(COALESCE(i.quantity, i.qty, 0) + COALESCE(i.f_qty, 0))::BIGINT
        FROM public.sales_items i JOIN public.sales_invoices h ON h.entry_no = i.invoice_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND COALESCE(i.is_deleted, 0) = 0
          AND (p_start IS NULL OR public.fn_entry_affects_stock(h.date::text))
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(i.batch_number)), COALESCE(i.quantity, i.qty, 0)::BIGINT
        FROM public.sales_return_items i JOIN public.sales_return_invoices h ON h.entry_no = i.return_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND (p_start IS NULL OR public.fn_entry_affects_stock(h.date::text))
        UNION ALL
        SELECT TRIM(i.product_id), LOWER(TRIM(i.batch_number)), COALESCE(i.qty, 0)::BIGINT
        FROM public.stock_adjustment_items i JOIN public.stock_adjustments h ON h.entry_no = i.adjustment_no
        WHERE COALESCE(h.is_deleted, 0) = 0 AND (p_start IS NULL OR public.fn_entry_affects_stock(h.date::text))
        UNION ALL
        SELECT TRIM(w.product_id), LOWER(TRIM(w.batch_number)), -COALESCE(w.quantity, 0)::BIGINT
        FROM public.stock_write_offs w
        WHERE COALESCE(w.is_deleted, 0) = 0 AND (p_start IS NULL OR public.fn_entry_affects_stock(w.date::text))
    )
    SELECT pid, bk, SUM(q)::BIGINT FROM mv WHERE pid <> '' GROUP BY pid, bk;
$$;
-- NOTE: fn_entry_affects_stock reads the stored setting, so the compute function is used in two ways:
--   (a) after the setting is saved (apply), and (b) preview, which saves the setting inside a transaction
--       that is rolled back by raising at the end (see fn_stock_rebase_preview).

CREATE OR REPLACE FUNCTION public.fn_stock_rebase_preview(p_date TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE
    v_old TEXT; v_result JSONB;
BEGIN
    IF COALESCE(TRIM(p_date), '') <> '' THEN PERFORM TRIM(p_date)::DATE; END IF;
    SELECT value INTO v_old FROM public.app_settings WHERE key = 'stock_start_date';
    -- evaluate with the candidate date in place; the original value is put back before returning
    INSERT INTO public.app_settings (key, value, updated_at) VALUES ('stock_start_date', COALESCE(TRIM(p_date), ''), NOW())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
    WITH cmp AS (
        SELECT b.id, b.product_id, b.batch_number, b.current_quantity AS old_q,
               CASE WHEN b.id = (SELECT MIN(b2.id) FROM public.stock_batches b2
                                 WHERE TRIM(b2.product_id) = TRIM(b.product_id) AND LOWER(TRIM(b2.batch_number)) = LOWER(TRIM(b.batch_number)))
                    THEN COALESCE(c.qty, 0)::INT ELSE 0 END AS new_q
        FROM public.stock_batches b
        LEFT JOIN public.fn_stock_compute(NULLIF(TRIM(COALESCE(p_date, '')), '')::DATE) c
               ON c.product_id = TRIM(b.product_id) AND c.batch_key = LOWER(TRIM(b.batch_number))
    )
    SELECT jsonb_build_object(
        'success', true,
        'batches_total', (SELECT COUNT(*) FROM cmp),
        'batches_changed', (SELECT COUNT(*) FROM cmp WHERE old_q <> new_q),
        'units_now', (SELECT COALESCE(SUM(old_q), 0) FROM cmp),
        'units_after', (SELECT COALESCE(SUM(new_q), 0) FROM cmp),
        'negative_after', (SELECT COUNT(*) FROM cmp WHERE new_q < 0),
        'sample', COALESCE((SELECT jsonb_agg(x) FROM (
            SELECT jsonb_build_object('product_id', product_id, 'batch', batch_number, 'now', old_q, 'after', new_q) AS x
            FROM cmp WHERE old_q <> new_q ORDER BY ABS(old_q - new_q) DESC LIMIT 15) s), '[]'::jsonb)
    ) INTO v_result;
    INSERT INTO public.app_settings (key, value, updated_at) VALUES ('stock_start_date', COALESCE(v_old, ''), NOW())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
    RETURN v_result;
END $$;

CREATE OR REPLACE FUNCTION public.fn_apply_stock_start_date(p_date TEXT, p_by TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp' AS $$
DECLARE
    v_run TEXT := 'REBASE-' || to_char(NOW(), 'YYYYMMDDHH24MISS');
    v_changed INT; v_neg INT;
BEGIN
    IF COALESCE(TRIM(p_date), '') <> '' THEN PERFORM TRIM(p_date)::DATE; END IF;
    -- no entry may be saved while stock is being rebuilt
    LOCK TABLE public.stock_batches IN SHARE ROW EXCLUSIVE MODE;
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
    RETURN jsonb_build_object('success', true, 'run_id', v_run, 'batches_changed', v_changed,
                              'stock_start_date', NULLIF(TRIM(COALESCE(p_date, '')), ''));
END $$;
