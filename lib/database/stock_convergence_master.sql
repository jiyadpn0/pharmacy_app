-- =========================================================================
-- PHARMA PRO ERP - MULTI-TERMINAL STOCK CONVERGENCE & AUTHORITATIVE SERVER ENGINE
-- Migration Version: 2026_12_CONVERGENCE_V2
-- Safe & Non-Destructive: Preserves all existing pharmacy records, tables, and views.
-- Execute in Supabase Dashboard -> SQL Editor (Click 'Run').
-- =========================================================================

-- -------------------------------------------------------------------------
-- 1. EXTEND CORE TABLES WITH REQUIRED CONVERGENCE & COMPATIBILITY COLUMNS
-- -------------------------------------------------------------------------

-- stock_batches
ALTER TABLE IF EXISTS public.stock_batches ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.stock_batches ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.stock_batches ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';

-- sales_invoices
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS expecting_date TEXT;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS special_order_json TEXT;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS grand_total NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS total_amount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS sub_total NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS subtotal NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS discount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS discount_amount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS tax_amount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS net_amount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

-- sales_items
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS qty INTEGER DEFAULT 1;
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS total NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS packin INTEGER DEFAULT 1;
ALTER TABLE IF EXISTS public.sales_items ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

-- purchase_entries (includes grand_total fix for 42703)
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS sub_total NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS trade_discount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS discount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS other_charges NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS grand_total NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS total_amount NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

-- purchase_items
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS batch TEXT;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS expiry TEXT;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS qty INTEGER DEFAULT 1;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS loose_qty INTEGER DEFAULT 0;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS f_qty INTEGER DEFAULT 0;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS packin INTEGER DEFAULT 1;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS p_rate NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS l_cost NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS s_rate NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS total NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_items ADD COLUMN IF NOT EXISTS supplier TEXT;

-- sales_return_invoices & sales_return_items
ALTER TABLE IF EXISTS public.sales_return_invoices ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.sales_return_invoices ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.sales_return_invoices ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.sales_return_invoices ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

ALTER TABLE IF EXISTS public.sales_return_items ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.sales_return_items ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.sales_return_items ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.sales_return_items ADD COLUMN IF NOT EXISTS qty INTEGER DEFAULT 1;

-- purchase_return_entries & purchase_return_items
ALTER TABLE IF EXISTS public.purchase_return_entries ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.purchase_return_entries ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.purchase_return_entries ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.purchase_return_entries ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS product_id TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS batch TEXT;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS expiry TEXT;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS qty INTEGER DEFAULT 1;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS loose_qty INTEGER DEFAULT 0;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS f_qty INTEGER DEFAULT 0;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS packin INTEGER DEFAULT 1;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS p_rate NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS s_rate NUMERIC DEFAULT 0.0;
ALTER TABLE IF EXISTS public.purchase_return_items ADD COLUMN IF NOT EXISTS landing_cost NUMERIC DEFAULT 0.0;

-- stock_adjustments & stock_adjustment_items
ALTER TABLE IF EXISTS public.stock_adjustments ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.stock_adjustments ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.stock_adjustments ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.stock_adjustments ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

ALTER TABLE IF EXISTS public.stock_adjustment_items ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.stock_adjustment_items ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.stock_adjustment_items ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();

-- stock_write_offs
ALTER TABLE IF EXISTS public.stock_write_offs ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.stock_write_offs ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.stock_write_offs ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE IF EXISTS public.stock_write_offs ADD COLUMN IF NOT EXISTS is_deleted INTEGER DEFAULT 0;

-- -------------------------------------------------------------------------
-- 2. CREATE IDEMPOTENCY KEYS TABLE
-- -------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.idempotency_keys (
    idempotency_key TEXT PRIMARY KEY,
    branch_id TEXT NOT NULL DEFAULT 'MAIN_STORE',
    terminal_id TEXT NOT NULL DEFAULT 'POS-01',
    operation_type TEXT NOT NULL,
    reference_no TEXT NOT NULL,
    response_payload JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);
ALTER TABLE IF EXISTS public.idempotency_keys ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.idempotency_keys ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';

-- -------------------------------------------------------------------------
-- 3. AUDITABLE STOCK LEDGER TABLE
-- -------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stock_ledger (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    idempotency_key TEXT,
    operation_type TEXT NOT NULL,
    reference_no TEXT NOT NULL,
    product_id TEXT NOT NULL,
    batch_number TEXT NOT NULL,
    quantity_delta INT NOT NULL DEFAULT 0,
    qty_in INT DEFAULT 0,
    qty_out INT DEFAULT 0,
    closing_balance INT DEFAULT 0,
    purchase_rate NUMERIC DEFAULT 0.0,
    mrp NUMERIC DEFAULT 0.0,
    selling_rate NUMERIC DEFAULT 0.0,
    branch_id TEXT NOT NULL DEFAULT 'MAIN_STORE',
    terminal_id TEXT NOT NULL DEFAULT 'POS-01',
    user_id TEXT DEFAULT 'Admin',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);
ALTER TABLE IF EXISTS public.stock_ledger ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.stock_ledger ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.stock_ledger ADD COLUMN IF NOT EXISTS user_id TEXT DEFAULT 'Admin';
ALTER TABLE IF EXISTS public.stock_ledger ADD COLUMN IF NOT EXISTS idempotency_key TEXT;
ALTER TABLE IF EXISTS public.stock_ledger ADD COLUMN IF NOT EXISTS quantity_delta INT DEFAULT 0;

-- -------------------------------------------------------------------------
-- 4. ACTIVE COMPUTERS / TERMINAL IDENTITY VERIFICATION TABLE (FIXES 42P10)
-- -------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.active_computers (
    machine_id TEXT PRIMARY KEY,
    computer_name TEXT DEFAULT '',
    branch_id TEXT NOT NULL DEFAULT 'MAIN_STORE',
    terminal_id TEXT NOT NULL DEFAULT 'POS-01',
    ip_address TEXT DEFAULT '',
    app_version TEXT DEFAULT '',
    last_seen TIMESTAMPTZ DEFAULT NOW(),
    last_seen_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS computer_name TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS branch_id TEXT DEFAULT 'MAIN_STORE';
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS terminal_id TEXT DEFAULT 'POS-01';
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS ip_address TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS app_version TEXT DEFAULT '';
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS last_seen TIMESTAMPTZ DEFAULT NOW();
ALTER TABLE IF EXISTS public.active_computers ADD COLUMN IF NOT EXISTS last_seen_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();

DO $$
BEGIN
    BEGIN
        ALTER TABLE public.active_computers ALTER COLUMN computer_name DROP NOT NULL;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    BEGIN
        ALTER TABLE public.active_computers ALTER COLUMN computer_name SET DEFAULT '';
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    -- Ensure unique index on machine_id exists so on_conflict=machine_id never raises 42P10
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS idx_active_computers_machine_id_uniq ON public.active_computers(machine_id)';
    -- Ensure unique indexes on entry_no exist for ON CONFLICT (entry_no)
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS idx_sales_invoices_entry_no_uniq ON public.sales_invoices(entry_no)';
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_entries_entry_no_uniq ON public.purchase_entries(entry_no)';
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS idx_sales_return_entry_no_uniq ON public.sales_return_invoices(entry_no)';
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_return_entry_no_uniq ON public.purchase_return_entries(entry_no)';
    EXECUTE 'CREATE UNIQUE INDEX IF NOT EXISTS idx_stock_adjustments_entry_no_uniq ON public.stock_adjustments(entry_no)';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Unique index setup notice: %', SQLERRM;
END $$;

-- -------------------------------------------------------------------------
-- 5. SAFE INDEX & CONSTRAINT CREATION
-- -------------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.table_constraints
        WHERE constraint_name = 'chk_stock_non_negative' AND table_name = 'stock_batches'
    ) THEN
        BEGIN
            ALTER TABLE public.stock_batches ADD CONSTRAINT chk_stock_non_negative CHECK (current_quantity >= 0);
        EXCEPTION WHEN OTHERS THEN
            NULL;
        END;
    END IF;

    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_stock_batches_branch_prod_batch ON public.stock_batches(branch_id, product_id, batch_number)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_stock_batches_branch_updated ON public.stock_batches(branch_id, updated_at DESC)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_idemp_keys_lookup ON public.idempotency_keys(branch_id, operation_type, reference_no)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_idemp_keys_created ON public.idempotency_keys(created_at)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_stock_ledger_batch_hist ON public.stock_ledger(branch_id, product_id, batch_number, created_at DESC)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_stock_ledger_ref ON public.stock_ledger(branch_id, operation_type, reference_no)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_stock_ledger_idemp ON public.stock_ledger(branch_id, idempotency_key)';
    EXECUTE 'CREATE INDEX IF NOT EXISTS idx_active_computers_term ON public.active_computers(branch_id, terminal_id, last_seen_at DESC)';
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Index execution notice: %', SQLERRM;
END $$;

-- -------------------------------------------------------------------------
-- 5.5 CLEANLY DROP EXISTING OVERLOADS TO PREVENT PARAMETER DEFAULT CONFLICTS (42P13)
-- -------------------------------------------------------------------------
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN (
        SELECT p.proname, oidvectortypes(p.proargtypes) as argtypes
        FROM pg_proc p
        JOIN pg_namespace n ON p.pronamespace = n.oid
        WHERE n.nspname = 'public'
          AND p.proname IN (
              'fn_get_server_time',
              'fn_heartbeat_and_check_terminal',
              'fn_process_sale_atomic',
              'fn_process_purchase_atomic',
              'fn_process_sales_return_atomic',
              'fn_process_purchase_return_atomic',
              'fn_process_stock_adjustment_atomic',
              'fn_process_stock_write_off_atomic',
              'fn_void_sale_atomic',
              'fn_void_purchase_atomic',
              'fn_void_sales_return_atomic',
              'fn_void_purchase_return_atomic',
              'fn_void_stock_adjustment_atomic',
              'fn_void_stock_write_off_atomic',
              'fn_merge_products',
              'fn_reconcile_branch_stock_from_ledger'
          )
    ) LOOP
        EXECUTE 'DROP FUNCTION IF EXISTS public.' || quote_ident(r.proname) || '(' || r.argtypes || ') CASCADE';
    END LOOP;
END $$;

-- -------------------------------------------------------------------------
-- 6. SERVER TIME RPC: fn_get_server_time
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_get_server_time()
RETURNS JSONB
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT jsonb_build_object(
        'server_time_utc', to_char(NOW() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
        'epoch_ms', (EXTRACT(EPOCH FROM NOW()) * 1000)::BIGINT
    );
$$;

-- -------------------------------------------------------------------------
-- 7. ATOMIC RPC FUNCTION: fn_heartbeat_and_check_terminal
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_heartbeat_and_check_terminal(
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_machine_id TEXT,
    p_app_version TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_clean_machine TEXT;
    v_conflict_machine TEXT;
    v_conflict_seen TIMESTAMPTZ;
BEGIN
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := UPPER(TRIM(COALESCE(p_terminal_id, '')));
    v_clean_machine := TRIM(COALESCE(p_machine_id, ''));

    IF v_clean_branch = '' OR v_clean_term = '' OR v_clean_machine = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', 'Missing branch_id, terminal_id, or machine_id'
        );
    END IF;

    INSERT INTO public.active_computers (
        machine_id, computer_name, branch_id, terminal_id, app_version, last_seen, last_seen_at
    ) VALUES (
        v_clean_machine, v_clean_term, v_clean_branch, v_clean_term, p_app_version, NOW(), NOW()
    )
    ON CONFLICT (machine_id) DO UPDATE SET
        branch_id = EXCLUDED.branch_id,
        terminal_id = EXCLUDED.terminal_id,
        app_version = EXCLUDED.app_version,
        last_seen = NOW(),
        last_seen_at = NOW();

    SELECT machine_id, last_seen_at
    INTO v_conflict_machine, v_conflict_seen
    FROM public.active_computers
    WHERE branch_id = v_clean_branch
      AND UPPER(TRIM(terminal_id)) = v_clean_term
      AND machine_id <> v_clean_machine
      AND COALESCE(last_seen_at, last_seen) >= (NOW() - INTERVAL '5 minutes')
    ORDER BY COALESCE(last_seen_at, last_seen) DESC
    LIMIT 1;

    IF FOUND THEN
        RETURN jsonb_build_object(
            'success', true,
            'is_duplicate_terminal', true,
            'conflicting_machine_id', v_conflict_machine,
            'conflicting_last_seen', v_conflict_seen,
            'terminal_id', v_clean_term,
            'branch_id', v_clean_branch,
            'message', 'Duplicate Terminal ID detected: Machine ' || v_conflict_machine || ' is also active as terminal ' || v_clean_term
        );
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'is_duplicate_terminal', false,
        'terminal_id', v_clean_term,
        'branch_id', v_clean_branch
    );
END;
$$;

-- -------------------------------------------------------------------------
-- 8. ATOMIC RPC FUNCTION: fn_process_sale_atomic
--    Supports: Strict Save (anti-collision), Net-Delta Edit, Restore Deleted, Optimistic Locking
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_process_sale_atomic(
    p_invoice JSONB,
    p_items JSONB,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_entry_no TEXT;
    v_branch_id TEXT;
    v_terminal_id TEXT;
    v_user_id TEXT;
    v_fy TEXT;
    v_is_edit BOOLEAN;
    v_expected_updated_at TIMESTAMPTZ;
    v_existing_updated_at TIMESTAMPTZ;
    v_existing_is_deleted INT;
    v_existing_found BOOLEAN := false;
    v_cached_response JSONB;
    v_item JSONB;
    v_prod_id TEXT;
    v_batch_no TEXT;
    v_req_qty INT;
    v_f_qty INT;
    v_total_deduct INT;
    v_avail_qty INT;
    v_batch_rec RECORD;
    v_units_remaining INT;
    v_deduct_this_batch INT;
    v_closing_stock INT;
    v_response JSONB;
    v_old_item RECORD;
    v_reversal_qty INT;
    v_is_deleted INT;
    v_new_updated_at TIMESTAMPTZ;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_entry_no := TRIM(COALESCE(p_invoice->>'entry_no', p_invoice->>'invoice_no', ''));
    v_branch_id := TRIM(COALESCE(p_invoice->>'branch_id', 'MAIN_STORE'));
    v_terminal_id := TRIM(COALESCE(p_invoice->>'terminal_id', 'POS-01'));
    v_user_id := TRIM(COALESCE(p_invoice->>'done_by', p_invoice->>'agent', 'Cashier'));
    v_fy := TRIM(COALESCE(p_invoice->>'financial_year', ''));
    v_is_edit := COALESCE((p_invoice->>'is_edit')::BOOLEAN, false);
    v_is_deleted := COALESCE(NULLIF(p_invoice->>'is_deleted', '')::INT, 0);
    v_expected_updated_at := NULLIF(TRIM(COALESCE(p_invoice->>'expected_updated_at', '')), '')::TIMESTAMPTZ;

    IF v_branch_id = '' OR v_terminal_id = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INVALID_INPUT',
            'message', 'Missing required branch_id or terminal_id'
        );
    END IF;

    IF v_entry_no <> '' THEN
        SELECT updated_at, COALESCE(is_deleted, 0)
        INTO v_existing_updated_at, v_existing_is_deleted
        FROM public.sales_invoices
        WHERE entry_no = v_entry_no
        FOR UPDATE;
        v_existing_found := FOUND;
    END IF;

    IF v_is_edit THEN
        IF NOT v_existing_found THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'NOT_FOUND',
                'message', 'Cannot edit: Sales Invoice #' || v_entry_no || ' was not found on server.'
            );
        END IF;
        IF v_expected_updated_at IS NOT NULL AND v_existing_updated_at IS NOT NULL
           AND ABS(EXTRACT(EPOCH FROM (v_existing_updated_at - v_expected_updated_at))) > 0.5 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'CONFLICT_STALE_VERSION',
                'server_updated_at', v_existing_updated_at,
                'message', 'Sales Invoice #' || v_entry_no || ' was already modified or deleted by another PC. Please reload.'
            );
        END IF;
    ELSE
        IF v_entry_no = '' OR v_existing_found THEN
            v_entry_no := public.allocate_entry_sequence('sales_invoices', v_fy)::TEXT;
            v_existing_found := false;
        END IF;
    END IF;

    -- If direct void requested via save RPC, preserve original items and mark deleted
    IF v_is_deleted = 1 THEN
        IF v_existing_found AND v_existing_is_deleted = 0 THEN
            FOR v_old_item IN
                SELECT product_id, batch_number, COALESCE(quantity, qty, 0) AS q, COALESCE(f_qty, 0) AS fq
                FROM public.sales_items
                WHERE invoice_no = v_entry_no
            LOOP
                v_reversal_qty := v_old_item.q + v_old_item.fq;
                IF v_reversal_qty > 0 THEN
                    UPDATE public.stock_batches
                    SET current_quantity = current_quantity + v_reversal_qty,
                        updated_at = NOW()
                    WHERE branch_id = v_branch_id
                      AND product_id = v_old_item.product_id
                      AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_old_item.batch_number));

                    INSERT INTO public.stock_ledger (
                        idempotency_key, operation_type, reference_no, product_id, batch_number,
                        quantity_delta, qty_in, qty_out, closing_balance,
                        branch_id, terminal_id, user_id, created_at
                    ) VALUES (
                        COALESCE(p_idempotency_key, '') || '_VOID_REV',
                        'SALE_VOID_REVERSAL', v_entry_no, v_old_item.product_id, v_old_item.batch_number,
                        v_reversal_qty, v_reversal_qty, 0,
                        COALESCE((SELECT current_quantity FROM public.stock_batches WHERE branch_id = v_branch_id AND product_id = v_old_item.product_id AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_old_item.batch_number)) LIMIT 1), 0),
                        v_branch_id, v_terminal_id, v_user_id, NOW()
                    );
                END IF;
            END LOOP;
        END IF;

        UPDATE public.sales_invoices
        SET is_deleted = 1, updated_at = NOW()
        WHERE entry_no = v_entry_no
        RETURNING updated_at INTO v_new_updated_at;

        v_response := jsonb_build_object(
            'success', true,
            'entry_no', v_entry_no,
            'is_deleted', 1,
            'updated_at', v_new_updated_at,
            'message', 'Invoice voided and stock restored (items preserved).'
        );

        IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
            INSERT INTO public.idempotency_keys (
                idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
            ) VALUES (
                p_idempotency_key, v_branch_id, v_terminal_id, 'SALE_VOID', v_entry_no, v_response, NOW()
            )
            ON CONFLICT (idempotency_key) DO NOTHING;
        END IF;
        RETURN v_response;
    END IF;

    IF p_items IS NULL OR jsonb_array_length(p_items) = 0 THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'EMPTY_ITEMS',
            'message', 'Rejected: p_items array cannot be empty or null'
        );
    END IF;

    -- Edit Reversal: ONLY if previously active (is_deleted = 0).
    -- If editing a previously deleted entry (is_deleted = 1), stock was already restored at void time!
    IF v_is_edit AND v_existing_found AND v_existing_is_deleted = 0 THEN
        FOR v_old_item IN
            SELECT product_id, batch_number, COALESCE(quantity, qty, 0) AS q, COALESCE(f_qty, 0) AS fq
            FROM public.sales_items
            WHERE invoice_no = v_entry_no
        LOOP
            v_reversal_qty := v_old_item.q + v_old_item.fq;
            IF v_reversal_qty > 0 THEN
                UPDATE public.stock_batches
                SET current_quantity = current_quantity + v_reversal_qty,
                    updated_at = NOW()
                WHERE branch_id = v_branch_id
                  AND product_id = v_old_item.product_id
                  AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_old_item.batch_number));

                INSERT INTO public.stock_ledger (
                    idempotency_key, operation_type, reference_no, product_id, batch_number,
                    quantity_delta, qty_in, qty_out, closing_balance,
                    branch_id, terminal_id, user_id, created_at
                ) VALUES (
                    COALESCE(p_idempotency_key, '') || '_REV',
                    'SALE_EDIT_REVERSAL',
                    v_entry_no, v_old_item.product_id, v_old_item.batch_number,
                    v_reversal_qty, v_reversal_qty, 0,
                    COALESCE((SELECT current_quantity FROM public.stock_batches WHERE branch_id = v_branch_id AND product_id = v_old_item.product_id AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_old_item.batch_number)) LIMIT 1), 0),
                    v_branch_id, v_terminal_id, v_user_id, NOW()
                );
            END IF;
        END LOOP;
    END IF;

    -- Pre-flight Validation with FOR UPDATE Row Locks (if insufficient, transaction rolls back including reversal above)
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := TRIM(COALESCE(v_item->>'product_id', ''));
        v_batch_no := TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', ''));
        v_req_qty := COALESCE(NULLIF(v_item->>'quantity', '')::INT, NULLIF(v_item->>'qty', '')::INT, 1);
        v_f_qty := COALESCE(NULLIF(v_item->>'f_qty', '')::INT, 0);
        v_total_deduct := v_req_qty + v_f_qty;

        IF v_total_deduct > 0 THEN
            WITH locked_batches AS (
                SELECT current_quantity
                FROM public.stock_batches
                WHERE branch_id = v_branch_id
                  AND product_id = v_prod_id
                  AND LOWER(TRIM(batch_number)) = LOWER(v_batch_no)
                FOR UPDATE
            )
            SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty
            FROM locked_batches;

            IF v_avail_qty < v_total_deduct THEN
                RAISE EXCEPTION 'INSUFFICIENT_STOCK: Product % Batch % (Available: %, Required: %)', v_prod_id, v_batch_no, v_avail_qty, v_total_deduct;
            END IF;
        END IF;
    END LOOP;

    -- Apply Deductions & Record Stock Ledger Movements
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_prod_id := TRIM(COALESCE(v_item->>'product_id', ''));
        v_batch_no := TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', ''));
        v_req_qty := COALESCE(NULLIF(v_item->>'quantity', '')::INT, NULLIF(v_item->>'qty', '')::INT, 1);
        v_f_qty := COALESCE(NULLIF(v_item->>'f_qty', '')::INT, 0);
        v_total_deduct := v_req_qty + v_f_qty;
        v_units_remaining := v_total_deduct;

        FOR v_batch_rec IN
            SELECT id, current_quantity, purchase_rate, mrp, selling_rate
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_prod_id
              AND LOWER(TRIM(batch_number)) = LOWER(v_batch_no)
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN
                EXIT;
            END IF;

            v_deduct_this_batch := LEAST(v_units_remaining, v_batch_rec.current_quantity);

            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct_this_batch,
                updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                purchase_rate, mrp, selling_rate,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key,
                CASE WHEN v_existing_found AND v_existing_is_deleted = 1 THEN 'SALE_RESTORE_EDIT' ELSE 'SALE' END,
                v_entry_no, v_prod_id, v_batch_no,
                -v_deduct_this_batch, 0, v_deduct_this_batch, v_closing_stock,
                COALESCE(v_batch_rec.purchase_rate, 0.0), COALESCE(v_batch_rec.mrp, 0.0), COALESCE(v_batch_rec.selling_rate, 0.0),
                v_branch_id, v_terminal_id, v_user_id, NOW()
            );

            v_units_remaining := v_units_remaining - v_deduct_this_batch;
        END LOOP;
    END LOOP;

    -- Upsert Sales Invoice Header (Restores is_deleted = 0 when editing a deleted entry)
    INSERT INTO public.sales_invoices (
        entry_no, invoice_no, financial_year, date, customer_acc, customer_name, patient,
        customer_phone, mobile, doctor, doctor_reg_no, done_by, terminal_id,
        subtotal, sub_total, discount_amount, discount, discount_percent, additional_discount, other_charge,
        tax_amount, tax, round_off, net_amount, grand_total, total_amount, rcvd_amt,
        payment_mode, payment_remarks, is_deleted, is_paid, tax_type, agent,
        branch_id, updated_at
    ) VALUES (
        v_entry_no,
        COALESCE(p_invoice->>'invoice_no', v_entry_no),
        v_fy,
        COALESCE(p_invoice->>'date', NOW()::TEXT),
        COALESCE(p_invoice->>'customer_acc', p_invoice->>'payment_mode', 'Cash'),
        COALESCE(p_invoice->>'customer_name', p_invoice->>'patient', ''),
        COALESCE(p_invoice->>'patient', p_invoice->>'customer_name', ''),
        COALESCE(p_invoice->>'customer_phone', p_invoice->>'mobile', ''),
        COALESCE(p_invoice->>'mobile', p_invoice->>'customer_phone', ''),
        COALESCE(p_invoice->>'doctor', ''),
        COALESCE(p_invoice->>'doctor_reg_no', ''),
        v_user_id,
        v_terminal_id,
        COALESCE(NULLIF(p_invoice->>'subtotal', '')::NUMERIC, NULLIF(p_invoice->>'sub_total', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'sub_total', '')::NUMERIC, NULLIF(p_invoice->>'subtotal', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'discount_amount', '')::NUMERIC, NULLIF(p_invoice->>'discount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'discount', '')::NUMERIC, NULLIF(p_invoice->>'discount_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'discount_percent', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'additional_discount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'other_charge', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'tax_amount', '')::NUMERIC, NULLIF(p_invoice->>'tax', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'tax', '')::NUMERIC, NULLIF(p_invoice->>'tax_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'round_off', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'net_amount', '')::NUMERIC, NULLIF(p_invoice->>'grand_total', '')::NUMERIC, NULLIF(p_invoice->>'total_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'grand_total', '')::NUMERIC, NULLIF(p_invoice->>'net_amount', '')::NUMERIC, NULLIF(p_invoice->>'total_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'total_amount', '')::NUMERIC, NULLIF(p_invoice->>'grand_total', '')::NUMERIC, NULLIF(p_invoice->>'net_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_invoice->>'rcvd_amt', '')::NUMERIC, 0.0),
        COALESCE(p_invoice->>'payment_mode', p_invoice->>'customer_acc', 'CASH'),
        COALESCE(p_invoice->>'payment_remarks', ''),
        0,
        COALESCE(NULLIF(p_invoice->>'is_paid', '')::INT, 1),
        COALESCE(p_invoice->>'tax_type', 'Non Gst'),
        COALESCE(p_invoice->>'agent', 'Admin'),
        v_branch_id,
        NOW()
    )
    ON CONFLICT (entry_no) DO UPDATE SET
        invoice_no = EXCLUDED.invoice_no,
        date = EXCLUDED.date,
        customer_acc = EXCLUDED.customer_acc,
        customer_name = EXCLUDED.customer_name,
        patient = EXCLUDED.patient,
        customer_phone = EXCLUDED.customer_phone,
        mobile = EXCLUDED.mobile,
        doctor = EXCLUDED.doctor,
        doctor_reg_no = EXCLUDED.doctor_reg_no,
        done_by = EXCLUDED.done_by,
        terminal_id = EXCLUDED.terminal_id,
        subtotal = EXCLUDED.subtotal,
        sub_total = EXCLUDED.sub_total,
        discount_amount = EXCLUDED.discount_amount,
        discount = EXCLUDED.discount,
        discount_percent = EXCLUDED.discount_percent,
        additional_discount = EXCLUDED.additional_discount,
        other_charge = EXCLUDED.other_charge,
        tax_amount = EXCLUDED.tax_amount,
        tax = EXCLUDED.tax,
        round_off = EXCLUDED.round_off,
        net_amount = EXCLUDED.net_amount,
        grand_total = EXCLUDED.grand_total,
        total_amount = EXCLUDED.total_amount,
        rcvd_amt = EXCLUDED.rcvd_amt,
        payment_mode = EXCLUDED.payment_mode,
        payment_remarks = EXCLUDED.payment_remarks,
        is_deleted = 0,
        is_paid = EXCLUDED.is_paid,
        tax_type = EXCLUDED.tax_type,
        agent = EXCLUDED.agent,
        branch_id = EXCLUDED.branch_id,
        updated_at = NOW()
    RETURNING updated_at INTO v_new_updated_at;

    DELETE FROM public.sales_items WHERE invoice_no = v_entry_no;

    INSERT INTO public.sales_items (
        invoice_no, product_id, product_name, batch_number, expiry_date,
        quantity, qty, f_qty, packing, packin, mrp, purchase_rate, landing_cost,
        taxable_sp, unit_price, disc_percent, disc_amt, gst_percent, gst_amt,
        total, total_amount, profit, branch_id, terminal_id, is_deleted, updated_at
    )
    SELECT
        v_entry_no,
        COALESCE(item->>'product_id', ''),
        COALESCE(item->>'product_name', ''),
        COALESCE(item->>'batch_number', item->>'batch', ''),
        COALESCE(item->>'expiry_date', item->>'expiry', ''),
        COALESCE(NULLIF(item->>'quantity', '')::INT, NULLIF(item->>'qty', '')::INT, 1),
        COALESCE(NULLIF(item->>'qty', '')::INT, NULLIF(item->>'quantity', '')::INT, 1),
        COALESCE(NULLIF(item->>'f_qty', '')::INT, 0),
        COALESCE(NULLIF(item->>'packing', '')::INT, NULLIF(item->>'packin', '')::INT, 1),
        COALESCE(NULLIF(item->>'packin', '')::INT, NULLIF(item->>'packing', '')::INT, 1),
        COALESCE(NULLIF(item->>'mrp', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'purchase_rate', '')::NUMERIC, NULLIF(item->>'p_rate', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'landing_cost', '')::NUMERIC, NULLIF(item->>'l_cost', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'taxable_sp', '')::NUMERIC, NULLIF(item->>'unit_price', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'unit_price', '')::NUMERIC, NULLIF(item->>'s_rate', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'disc_percent', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'disc_amt', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'gst_percent', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'gst_amt', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'total', '')::NUMERIC, NULLIF(item->>'total_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'total_amount', '')::NUMERIC, NULLIF(item->>'total', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(item->>'profit', '')::NUMERIC, 0.0),
        v_branch_id,
        v_terminal_id,
        0,
        NOW()
    FROM jsonb_array_elements(p_items) AS item;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_entry_no,
        'branch_id', v_branch_id,
        'terminal_id', v_terminal_id,
        'updated_at', v_new_updated_at,
        'restored_from_deleted', (v_existing_found AND v_existing_is_deleted = 1),
        'idempotency_key', p_idempotency_key
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_branch_id, v_terminal_id, 'SALE', v_entry_no, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE 'INSUFFICIENT_STOCK:%' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INSUFFICIENT_STOCK',
            'message', SQLERRM
        );
    END IF;
    RAISE;
END;
$$;

-- -------------------------------------------------------------------------
-- 9. ATOMIC RPC FUNCTION: fn_process_purchase_atomic
--    Supports: Strict Save (anti-collision), Net-Delta Edit (NEVER doubles stock), Restore Deleted, Optimistic Lock
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_process_purchase_atomic(
    p_purchase JSONB,
    p_items JSONB,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_entry_no TEXT;
    v_branch_id TEXT;
    v_terminal_id TEXT;
    v_user_id TEXT;
    v_fy TEXT;
    v_cached_response JSONB;
    v_item JSONB;
    v_old_item RECORD;
    v_delta_rec RECORD;
    v_prod_id TEXT;
    v_batch_no TEXT;
    v_exp_date TEXT;
    v_qty INT;
    v_f_qty INT;
    v_packing INT;
    v_loose_qty INT;
    v_total_units INT;
    v_batch_key TEXT;
    v_p_rate NUMERIC;
    v_l_cost NUMERIC;
    v_mrp NUMERIC;
    v_s_rate NUMERIC;
    v_gst_pct NUMERIC;
    v_supplier TEXT;
    v_closing_stock INT;
    v_avail_qty INT;
    v_units_remaining INT;
    v_deduct_qty INT;
    v_batch_rec RECORD;
    v_existing_batch_id TEXT;
    v_response JSONB;
    v_is_edit BOOLEAN;
    v_expected_updated_at TIMESTAMPTZ;
    v_existing_updated_at TIMESTAMPTZ;
    v_existing_is_deleted INT;
    v_existing_found BOOLEAN := false;
    v_new_updated_at TIMESTAMPTZ;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_entry_no := TRIM(COALESCE(p_purchase->>'entry_no', ''));
    v_branch_id := TRIM(COALESCE(p_purchase->>'branch_id', 'MAIN_STORE'));
    v_terminal_id := TRIM(COALESCE(p_purchase->>'terminal_id', 'POS-01'));
    v_user_id := TRIM(COALESCE(p_purchase->>'done_by', 'Admin'));
    v_fy := TRIM(COALESCE(p_purchase->>'financial_year', ''));
    v_is_edit := COALESCE((p_purchase->>'is_edit')::BOOLEAN, false);
    v_expected_updated_at := NULLIF(TRIM(COALESCE(p_purchase->>'expected_updated_at', '')), '')::TIMESTAMPTZ;

    IF v_branch_id = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INVALID_INPUT',
            'message', 'Missing required branch_id'
        );
    END IF;

    IF v_entry_no <> '' THEN
        SELECT updated_at, COALESCE(is_deleted, 0)
        INTO v_existing_updated_at, v_existing_is_deleted
        FROM public.purchase_entries
        WHERE entry_no = v_entry_no
        FOR UPDATE;
        v_existing_found := FOUND;
    END IF;

    IF v_is_edit THEN
        IF NOT v_existing_found THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'NOT_FOUND',
                'message', 'Cannot edit: Purchase Entry #' || v_entry_no || ' was not found on server.'
            );
        END IF;
        IF v_expected_updated_at IS NOT NULL AND v_existing_updated_at IS NOT NULL
           AND ABS(EXTRACT(EPOCH FROM (v_existing_updated_at - v_expected_updated_at))) > 0.5 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'CONFLICT_STALE_VERSION',
                'server_updated_at', v_existing_updated_at,
                'message', 'Purchase Entry #' || v_entry_no || ' was already modified or deleted by another PC. Please reload.'
            );
        END IF;
    ELSE
        IF v_entry_no = '' OR v_existing_found THEN
            v_entry_no := public.allocate_entry_sequence('purchase_entries', v_fy)::TEXT;
            v_existing_found := false;
        END IF;
    END IF;

    -- Build Net-Delta Table (old items only subtracted when editing an active entry)
    CREATE TEMP TABLE IF NOT EXISTS _pur_net_delta (
        product_id TEXT,
        batch_norm TEXT,
        delta INT
    ) ON COMMIT DROP;
    TRUNCATE _pur_net_delta;

    IF v_is_edit AND v_existing_found AND v_existing_is_deleted = 0 THEN
        FOR v_old_item IN
            SELECT
                TRIM(COALESCE(product_id, '')) AS prod_id,
                LOWER(TRIM(COALESCE(batch, batch_number, ''))) AS b_norm,
                (COALESCE(qty, quantity, 0) * COALESCE(NULLIF(packin, 0), NULLIF(packing, 0), 1))
                + COALESCE(loose_qty, 0)
                + (COALESCE(f_qty, 0) * COALESCE(NULLIF(packin, 0), NULLIF(packing, 0), 1)) AS old_units
            FROM public.purchase_items
            WHERE entry_no = v_entry_no
        LOOP
            IF v_old_item.old_units > 0 THEN
                INSERT INTO _pur_net_delta (product_id, batch_norm, delta)
                VALUES (v_old_item.prod_id, v_old_item.b_norm, -v_old_item.old_units);
            END IF;
        END LOOP;
    END IF;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', v_item->>'id', ''));
            v_batch_no := LOWER(TRIM(COALESCE(v_item->>'batch', v_item->>'batch_number', '')));
            v_qty := COALESCE(NULLIF(v_item->>'qty', '')::INT, NULLIF(v_item->>'quantity', '')::INT, 0);
            v_f_qty := COALESCE(NULLIF(v_item->>'f_qty', '')::INT, 0);
            v_packing := COALESCE(NULLIF(v_item->>'packin', '')::INT, NULLIF(v_item->>'packing', '')::INT, 1);
            IF v_packing <= 0 THEN v_packing := 1; END IF;
            v_loose_qty := COALESCE(NULLIF(v_item->>'loose_qty', '')::INT, 0);
            v_total_units := (v_qty * v_packing) + v_loose_qty + (v_f_qty * v_packing);

            IF v_total_units > 0 THEN
                INSERT INTO _pur_net_delta (product_id, batch_norm, delta)
                VALUES (v_prod_id, v_batch_no, v_total_units);
            END IF;
        END LOOP;
    END IF;

    -- Pre-flight Check: Verify net negative deltas don't drop stock below 0 (already sold)
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _pur_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) < 0
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty + v_delta_rec.net_delta < 0 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'STOCK_ALREADY_CONSUMED',
                'product_id', v_delta_rec.product_id,
                'batch_number', v_delta_rec.batch_norm,
                'available_stock', v_avail_qty,
                'required_deduct', ABS(v_delta_rec.net_delta),
                'message', 'Cannot reduce/remove product ' || v_delta_rec.product_id || ' batch ' || v_delta_rec.batch_norm || ' because units were already sold or consumed. (Available: ' || v_avail_qty || ', Reduction needed: ' || ABS(v_delta_rec.net_delta) || ')'
            );
        END IF;
    END LOOP;

    -- Apply Net Deductions FIRST (safe because pre-flight checked availability)
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _pur_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) < 0
    LOOP
        v_units_remaining := ABS(v_delta_rec.net_delta);
        FOR v_batch_rec IN
            SELECT id, current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN EXIT; END IF;
            v_deduct_qty := LEAST(v_units_remaining, v_batch_rec.current_quantity);
            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct_qty,
                updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                COALESCE(p_idempotency_key, '') || '_NET_OUT',
                'PURCHASE_EDIT_NET', v_entry_no, v_delta_rec.product_id, v_delta_rec.batch_norm,
                -v_deduct_qty, 0, v_deduct_qty, v_closing_stock,
                v_branch_id, v_terminal_id, v_user_id, NOW()
            );

            v_units_remaining := v_units_remaining - v_deduct_qty;
        END LOOP;
    END LOOP;

    -- Upsert Purchase Entry Header (Restores is_deleted = 0 if editing a deleted entry)
    INSERT INTO public.purchase_entries (
        entry_no, date, supplier_name, sup_inv_no, sup_inv_date, done_by,
        subtotal, sub_total, trade_discount, discount_amount, discount,
        other_charge, other_charges, round_off,
        net_amount, inv_total, grand_total, total_amount, paid_amount, payment_status, days,
        remarks, financial_year, is_deleted, tax_type, branch_id, terminal_id, updated_at
    ) VALUES (
        v_entry_no,
        COALESCE(p_purchase->>'date', NOW()::TEXT),
        COALESCE(p_purchase->>'supplier_name', ''),
        COALESCE(p_purchase->>'sup_inv_no', ''),
        COALESCE(p_purchase->>'sup_inv_date', NOW()::TEXT),
        v_user_id,
        COALESCE(NULLIF(p_purchase->>'sub_total', '')::NUMERIC, NULLIF(p_purchase->>'subtotal', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'sub_total', '')::NUMERIC, NULLIF(p_purchase->>'subtotal', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'trade_discount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'discount', '')::NUMERIC, NULLIF(p_purchase->>'discount_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'discount', '')::NUMERIC, NULLIF(p_purchase->>'discount_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'other_charges', '')::NUMERIC, NULLIF(p_purchase->>'other_charge', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'other_charges', '')::NUMERIC, NULLIF(p_purchase->>'other_charge', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'round_off', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'grand_total', '')::NUMERIC, NULLIF(p_purchase->>'total_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'inv_total', '')::NUMERIC, NULLIF(p_purchase->>'grand_total', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'grand_total', '')::NUMERIC, NULLIF(p_purchase->>'total_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'total_amount', '')::NUMERIC, NULLIF(p_purchase->>'grand_total', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'paid_amount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_purchase->>'payment_status', '')::INT, 0),
        COALESCE(NULLIF(p_purchase->>'days', '')::INT, 0),
        COALESCE(p_purchase->>'remarks', ''),
        v_fy,
        0,
        COALESCE(p_purchase->>'tax_type', 'Gst'),
        v_branch_id,
        v_terminal_id,
        NOW()
    )
    ON CONFLICT (entry_no) DO UPDATE SET
        date = EXCLUDED.date,
        supplier_name = EXCLUDED.supplier_name,
        sup_inv_no = EXCLUDED.sup_inv_no,
        sup_inv_date = EXCLUDED.sup_inv_date,
        done_by = EXCLUDED.done_by,
        subtotal = EXCLUDED.subtotal,
        sub_total = EXCLUDED.sub_total,
        trade_discount = EXCLUDED.trade_discount,
        discount_amount = EXCLUDED.discount_amount,
        discount = EXCLUDED.discount,
        other_charge = EXCLUDED.other_charge,
        other_charges = EXCLUDED.other_charges,
        round_off = EXCLUDED.round_off,
        net_amount = EXCLUDED.net_amount,
        inv_total = EXCLUDED.inv_total,
        grand_total = EXCLUDED.grand_total,
        total_amount = EXCLUDED.total_amount,
        days = EXCLUDED.days,
        remarks = EXCLUDED.remarks,
        is_deleted = 0,
        tax_type = EXCLUDED.tax_type,
        branch_id = EXCLUDED.branch_id,
        terminal_id = EXCLUDED.terminal_id,
        updated_at = NOW()
    RETURNING updated_at INTO v_new_updated_at;

    DELETE FROM public.purchase_items WHERE entry_no = v_entry_no;

    -- Insert new purchase_items & update batch metadata; apply net positive deltas once per batch
    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', v_item->>'id', ''));
            v_batch_no := TRIM(COALESCE(v_item->>'batch', v_item->>'batch_number', ''));
            v_exp_date := TRIM(COALESCE(v_item->>'expiry', v_item->>'expiry_date', ''));
            v_qty := COALESCE(NULLIF(v_item->>'qty', '')::INT, NULLIF(v_item->>'quantity', '')::INT, 1);
            v_f_qty := COALESCE(NULLIF(v_item->>'f_qty', '')::INT, 0);
            v_packing := COALESCE(NULLIF(v_item->>'packin', '')::INT, NULLIF(v_item->>'packing', '')::INT, 1);
            IF v_packing <= 0 THEN v_packing := 1; END IF;
            v_loose_qty := COALESCE(NULLIF(v_item->>'loose_qty', '')::INT, 0);
            v_p_rate := COALESCE(NULLIF(v_item->>'p_rate', '')::NUMERIC, NULLIF(v_item->>'purchase_rate', '')::NUMERIC, 0.0);
            v_l_cost := COALESCE(NULLIF(v_item->>'l_cost', '')::NUMERIC, NULLIF(v_item->>'landing_cost', '')::NUMERIC, v_p_rate);
            v_mrp := COALESCE(NULLIF(v_item->>'mrp', '')::NUMERIC, 0.0);
            v_s_rate := COALESCE(NULLIF(v_item->>'s_rate', '')::NUMERIC, NULLIF(v_item->>'selling_rate', '')::NUMERIC, v_mrp);
            v_gst_pct := COALESCE(NULLIF(v_item->>'gst_percent', '')::NUMERIC, 12.0);
            v_supplier := TRIM(COALESCE(v_item->>'supplier', p_purchase->>'supplier_name', ''));

            INSERT INTO public.purchase_items (
                entry_no, product_id, product_name, batch, batch_number, expiry, expiry_date,
                qty, quantity, loose_qty, f_qty, packin, packing, mrp, p_rate, unit_price, l_cost, landing_cost,
                s_rate, selling_rate, gst_percent, total, total_amount, supplier, hsn_code, rack, branch_id, terminal_id, created_at, updated_at
            ) VALUES (
                v_entry_no, v_prod_id, COALESCE(v_item->>'product_name', ''), v_batch_no, v_batch_no, v_exp_date, v_exp_date,
                v_qty, v_qty, v_loose_qty, v_f_qty, v_packing, v_packing, v_mrp, v_p_rate, v_p_rate, v_l_cost, v_l_cost,
                v_s_rate, v_s_rate, v_gst_pct,
                COALESCE(NULLIF(v_item->>'total', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'total', '')::NUMERIC, 0.0),
                v_supplier,
                COALESCE(v_item->>'hsn_code', v_item->>'hsn', ''),
                COALESCE(v_item->>'rack', ''),
                v_branch_id, v_terminal_id, NOW(), NOW()
            );

            -- Update metadata (rates/expiry) on existing batch if present
            SELECT id INTO v_existing_batch_id
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_prod_id
              AND LOWER(TRIM(batch_number)) = LOWER(v_batch_no)
            LIMIT 1;

            IF v_existing_batch_id IS NOT NULL THEN
                UPDATE public.stock_batches
                SET expiry_date = CASE WHEN v_exp_date <> '' THEN v_exp_date ELSE expiry_date END,
                    purchase_rate = v_p_rate,
                    landing_cost = v_l_cost,
                    mrp = v_mrp,
                    selling_rate = v_s_rate,
                    gst_percent = v_gst_pct,
                    supplier_name = v_supplier,
                    packing = v_packing,
                    updated_at = NOW()
                WHERE id = v_existing_batch_id;
            END IF;
        END LOOP;
    END IF;

    -- Apply Net Positive Additions (once per unique product_id + batch_norm)
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _pur_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) > 0
    LOOP
        SELECT COALESCE(v_item->>'expiry', v_item->>'expiry_date', ''),
               TRIM(COALESCE(v_item->>'batch', v_item->>'batch_number', v_delta_rec.batch_norm)),
               COALESCE(NULLIF(v_item->>'p_rate', '')::NUMERIC, NULLIF(v_item->>'purchase_rate', '')::NUMERIC, 0.0),
               COALESCE(NULLIF(v_item->>'l_cost', '')::NUMERIC, NULLIF(v_item->>'landing_cost', '')::NUMERIC, 0.0),
               COALESCE(NULLIF(v_item->>'mrp', '')::NUMERIC, 0.0),
               COALESCE(NULLIF(v_item->>'s_rate', '')::NUMERIC, NULLIF(v_item->>'selling_rate', '')::NUMERIC, 0.0),
               COALESCE(NULLIF(v_item->>'gst_percent', '')::NUMERIC, 12.0),
               COALESCE(NULLIF(v_item->>'packin', '')::INT, NULLIF(v_item->>'packing', '')::INT, 1),
               TRIM(COALESCE(v_item->>'supplier', p_purchase->>'supplier_name', ''))
        INTO v_exp_date, v_batch_no, v_p_rate, v_l_cost, v_mrp, v_s_rate, v_gst_pct, v_packing, v_supplier
        FROM jsonb_array_elements(p_items) AS v_item
        WHERE TRIM(COALESCE(v_item->>'product_id', v_item->>'id', '')) = v_delta_rec.product_id
          AND LOWER(TRIM(COALESCE(v_item->>'batch', v_item->>'batch_number', ''))) = v_delta_rec.batch_norm
        LIMIT 1;

        SELECT id INTO v_existing_batch_id
        FROM public.stock_batches
        WHERE branch_id = v_branch_id
          AND product_id = v_delta_rec.product_id
          AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
        LIMIT 1
        FOR UPDATE;

        IF v_existing_batch_id IS NOT NULL THEN
            UPDATE public.stock_batches
            SET current_quantity = current_quantity + v_delta_rec.net_delta,
                updated_at = NOW()
            WHERE id = v_existing_batch_id
            RETURNING current_quantity INTO v_closing_stock;
        ELSE
            v_batch_key := regexp_replace(v_branch_id || '_' || v_delta_rec.product_id || '_' || v_batch_no || '_' || v_exp_date, '[^a-zA-Z0-9_-]', '_', 'g');
            INSERT INTO public.stock_batches (
                id, product_id, batch_number, expiry_date,
                purchase_rate, landing_cost, mrp, selling_rate,
                current_quantity, gst_percent, supplier_name, packing, is_active,
                branch_id, terminal_id, updated_at
            ) VALUES (
                v_batch_key, v_delta_rec.product_id, v_batch_no, v_exp_date,
                v_p_rate, v_l_cost, v_mrp, v_s_rate,
                v_delta_rec.net_delta, v_gst_pct, v_supplier, GREATEST(v_packing, 1), 1,
                v_branch_id, v_terminal_id, NOW()
            )
            ON CONFLICT (id) DO UPDATE SET
                current_quantity = stock_batches.current_quantity + EXCLUDED.current_quantity,
                updated_at = NOW()
            RETURNING current_quantity INTO v_closing_stock;
        END IF;

        INSERT INTO public.stock_ledger (
            idempotency_key, operation_type, reference_no, product_id, batch_number,
            quantity_delta, qty_in, qty_out, closing_balance,
            purchase_rate, mrp, selling_rate,
            branch_id, terminal_id, user_id, created_at
        ) VALUES (
            p_idempotency_key,
            CASE WHEN v_existing_found AND v_existing_is_deleted = 1 THEN 'PURCHASE_RESTORE_EDIT'
                 WHEN v_is_edit THEN 'PURCHASE_EDIT_NET'
                 ELSE 'PURCHASE' END,
            v_entry_no, v_delta_rec.product_id, v_batch_no,
            v_delta_rec.net_delta, v_delta_rec.net_delta, 0, v_closing_stock,
            v_p_rate, v_mrp, v_s_rate,
            v_branch_id, v_terminal_id, v_user_id, NOW()
        );
    END LOOP;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_entry_no,
        'branch_id', v_branch_id,
        'terminal_id', v_terminal_id,
        'updated_at', v_new_updated_at,
        'restored_from_deleted', (v_existing_found AND v_existing_is_deleted = 1),
        'idempotency_key', p_idempotency_key
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_branch_id, v_terminal_id, 'PURCHASE', v_entry_no, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- -------------------------------------------------------------------------
-- 10. ATOMIC RPC FUNCTION: fn_process_sales_return_atomic
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_process_sales_return_atomic(
    p_return JSONB,
    p_items JSONB,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_entry_no TEXT;
    v_branch_id TEXT;
    v_terminal_id TEXT;
    v_user_id TEXT;
    v_fy TEXT;
    v_is_edit BOOLEAN;
    v_expected_updated_at TIMESTAMPTZ;
    v_existing_updated_at TIMESTAMPTZ;
    v_existing_is_deleted INT;
    v_existing_found BOOLEAN := false;
    v_cached_response JSONB;
    v_item JSONB;
    v_old_item RECORD;
    v_delta_rec RECORD;
    v_prod_id TEXT;
    v_batch_no TEXT;
    v_exp_date TEXT;
    v_qty INT;
    v_avail_qty INT;
    v_units_remaining INT;
    v_deduct_qty INT;
    v_batch_rec RECORD;
    v_existing_batch_id TEXT;
    v_batch_key TEXT;
    v_closing_stock INT;
    v_response JSONB;
    v_new_updated_at TIMESTAMPTZ;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_entry_no := TRIM(COALESCE(p_return->>'entry_no', ''));
    v_branch_id := TRIM(COALESCE(p_return->>'branch_id', 'MAIN_STORE'));
    v_terminal_id := TRIM(COALESCE(p_return->>'terminal_id', 'POS-01'));
    v_user_id := TRIM(COALESCE(p_return->>'done_by', 'Cashier'));
    v_fy := TRIM(COALESCE(p_return->>'financial_year', ''));
    v_is_edit := COALESCE((p_return->>'is_edit')::BOOLEAN, false);
    v_expected_updated_at := NULLIF(TRIM(COALESCE(p_return->>'expected_updated_at', '')), '')::TIMESTAMPTZ;

    IF v_branch_id = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INVALID_INPUT',
            'message', 'Missing branch_id'
        );
    END IF;

    IF v_entry_no <> '' THEN
        SELECT updated_at, COALESCE(is_deleted, 0)
        INTO v_existing_updated_at, v_existing_is_deleted
        FROM public.sales_return_invoices
        WHERE entry_no = v_entry_no
        FOR UPDATE;
        v_existing_found := FOUND;
    END IF;

    IF v_is_edit THEN
        IF NOT v_existing_found THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'NOT_FOUND',
                'message', 'Cannot edit: Sales Return #' || v_entry_no || ' was not found on server.'
            );
        END IF;
        IF v_expected_updated_at IS NOT NULL AND v_existing_updated_at IS NOT NULL
           AND ABS(EXTRACT(EPOCH FROM (v_existing_updated_at - v_expected_updated_at))) > 0.5 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'CONFLICT_STALE_VERSION',
                'server_updated_at', v_existing_updated_at,
                'message', 'Sales Return #' || v_entry_no || ' was already modified or deleted by another PC. Please reload.'
            );
        END IF;
    ELSE
        IF v_entry_no = '' OR v_existing_found THEN
            v_entry_no := public.allocate_entry_sequence('sales_return_invoices', v_fy)::TEXT;
            v_existing_found := false;
        END IF;
    END IF;

    CREATE TEMP TABLE IF NOT EXISTS _sr_net_delta (
        product_id TEXT,
        batch_norm TEXT,
        delta INT
    ) ON COMMIT DROP;
    TRUNCATE _sr_net_delta;

    IF v_is_edit AND v_existing_found AND v_existing_is_deleted = 0 THEN
        FOR v_old_item IN
            SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
                   LOWER(TRIM(COALESCE(batch_number, ''))) AS b_norm,
                   COALESCE(quantity, qty, 0) AS old_qty
            FROM public.sales_return_items
            WHERE return_no = v_entry_no
        LOOP
            IF v_old_item.old_qty > 0 THEN
                INSERT INTO _sr_net_delta (product_id, batch_norm, delta)
                VALUES (v_old_item.prod_id, v_old_item.b_norm, -v_old_item.old_qty);
            END IF;
        END LOOP;
    END IF;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', ''));
            v_batch_no := LOWER(TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', '')));
            v_qty := COALESCE(NULLIF(v_item->>'quantity', '')::INT, NULLIF(v_item->>'qty', '')::INT, 0);
            IF v_qty > 0 THEN
                INSERT INTO _sr_net_delta (product_id, batch_norm, delta)
                VALUES (v_prod_id, v_batch_no, v_qty);
            END IF;
        END LOOP;
    END IF;

    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _sr_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) < 0
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty + v_delta_rec.net_delta < 0 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'STOCK_ALREADY_CONSUMED',
                'product_id', v_delta_rec.product_id,
                'batch_number', v_delta_rec.batch_norm,
                'available_stock', v_avail_qty,
                'required_deduct', ABS(v_delta_rec.net_delta),
                'message', 'Cannot reduce sales return for product ' || v_delta_rec.product_id || ' batch ' || v_delta_rec.batch_norm || ': returned stock was already sold.'
            );
        END IF;
    END LOOP;

    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _sr_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) < 0
    LOOP
        v_units_remaining := ABS(v_delta_rec.net_delta);
        FOR v_batch_rec IN
            SELECT id, current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN EXIT; END IF;
            v_deduct_qty := LEAST(v_units_remaining, v_batch_rec.current_quantity);
            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct_qty,
                updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                COALESCE(p_idempotency_key, '') || '_NET_OUT',
                'SALES_RETURN_EDIT_NET', v_entry_no, v_delta_rec.product_id, v_delta_rec.batch_norm,
                -v_deduct_qty, 0, v_deduct_qty, v_closing_stock,
                v_branch_id, v_terminal_id, v_user_id, NOW()
            );

            v_units_remaining := v_units_remaining - v_deduct_qty;
        END LOOP;
    END LOOP;

    INSERT INTO public.sales_return_invoices (
        entry_no, date, customer_acc, patient, doctor, original_invoice_no,
        sub_total, discount, tax, round_off, grand_total, narration, gst_mode,
        is_deleted, financial_year, branch_id, terminal_id, updated_at
    ) VALUES (
        v_entry_no,
        COALESCE(p_return->>'date', NOW()::TEXT),
        COALESCE(p_return->>'customer_acc', 'Cash'),
        COALESCE(p_return->>'patient', ''),
        COALESCE(p_return->>'doctor', ''),
        COALESCE(p_return->>'original_invoice_no', ''),
        COALESCE(NULLIF(p_return->>'sub_total', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_return->>'discount', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_return->>'tax', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_return->>'round_off', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_return->>'grand_total', '')::NUMERIC, 0.0),
        COALESCE(p_return->>'narration', ''),
        COALESCE(NULLIF(p_return->>'gst_mode', '')::INT, 1),
        0,
        v_fy,
        v_branch_id,
        v_terminal_id,
        NOW()
    )
    ON CONFLICT (entry_no) DO UPDATE SET
        date = EXCLUDED.date,
        customer_acc = EXCLUDED.customer_acc,
        patient = EXCLUDED.patient,
        doctor = EXCLUDED.doctor,
        original_invoice_no = EXCLUDED.original_invoice_no,
        sub_total = EXCLUDED.sub_total,
        discount = EXCLUDED.discount,
        tax = EXCLUDED.tax,
        round_off = EXCLUDED.round_off,
        grand_total = EXCLUDED.grand_total,
        narration = EXCLUDED.narration,
        gst_mode = EXCLUDED.gst_mode,
        is_deleted = 0,
        branch_id = EXCLUDED.branch_id,
        terminal_id = EXCLUDED.terminal_id,
        updated_at = NOW()
    RETURNING updated_at INTO v_new_updated_at;

    DELETE FROM public.sales_return_items WHERE return_no = v_entry_no;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', ''));
            v_batch_no := TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', ''));
            v_exp_date := TRIM(COALESCE(v_item->>'expiry_date', v_item->>'expiry', ''));
            v_qty := COALESCE(NULLIF(v_item->>'quantity', '')::INT, NULLIF(v_item->>'qty', '')::INT, 1);

            INSERT INTO public.sales_return_items (
                return_no, product_id, product_name, batch_number, expiry_date,
                quantity, qty, packing, mrp, sale_rate, disc_percent, disc_amt, gst_percent,
                total, branch_id, terminal_id, created_at, updated_at
            ) VALUES (
                v_entry_no, v_prod_id, COALESCE(v_item->>'product_name', ''), v_batch_no, v_exp_date,
                v_qty, v_qty,
                COALESCE(NULLIF(v_item->>'packing', '')::INT, NULLIF(v_item->>'packin', '')::INT, 1),
                COALESCE(NULLIF(v_item->>'mrp', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'sale_rate', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'disc_percent', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'disc_amt', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'gst_percent', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'total', '')::NUMERIC, 0.0),
                v_branch_id, v_terminal_id, NOW(), NOW()
            );
        END LOOP;
    END IF;

    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _sr_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) > 0
    LOOP
        SELECT TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', v_delta_rec.batch_norm)),
               TRIM(COALESCE(v_item->>'expiry_date', v_item->>'expiry', ''))
        INTO v_batch_no, v_exp_date
        FROM jsonb_array_elements(p_items) AS v_item
        WHERE TRIM(COALESCE(v_item->>'product_id', '')) = v_delta_rec.product_id
          AND LOWER(TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', ''))) = v_delta_rec.batch_norm
        LIMIT 1;

        SELECT id INTO v_existing_batch_id
        FROM public.stock_batches
        WHERE branch_id = v_branch_id
          AND product_id = v_delta_rec.product_id
          AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
        LIMIT 1
        FOR UPDATE;

        IF v_existing_batch_id IS NOT NULL THEN
            UPDATE public.stock_batches
            SET current_quantity = current_quantity + v_delta_rec.net_delta,
                updated_at = NOW()
            WHERE id = v_existing_batch_id
            RETURNING current_quantity INTO v_closing_stock;
        ELSE
            v_batch_key := regexp_replace(v_branch_id || '_' || v_delta_rec.product_id || '_' || v_batch_no || '_' || v_exp_date, '[^a-zA-Z0-9_-]', '_', 'g');
            INSERT INTO public.stock_batches (
                id, product_id, batch_number, expiry_date, current_quantity, branch_id, terminal_id, updated_at
            ) VALUES (
                v_batch_key, v_delta_rec.product_id, v_batch_no, v_exp_date, v_delta_rec.net_delta, v_branch_id, v_terminal_id, NOW()
            )
            ON CONFLICT (id) DO UPDATE SET
                current_quantity = stock_batches.current_quantity + EXCLUDED.current_quantity,
                updated_at = NOW()
            RETURNING current_quantity INTO v_closing_stock;
        END IF;

        INSERT INTO public.stock_ledger (
            idempotency_key, operation_type, reference_no, product_id, batch_number,
            quantity_delta, qty_in, qty_out, closing_balance,
            branch_id, terminal_id, user_id, created_at
        ) VALUES (
            p_idempotency_key,
            CASE WHEN v_existing_found AND v_existing_is_deleted = 1 THEN 'SALES_RETURN_RESTORE_EDIT'
                 WHEN v_is_edit THEN 'SALES_RETURN_EDIT_NET'
                 ELSE 'SALES_RETURN' END,
            v_entry_no, v_delta_rec.product_id, v_batch_no,
            v_delta_rec.net_delta, v_delta_rec.net_delta, 0, v_closing_stock,
            v_branch_id, v_terminal_id, v_user_id, NOW()
        );
    END LOOP;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_entry_no,
        'branch_id', v_branch_id,
        'terminal_id', v_terminal_id,
        'updated_at', v_new_updated_at,
        'restored_from_deleted', (v_existing_found AND v_existing_is_deleted = 1),
        'idempotency_key', p_idempotency_key
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_branch_id, v_terminal_id, 'SALES_RETURN', v_entry_no, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- -------------------------------------------------------------------------
-- 11. ATOMIC RPC FUNCTION: fn_process_purchase_return_atomic
--     Fixes exact packin/f_qty/loose_qty units & applies true net-delta stock updates
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_process_purchase_return_atomic(
    p_return JSONB,
    p_items JSONB,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_entry_no TEXT;
    v_branch_id TEXT;
    v_terminal_id TEXT;
    v_user_id TEXT;
    v_fy TEXT;
    v_is_edit BOOLEAN;
    v_expected_updated_at TIMESTAMPTZ;
    v_existing_updated_at TIMESTAMPTZ;
    v_existing_is_deleted INT;
    v_existing_found BOOLEAN := false;
    v_cached_response JSONB;
    v_item JSONB;
    v_old_item RECORD;
    v_delta_rec RECORD;
    v_prod_id TEXT;
    v_batch_no TEXT;
    v_qty INT;
    v_f_qty INT;
    v_loose_qty INT;
    v_packing INT;
    v_total_units INT;
    v_avail_qty INT;
    v_units_remaining INT;
    v_batch_rec RECORD;
    v_existing_batch_id TEXT;
    v_batch_key TEXT;
    v_deduct INT;
    v_closing_stock INT;
    v_response JSONB;
    v_new_updated_at TIMESTAMPTZ;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_entry_no := TRIM(COALESCE(p_return->>'entry_no', ''));
    v_branch_id := TRIM(COALESCE(p_return->>'branch_id', 'MAIN_STORE'));
    v_terminal_id := TRIM(COALESCE(p_return->>'terminal_id', 'POS-01'));
    v_user_id := TRIM(COALESCE(p_return->>'done_by', 'Admin'));
    v_fy := TRIM(COALESCE(p_return->>'financial_year', ''));
    v_is_edit := COALESCE((p_return->>'is_edit')::BOOLEAN, false);
    v_expected_updated_at := NULLIF(TRIM(COALESCE(p_return->>'expected_updated_at', '')), '')::TIMESTAMPTZ;

    IF v_branch_id = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INVALID_INPUT',
            'message', 'Missing branch_id'
        );
    END IF;

    IF v_entry_no <> '' THEN
        SELECT updated_at, COALESCE(is_deleted, 0)
        INTO v_existing_updated_at, v_existing_is_deleted
        FROM public.purchase_return_entries
        WHERE entry_no = v_entry_no
        FOR UPDATE;
        v_existing_found := FOUND;
    END IF;

    IF v_is_edit THEN
        IF NOT v_existing_found THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'NOT_FOUND',
                'message', 'Cannot edit: Purchase Return #' || v_entry_no || ' was not found on server.'
            );
        END IF;
        IF v_expected_updated_at IS NOT NULL AND v_existing_updated_at IS NOT NULL
           AND ABS(EXTRACT(EPOCH FROM (v_existing_updated_at - v_expected_updated_at))) > 0.5 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'CONFLICT_STALE_VERSION',
                'server_updated_at', v_existing_updated_at,
                'message', 'Purchase Return #' || v_entry_no || ' was already modified or deleted by another PC. Please reload.'
            );
        END IF;
    ELSE
        IF v_entry_no = '' OR v_existing_found THEN
            v_entry_no := public.allocate_entry_sequence('purchase_return_entries', v_fy)::TEXT;
            v_existing_found := false;
        END IF;
    END IF;

    -- Net stock delta table (Purchase Return DEDUCTS stock: old_units = +restore, new_units = -deduct)
    CREATE TEMP TABLE IF NOT EXISTS _pr_net_stock_delta (
        product_id TEXT,
        batch_norm TEXT,
        stock_delta INT
    ) ON COMMIT DROP;
    TRUNCATE _pr_net_stock_delta;

    IF v_is_edit AND v_existing_found AND v_existing_is_deleted = 0 THEN
        FOR v_old_item IN
            SELECT
                COALESCE(NULLIF(TRIM(pri.product_id), ''),
                    (SELECT pm.id FROM public.product_master pm WHERE LOWER(TRIM(pm.name)) = LOWER(TRIM(pri.product_name)) LIMIT 1),
                    '') AS resolved_prod_id,
                LOWER(TRIM(COALESCE(pri.batch, pri.batch_number, ''))) AS b_norm,
                (COALESCE(pri.qty, pri.quantity, 0) * COALESCE(NULLIF(pri.packin, 0), NULLIF(pri.packing, 0), 1))
                + COALESCE(pri.loose_qty, 0)
                + (COALESCE(pri.f_qty, 0) * COALESCE(NULLIF(pri.packin, 0), NULLIF(pri.packing, 0), 1)) AS old_units
            FROM public.purchase_return_items pri
            WHERE pri.entry_no = v_entry_no
        LOOP
            IF v_old_item.old_units > 0 AND v_old_item.resolved_prod_id <> '' THEN
                INSERT INTO _pr_net_stock_delta (product_id, batch_norm, stock_delta)
                VALUES (v_old_item.resolved_prod_id, v_old_item.b_norm, v_old_item.old_units);
            END IF;
        END LOOP;
    END IF;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', v_item->>'id', ''));
            IF v_prod_id = '' THEN
                SELECT id INTO v_prod_id FROM public.product_master
                WHERE LOWER(TRIM(name)) = LOWER(TRIM(COALESCE(v_item->>'product_name', ''))) LIMIT 1;
                v_prod_id := COALESCE(v_prod_id, '');
            END IF;
            v_batch_no := LOWER(TRIM(COALESCE(v_item->>'batch', v_item->>'batch_number', '')));
            v_qty := COALESCE(NULLIF(v_item->>'qty', '')::INT, NULLIF(v_item->>'quantity', '')::INT, 0);
            v_f_qty := COALESCE(NULLIF(v_item->>'f_qty', '')::INT, 0);
            v_loose_qty := COALESCE(NULLIF(v_item->>'loose_qty', '')::INT, 0);
            v_packing := COALESCE(NULLIF(v_item->>'packin', '')::INT, NULLIF(v_item->>'packing', '')::INT, 1);
            IF v_packing <= 0 THEN v_packing := 1; END IF;
            v_total_units := (v_qty * v_packing) + v_loose_qty + (v_f_qty * v_packing);

            IF v_total_units > 0 THEN
                INSERT INTO _pr_net_stock_delta (product_id, batch_norm, stock_delta)
                VALUES (v_prod_id, v_batch_no, -v_total_units);
            END IF;
        END LOOP;
    END IF;

    -- Pre-flight check for net deductions
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(stock_delta) AS net_delta
        FROM _pr_net_stock_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(stock_delta) < 0
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty + v_delta_rec.net_delta < 0 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'INSUFFICIENT_STOCK',
                'product_id', v_delta_rec.product_id,
                'batch_number', v_delta_rec.batch_norm,
                'available_stock', v_avail_qty,
                'required_deduct', ABS(v_delta_rec.net_delta),
                'message', 'Cannot return to supplier: Insufficient shelf stock for product ' || v_delta_rec.product_id || ' batch ' || v_delta_rec.batch_norm || ' (Available: ' || v_avail_qty || ', Required: ' || ABS(v_delta_rec.net_delta) || ')'
            );
        END IF;
    END LOOP;

    -- Upsert header
    INSERT INTO public.purchase_return_entries (
        entry_no, date, supplier_name, original_purchase_no, done_by,
        grand_total, gst_mode, is_deleted, financial_year, branch_id, terminal_id, updated_at
    ) VALUES (
        v_entry_no,
        COALESCE(p_return->>'date', NOW()::TEXT),
        COALESCE(p_return->>'supplier_name', ''),
        COALESCE(p_return->>'original_purchase_no', ''),
        v_user_id,
        COALESCE(NULLIF(p_return->>'grand_total', '')::NUMERIC, 0.0),
        COALESCE(NULLIF(p_return->>'gst_mode', '')::INT, 1),
        0,
        v_fy,
        v_branch_id,
        v_terminal_id,
        NOW()
    )
    ON CONFLICT (entry_no) DO UPDATE SET
        date = EXCLUDED.date,
        supplier_name = EXCLUDED.supplier_name,
        original_purchase_no = EXCLUDED.original_purchase_no,
        done_by = EXCLUDED.done_by,
        grand_total = EXCLUDED.grand_total,
        gst_mode = EXCLUDED.gst_mode,
        is_deleted = 0,
        branch_id = EXCLUDED.branch_id,
        terminal_id = EXCLUDED.terminal_id,
        updated_at = NOW()
    RETURNING updated_at INTO v_new_updated_at;

    DELETE FROM public.purchase_return_items WHERE entry_no = v_entry_no;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', v_item->>'id', ''));
            IF v_prod_id = '' THEN
                SELECT id INTO v_prod_id FROM public.product_master
                WHERE LOWER(TRIM(name)) = LOWER(TRIM(COALESCE(v_item->>'product_name', ''))) LIMIT 1;
                v_prod_id := COALESCE(v_prod_id, '');
            END IF;
            v_batch_no := TRIM(COALESCE(v_item->>'batch', v_item->>'batch_number', ''));
            v_qty := COALESCE(NULLIF(v_item->>'qty', '')::INT, NULLIF(v_item->>'quantity', '')::INT, 0);
            v_f_qty := COALESCE(NULLIF(v_item->>'f_qty', '')::INT, 0);
            v_loose_qty := COALESCE(NULLIF(v_item->>'loose_qty', '')::INT, 0);
            v_packing := COALESCE(NULLIF(v_item->>'packin', '')::INT, NULLIF(v_item->>'packing', '')::INT, 1);

            INSERT INTO public.purchase_return_items (
                entry_no, product_id, product_name, batch, batch_number, expiry, expiry_date,
                qty, quantity, loose_qty, f_qty, unit, packin, packing,
                mrp, p_rate, unit_price, s_rate, selling_rate, disc_percent, gst_percent,
                total, reason, supplier, hsn_code, sup_inv_no, branch_id, terminal_id, created_at, updated_at
            ) VALUES (
                v_entry_no, v_prod_id, COALESCE(v_item->>'product_name', ''), v_batch_no, v_batch_no,
                COALESCE(v_item->>'expiry', v_item->>'expiry_date', ''),
                COALESCE(v_item->>'expiry', v_item->>'expiry_date', ''),
                v_qty, v_qty, v_loose_qty, v_f_qty,
                COALESCE(v_item->>'unit', 'Strip'),
                GREATEST(v_packing, 1), GREATEST(v_packing, 1),
                COALESCE(NULLIF(v_item->>'mrp', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'p_rate', '')::NUMERIC, NULLIF(v_item->>'purchase_rate', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'p_rate', '')::NUMERIC, NULLIF(v_item->>'purchase_rate', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'s_rate', '')::NUMERIC, NULLIF(v_item->>'selling_rate', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'s_rate', '')::NUMERIC, NULLIF(v_item->>'selling_rate', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'disc_percent', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'gst_percent', '')::NUMERIC, 12.0),
                COALESCE(NULLIF(v_item->>'total', '')::NUMERIC, 0.0),
                COALESCE(v_item->>'reason', ''),
                COALESCE(v_item->>'supplier', p_return->>'supplier_name', ''),
                COALESCE(v_item->>'hsn_code', ''),
                COALESCE(v_item->>'sup_inv_no', ''),
                v_branch_id, v_terminal_id, NOW(), NOW()
            );
        END LOOP;
    END IF;

    -- Apply positive restorations (when edit reduced returned qty)
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(stock_delta) AS net_delta
        FROM _pr_net_stock_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(stock_delta) > 0
    LOOP
        SELECT id INTO v_existing_batch_id
        FROM public.stock_batches
        WHERE branch_id = v_branch_id
          AND product_id = v_delta_rec.product_id
          AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
        LIMIT 1
        FOR UPDATE;

        IF v_existing_batch_id IS NOT NULL THEN
            UPDATE public.stock_batches
            SET current_quantity = current_quantity + v_delta_rec.net_delta,
                updated_at = NOW()
            WHERE id = v_existing_batch_id
            RETURNING current_quantity INTO v_closing_stock;
        ELSE
            v_batch_key := regexp_replace(v_branch_id || '_' || v_delta_rec.product_id || '_' || v_delta_rec.batch_norm, '[^a-zA-Z0-9_-]', '_', 'g');
            INSERT INTO public.stock_batches (
                id, product_id, batch_number, expiry_date, current_quantity, branch_id, terminal_id, updated_at
            ) VALUES (
                v_batch_key, v_delta_rec.product_id, v_delta_rec.batch_norm, '', v_delta_rec.net_delta, v_branch_id, v_terminal_id, NOW()
            )
            ON CONFLICT (id) DO UPDATE SET
                current_quantity = stock_batches.current_quantity + EXCLUDED.current_quantity,
                updated_at = NOW()
            RETURNING current_quantity INTO v_closing_stock;
        END IF;

        INSERT INTO public.stock_ledger (
            idempotency_key, operation_type, reference_no, product_id, batch_number,
            quantity_delta, qty_in, qty_out, closing_balance,
            branch_id, terminal_id, user_id, created_at
        ) VALUES (
            COALESCE(p_idempotency_key, '') || '_NET_IN',
            'PURCHASE_RETURN_EDIT_NET', v_entry_no, v_delta_rec.product_id, v_delta_rec.batch_norm,
            v_delta_rec.net_delta, v_delta_rec.net_delta, 0, v_closing_stock,
            v_branch_id, v_terminal_id, v_user_id, NOW()
        );
    END LOOP;

    -- Apply net negative deductions
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(stock_delta) AS net_delta
        FROM _pr_net_stock_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(stock_delta) < 0
    LOOP
        v_units_remaining := ABS(v_delta_rec.net_delta);
        FOR v_batch_rec IN
            SELECT id, current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN EXIT; END IF;
            v_deduct := LEAST(v_units_remaining, v_batch_rec.current_quantity);

            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct,
                updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key,
                CASE WHEN v_existing_found AND v_existing_is_deleted = 1 THEN 'PURCHASE_RETURN_RESTORE_EDIT'
                     WHEN v_is_edit THEN 'PURCHASE_RETURN_EDIT_NET'
                     ELSE 'PURCHASE_RETURN' END,
                v_entry_no, v_delta_rec.product_id, v_delta_rec.batch_norm,
                -v_deduct, 0, v_deduct, v_closing_stock,
                v_branch_id, v_terminal_id, v_user_id, NOW()
            );

            v_units_remaining := v_units_remaining - v_deduct;
        END LOOP;
    END LOOP;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_entry_no,
        'branch_id', v_branch_id,
        'terminal_id', v_terminal_id,
        'updated_at', v_new_updated_at,
        'restored_from_deleted', (v_existing_found AND v_existing_is_deleted = 1),
        'idempotency_key', p_idempotency_key
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_branch_id, v_terminal_id, 'PURCHASE_RETURN', v_entry_no, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- -------------------------------------------------------------------------
-- 12. ATOMIC RPC FUNCTION: fn_process_stock_adjustment_atomic
--     Supports: Strict Save (anti-collision), Net-Delta Edit (NEVER doubles stock), Restore Deleted, Optimistic Lock
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_process_stock_adjustment_atomic(
    p_adjustment JSONB,
    p_items JSONB,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_entry_no TEXT;
    v_branch_id TEXT;
    v_terminal_id TEXT;
    v_user_id TEXT;
    v_fy TEXT;
    v_is_edit BOOLEAN;
    v_expected_updated_at TIMESTAMPTZ;
    v_existing_updated_at TIMESTAMPTZ;
    v_existing_is_deleted INT;
    v_existing_found BOOLEAN := false;
    v_cached_response JSONB;
    v_item JSONB;
    v_old_item RECORD;
    v_delta_rec RECORD;
    v_prod_id TEXT;
    v_batch_no TEXT;
    v_qty INT;
    v_avail_qty INT;
    v_units_remaining INT;
    v_deduct_qty INT;
    v_batch_rec RECORD;
    v_existing_batch_id TEXT;
    v_batch_key TEXT;
    v_closing_stock INT;
    v_response JSONB;
    v_new_updated_at TIMESTAMPTZ;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_entry_no := TRIM(COALESCE(p_adjustment->>'entry_no', ''));
    v_branch_id := TRIM(COALESCE(p_adjustment->>'branch_id', 'MAIN_STORE'));
    v_terminal_id := TRIM(COALESCE(p_adjustment->>'terminal_id', 'POS-01'));
    v_user_id := TRIM(COALESCE(p_adjustment->>'done_by', 'Admin'));
    v_fy := TRIM(COALESCE(p_adjustment->>'financial_year', ''));
    v_is_edit := COALESCE((p_adjustment->>'is_edit')::BOOLEAN, false);
    v_expected_updated_at := NULLIF(TRIM(COALESCE(p_adjustment->>'expected_updated_at', '')), '')::TIMESTAMPTZ;

    IF v_branch_id = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INVALID_INPUT',
            'message', 'Missing branch_id'
        );
    END IF;

    IF v_entry_no <> '' THEN
        SELECT updated_at, COALESCE(is_deleted, 0)
        INTO v_existing_updated_at, v_existing_is_deleted
        FROM public.stock_adjustments
        WHERE entry_no = v_entry_no
        FOR UPDATE;
        v_existing_found := FOUND;
    END IF;

    IF v_is_edit THEN
        IF NOT v_existing_found THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'NOT_FOUND',
                'message', 'Cannot edit: Stock Adjustment #' || v_entry_no || ' was not found on server.'
            );
        END IF;
        IF v_expected_updated_at IS NOT NULL AND v_existing_updated_at IS NOT NULL
           AND ABS(EXTRACT(EPOCH FROM (v_existing_updated_at - v_expected_updated_at))) > 0.5 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'CONFLICT_STALE_VERSION',
                'server_updated_at', v_existing_updated_at,
                'message', 'Stock Adjustment #' || v_entry_no || ' was already modified or deleted by another PC. Please reload.'
            );
        END IF;
    ELSE
        IF v_entry_no = '' OR v_entry_no = 'AUTO' OR v_existing_found THEN
            v_entry_no := public.allocate_entry_sequence('stock_adjustments', v_fy)::TEXT;
            v_existing_found := false;
        END IF;
    END IF;

    CREATE TEMP TABLE IF NOT EXISTS _adj_net_delta (
        product_id TEXT,
        batch_norm TEXT,
        delta INT
    ) ON COMMIT DROP;
    TRUNCATE _adj_net_delta;

    IF v_is_edit AND v_existing_found AND v_existing_is_deleted = 0 THEN
        FOR v_old_item IN
            SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
                   LOWER(TRIM(COALESCE(batch_number, ''))) AS b_norm,
                   COALESCE(qty, 0) AS old_qty
            FROM public.stock_adjustment_items
            WHERE adjustment_no = v_entry_no
        LOOP
            IF v_old_item.old_qty <> 0 THEN
                INSERT INTO _adj_net_delta (product_id, batch_norm, delta)
                VALUES (v_old_item.prod_id, v_old_item.b_norm, -v_old_item.old_qty);
            END IF;
        END LOOP;
    END IF;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', ''));
            v_batch_no := LOWER(TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', '')));
            v_qty := COALESCE(NULLIF(v_item->>'qty', '')::INT, 0);
            IF v_qty <> 0 THEN
                INSERT INTO _adj_net_delta (product_id, batch_norm, delta)
                VALUES (v_prod_id, v_batch_no, v_qty);
            END IF;
        END LOOP;
    END IF;

    -- Pre-flight check for net negative adjustments
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _adj_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) < 0
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty + v_delta_rec.net_delta < 0 THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'INSUFFICIENT_STOCK',
                'product_id', v_delta_rec.product_id,
                'batch_number', v_delta_rec.batch_norm,
                'available_stock', v_avail_qty,
                'required_deduct', ABS(v_delta_rec.net_delta),
                'message', 'Cannot reduce stock: only ' || v_avail_qty || ' units available for product ' || v_delta_rec.product_id || ' batch ' || v_delta_rec.batch_norm
            );
        END IF;
    END LOOP;

    -- Upsert header (restores is_deleted = 0 on edit)
    INSERT INTO public.stock_adjustments (
        entry_no, date, done_by, reason, grand_total, is_deleted, financial_year, branch_id, terminal_id, updated_at
    ) VALUES (
        v_entry_no,
        COALESCE(p_adjustment->>'date', NOW()::TEXT),
        v_user_id,
        COALESCE(p_adjustment->>'reason', ''),
        COALESCE(NULLIF(p_adjustment->>'grand_total', '')::NUMERIC, 0.0),
        0,
        v_fy,
        v_branch_id,
        v_terminal_id,
        NOW()
    )
    ON CONFLICT (entry_no) DO UPDATE SET
        date = EXCLUDED.date,
        done_by = EXCLUDED.done_by,
        reason = EXCLUDED.reason,
        grand_total = EXCLUDED.grand_total,
        is_deleted = 0,
        branch_id = EXCLUDED.branch_id,
        terminal_id = EXCLUDED.terminal_id,
        updated_at = NOW()
    RETURNING updated_at INTO v_new_updated_at;

    DELETE FROM public.stock_adjustment_items WHERE adjustment_no = v_entry_no;

    IF p_items IS NOT NULL AND jsonb_array_length(p_items) > 0 THEN
        FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
        LOOP
            v_prod_id := TRIM(COALESCE(v_item->>'product_id', ''));
            v_batch_no := TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', ''));
            v_qty := COALESCE(NULLIF(v_item->>'qty', '')::INT, 0);

            INSERT INTO public.stock_adjustment_items (
                adjustment_no, product_id, batch_number, qty, purchase_rate, total, branch_id, terminal_id, created_at, updated_at
            ) VALUES (
                v_entry_no, v_prod_id, v_batch_no, v_qty,
                COALESCE(NULLIF(v_item->>'purchase_rate', '')::NUMERIC, 0.0),
                COALESCE(NULLIF(v_item->>'total', '')::NUMERIC, 0.0),
                v_branch_id, v_terminal_id, NOW(), NOW()
            );
        END LOOP;
    END IF;

    -- Apply negative net deltas
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _adj_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) < 0
    LOOP
        v_units_remaining := ABS(v_delta_rec.net_delta);
        FOR v_batch_rec IN
            SELECT id, current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_branch_id
              AND product_id = v_delta_rec.product_id
              AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN EXIT; END IF;
            v_deduct_qty := LEAST(v_units_remaining, v_batch_rec.current_quantity);
            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct_qty,
                updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key,
                CASE WHEN v_existing_found AND v_existing_is_deleted = 1 THEN 'ADJUSTMENT_RESTORE_EDIT'
                     WHEN v_is_edit THEN 'ADJUSTMENT_EDIT_NET'
                     ELSE 'ADJUSTMENT' END,
                v_entry_no, v_delta_rec.product_id, v_delta_rec.batch_norm,
                -v_deduct_qty, 0, v_deduct_qty, v_closing_stock,
                v_branch_id, v_terminal_id, v_user_id, NOW()
            );

            v_units_remaining := v_units_remaining - v_deduct_qty;
        END LOOP;
    END LOOP;

    -- Apply positive net deltas
    FOR v_delta_rec IN
        SELECT product_id, batch_norm, SUM(delta) AS net_delta
        FROM _adj_net_delta
        GROUP BY product_id, batch_norm
        HAVING SUM(delta) > 0
    LOOP
        SELECT TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', v_delta_rec.batch_norm))
        INTO v_batch_no
        FROM jsonb_array_elements(p_items) AS v_item
        WHERE TRIM(COALESCE(v_item->>'product_id', '')) = v_delta_rec.product_id
          AND LOWER(TRIM(COALESCE(v_item->>'batch_number', v_item->>'batch', ''))) = v_delta_rec.batch_norm
        LIMIT 1;

        SELECT id INTO v_existing_batch_id
        FROM public.stock_batches
        WHERE branch_id = v_branch_id
          AND product_id = v_delta_rec.product_id
          AND LOWER(TRIM(batch_number)) = v_delta_rec.batch_norm
        LIMIT 1
        FOR UPDATE;

        IF v_existing_batch_id IS NOT NULL THEN
            UPDATE public.stock_batches
            SET current_quantity = current_quantity + v_delta_rec.net_delta,
                updated_at = NOW()
            WHERE id = v_existing_batch_id
            RETURNING current_quantity INTO v_closing_stock;
        ELSE
            v_batch_key := regexp_replace(v_branch_id || '_' || v_delta_rec.product_id || '_' || v_batch_no, '[^a-zA-Z0-9_-]', '_', 'g');
            INSERT INTO public.stock_batches (
                id, product_id, batch_number, expiry_date, current_quantity, branch_id, terminal_id, updated_at
            ) VALUES (
                v_batch_key, v_delta_rec.product_id, v_batch_no, '--/--', v_delta_rec.net_delta, v_branch_id, v_terminal_id, NOW()
            )
            ON CONFLICT (id) DO UPDATE SET
                current_quantity = stock_batches.current_quantity + EXCLUDED.current_quantity,
                updated_at = NOW()
            RETURNING current_quantity INTO v_closing_stock;
        END IF;

        INSERT INTO public.stock_ledger (
            idempotency_key, operation_type, reference_no, product_id, batch_number,
            quantity_delta, qty_in, qty_out, closing_balance,
            branch_id, terminal_id, user_id, created_at
        ) VALUES (
            p_idempotency_key,
            CASE WHEN v_existing_found AND v_existing_is_deleted = 1 THEN 'ADJUSTMENT_RESTORE_EDIT'
                 WHEN v_is_edit THEN 'ADJUSTMENT_EDIT_NET'
                 ELSE 'ADJUSTMENT' END,
            v_entry_no, v_delta_rec.product_id, v_batch_no,
            v_delta_rec.net_delta, v_delta_rec.net_delta, 0, v_closing_stock,
            v_branch_id, v_terminal_id, v_user_id, NOW()
        );
    END LOOP;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_entry_no,
        'branch_id', v_branch_id,
        'terminal_id', v_terminal_id,
        'updated_at', v_new_updated_at,
        'restored_from_deleted', (v_existing_found AND v_existing_is_deleted = 1),
        'idempotency_key', p_idempotency_key
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_branch_id, v_terminal_id, 'ADJUSTMENT', v_entry_no, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- -------------------------------------------------------------------------
-- 13. ATOMIC RPC FUNCTION: fn_process_stock_write_off_atomic
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_process_stock_write_off_atomic(
    p_write_off JSONB,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_id TEXT;
    v_branch_id TEXT;
    v_terminal_id TEXT;
    v_user_id TEXT;
    v_cached_response JSONB;
    v_prod_id TEXT;
    v_batch_no TEXT;
    v_qty INT;
    v_avail_qty INT;
    v_closing_stock INT;
    v_response JSONB;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_id := TRIM(COALESCE(p_write_off->>'id', ''));
    v_branch_id := TRIM(COALESCE(p_write_off->>'branch_id', 'MAIN_STORE'));
    v_terminal_id := TRIM(COALESCE(p_write_off->>'terminal_id', 'POS-01'));
    v_user_id := TRIM(COALESCE(p_write_off->>'user_id', 'Admin'));
    v_prod_id := TRIM(COALESCE(p_write_off->>'product_id', ''));
    v_batch_no := TRIM(COALESCE(p_write_off->>'batch_number', ''));
    v_qty := COALESCE(NULLIF(p_write_off->>'quantity', '')::INT, 1);

    IF v_id = '' OR v_prod_id = '' OR v_batch_no = '' THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INVALID_INPUT',
            'message', 'Missing required write off id, product_id, or batch_number'
        );
    END IF;

    WITH locked_batches AS (
        SELECT current_quantity
        FROM public.stock_batches
        WHERE branch_id = v_branch_id
          AND product_id = v_prod_id
          AND LOWER(TRIM(batch_number)) = LOWER(v_batch_no)
        FOR UPDATE
    )
    SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty
    FROM locked_batches;

    IF v_avail_qty < v_qty THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'INSUFFICIENT_STOCK',
            'message', 'Cannot write-off ' || v_qty || ' units of product ' || v_prod_id || '. Only ' || v_avail_qty || ' available.'
        );
    END IF;

    UPDATE public.stock_batches
    SET current_quantity = current_quantity - v_qty,
        updated_at = NOW()
    WHERE branch_id = v_branch_id
      AND product_id = v_prod_id
      AND LOWER(TRIM(batch_number)) = LOWER(v_batch_no)
    RETURNING current_quantity INTO v_closing_stock;

    INSERT INTO public.stock_write_offs (
        id, date, product_id, batch_number, quantity, reason,
        loss_value, is_deleted, financial_year, branch_id, terminal_id, updated_at
    ) VALUES (
        v_id,
        COALESCE(p_write_off->>'date', NOW()::TEXT),
        v_prod_id,
        v_batch_no,
        v_qty,
        COALESCE(p_write_off->>'reason', ''),
        COALESCE(NULLIF(p_write_off->>'loss_value', '')::NUMERIC, 0.0),
        0,
        COALESCE(p_write_off->>'financial_year', ''),
        v_branch_id,
        v_terminal_id,
        NOW()
    )
    ON CONFLICT (id) DO UPDATE SET
        quantity = EXCLUDED.quantity,
        loss_value = EXCLUDED.loss_value,
        is_deleted = 0,
        branch_id = EXCLUDED.branch_id,
        terminal_id = EXCLUDED.terminal_id,
        updated_at = NOW();

    INSERT INTO public.stock_ledger (
        idempotency_key, operation_type, reference_no, product_id, batch_number,
        quantity_delta, qty_in, qty_out, closing_balance,
        branch_id, terminal_id, user_id, created_at
    ) VALUES (
        p_idempotency_key, 'WRITE_OFF', v_id, v_prod_id, v_batch_no,
        -v_qty, 0, v_qty, v_closing_stock,
        v_branch_id, v_terminal_id, v_user_id, NOW()
    );

    v_response := jsonb_build_object(
        'success', true,
        'id', v_id,
        'branch_id', v_branch_id,
        'terminal_id', v_terminal_id,
        'idempotency_key', p_idempotency_key
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_branch_id, v_terminal_id, 'WRITE_OFF', v_id, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- -------------------------------------------------------------------------
-- 14. ATOMIC VOID RPCs (Keep header + items intact, reverse stock, set is_deleted = 1)
-- -------------------------------------------------------------------------

-- 14a. fn_void_sale_atomic
CREATE OR REPLACE FUNCTION public.fn_void_sale_atomic(
    p_entry_no TEXT,
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_idempotency_key TEXT,
    p_expected_updated_at TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_entry TEXT;
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_expected_ts TIMESTAMPTZ;
    v_cached_response JSONB;
    v_inv_rec RECORD;
    v_item RECORD;
    v_qty_restore INT;
    v_closing_stock INT;
    v_new_updated_at TIMESTAMPTZ;
    v_response JSONB;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_clean_entry := TRIM(COALESCE(p_entry_no, ''));
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := TRIM(COALESCE(p_terminal_id, 'POS-01'));
    v_expected_ts := NULLIF(TRIM(COALESCE(p_expected_updated_at, '')), '')::TIMESTAMPTZ;

    SELECT * INTO v_inv_rec
    FROM public.sales_invoices
    WHERE entry_no = v_clean_entry
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'NOT_FOUND',
            'message', 'Invoice not found: ' || v_clean_entry
        );
    END IF;

    IF COALESCE(v_inv_rec.is_deleted, 0) = 1 THEN
        RETURN jsonb_build_object(
            'success', true,
            'entry_no', v_clean_entry,
            'is_deleted', 1,
            'updated_at', v_inv_rec.updated_at,
            'message', 'Invoice was already voided'
        );
    END IF;

    IF v_expected_ts IS NOT NULL AND v_inv_rec.updated_at IS NOT NULL
       AND ABS(EXTRACT(EPOCH FROM (v_inv_rec.updated_at - v_expected_ts))) > 0.5 THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'CONFLICT_STALE_VERSION',
            'server_updated_at', v_inv_rec.updated_at,
            'message', 'Invoice #' || v_clean_entry || ' was modified by another PC. Please reload before deleting.'
        );
    END IF;

    UPDATE public.sales_invoices
    SET is_deleted = 1, updated_at = NOW()
    WHERE entry_no = v_clean_entry
    RETURNING updated_at INTO v_new_updated_at;

    -- Restore quantities to shelf stock (keeping sales_items intact for red strikethrough & re-edit)
    FOR v_item IN
        SELECT product_id, batch_number, COALESCE(quantity, qty, 0) AS q, COALESCE(f_qty, 0) AS fq, purchase_rate, mrp, unit_price
        FROM public.sales_items
        WHERE invoice_no = v_clean_entry
    LOOP
        v_qty_restore := v_item.q + v_item.fq;
        IF v_qty_restore > 0 THEN
            UPDATE public.stock_batches
            SET current_quantity = current_quantity + v_qty_restore,
                updated_at = NOW()
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.product_id
              AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_item.batch_number))
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                purchase_rate, mrp, selling_rate,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key, 'SALE_VOID', v_clean_entry, v_item.product_id, v_item.batch_number,
                v_qty_restore, v_qty_restore, 0, COALESCE(v_closing_stock, 0),
                COALESCE(v_item.purchase_rate, 0.0), COALESCE(v_item.mrp, 0.0), COALESCE(v_item.unit_price, 0.0),
                v_clean_branch, v_clean_term, 'Admin', NOW()
            );
        END IF;
    END LOOP;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_clean_entry,
        'branch_id', v_clean_branch,
        'is_deleted', 1,
        'updated_at', v_new_updated_at,
        'message', 'Invoice voided and stock restored successfully'
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_clean_branch, v_clean_term, 'SALE_VOID', v_clean_entry, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- 14b. fn_void_purchase_atomic
CREATE OR REPLACE FUNCTION public.fn_void_purchase_atomic(
    p_entry_no TEXT,
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_idempotency_key TEXT,
    p_expected_updated_at TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_entry TEXT;
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_expected_ts TIMESTAMPTZ;
    v_cached_response JSONB;
    v_pur_rec RECORD;
    v_item RECORD;
    v_avail_qty INT;
    v_req_deduct INT;
    v_units_remaining INT;
    v_deduct_qty INT;
    v_batch_rec RECORD;
    v_closing_stock INT;
    v_new_updated_at TIMESTAMPTZ;
    v_response JSONB;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;

        IF FOUND THEN
            RETURN v_cached_response;
        END IF;
    END IF;

    v_clean_entry := TRIM(COALESCE(p_entry_no, ''));
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := TRIM(COALESCE(p_terminal_id, 'POS-01'));
    v_expected_ts := NULLIF(TRIM(COALESCE(p_expected_updated_at, '')), '')::TIMESTAMPTZ;

    SELECT * INTO v_pur_rec
    FROM public.purchase_entries
    WHERE entry_no = v_clean_entry
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'NOT_FOUND',
            'message', 'Purchase entry not found: ' || v_clean_entry
        );
    END IF;

    IF COALESCE(v_pur_rec.is_deleted, 0) = 1 THEN
        RETURN jsonb_build_object(
            'success', true,
            'entry_no', v_clean_entry,
            'is_deleted', 1,
            'updated_at', v_pur_rec.updated_at,
            'message', 'Purchase entry was already voided'
        );
    END IF;

    IF v_expected_ts IS NOT NULL AND v_pur_rec.updated_at IS NOT NULL
       AND ABS(EXTRACT(EPOCH FROM (v_pur_rec.updated_at - v_expected_ts))) > 0.5 THEN
        RETURN jsonb_build_object(
            'success', false,
            'reason', 'CONFLICT_STALE_VERSION',
            'server_updated_at', v_pur_rec.updated_at,
            'message', 'Purchase #' || v_clean_entry || ' was modified by another PC. Please reload before deleting.'
        );
    END IF;

    -- Pre-flight aggregate check across duplicate batch rows in this purchase
    FOR v_item IN
        SELECT
            TRIM(COALESCE(product_id, '')) AS prod_id,
            LOWER(TRIM(COALESCE(batch, batch_number, ''))) AS b_norm,
            SUM((COALESCE(qty, quantity, 0) * COALESCE(NULLIF(packin, 0), NULLIF(packing, 0), 1))
                + COALESCE(loose_qty, 0)
                + (COALESCE(f_qty, 0) * COALESCE(NULLIF(packin, 0), NULLIF(packing, 0), 1))) AS total_req
        FROM public.purchase_items
        WHERE entry_no = v_clean_entry
        GROUP BY TRIM(COALESCE(product_id, '')), LOWER(TRIM(COALESCE(batch, batch_number, '')))
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.prod_id
              AND LOWER(TRIM(batch_number)) = v_item.b_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty < v_item.total_req THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'STOCK_ALREADY_CONSUMED',
                'product_id', v_item.prod_id,
                'batch_number', v_item.b_norm,
                'available_stock', v_avail_qty,
                'required_deduct', v_item.total_req,
                'message', 'Cannot void purchase #' || v_clean_entry || ': Units of product ' || v_item.prod_id || ' batch ' || v_item.b_norm || ' were already sold. (Available: ' || v_avail_qty || ', Needed: ' || v_item.total_req || ')'
            );
        END IF;
    END LOOP;

    UPDATE public.purchase_entries
    SET is_deleted = 1, updated_at = NOW()
    WHERE entry_no = v_clean_entry
    RETURNING updated_at INTO v_new_updated_at;

    -- Deduct purchase units (keeping purchase_items intact for red strikethrough & re-edit)
    FOR v_item IN
        SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
               COALESCE(batch, batch_number, '') AS b_raw,
               (COALESCE(qty, quantity, 0) * COALESCE(NULLIF(packin, 0), NULLIF(packing, 0), 1))
               + COALESCE(loose_qty, 0)
               + (COALESCE(f_qty, 0) * COALESCE(NULLIF(packin, 0), NULLIF(packing, 0), 1)) AS req_deduct,
               COALESCE(p_rate, unit_price, 0.0) AS pr,
               COALESCE(mrp, 0.0) AS mrp_val,
               COALESCE(s_rate, selling_rate, 0.0) AS sr
        FROM public.purchase_items
        WHERE entry_no = v_clean_entry
    LOOP
        v_units_remaining := v_item.req_deduct;
        FOR v_batch_rec IN
            SELECT id, current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.prod_id
              AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_item.b_raw))
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN EXIT; END IF;
            v_deduct_qty := LEAST(v_units_remaining, v_batch_rec.current_quantity);
            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct_qty,
                updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                purchase_rate, mrp, selling_rate,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key, 'PURCHASE_VOID', v_clean_entry, v_item.prod_id, v_item.b_raw,
                -v_deduct_qty, 0, v_deduct_qty, COALESCE(v_closing_stock, 0),
                v_item.pr, v_item.mrp_val, v_item.sr,
                v_clean_branch, v_clean_term, 'Admin', NOW()
            );

            v_units_remaining := v_units_remaining - v_deduct_qty;
        END LOOP;
    END LOOP;

    v_response := jsonb_build_object(
        'success', true,
        'entry_no', v_clean_entry,
        'branch_id', v_clean_branch,
        'is_deleted', 1,
        'updated_at', v_new_updated_at,
        'message', 'Purchase voided and stock deducted successfully'
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_clean_branch, v_clean_term, 'PURCHASE_VOID', v_clean_entry, v_response, NOW()
        )
        ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;

    RETURN v_response;
END;
$$;

-- 14c. fn_void_sales_return_atomic
CREATE OR REPLACE FUNCTION public.fn_void_sales_return_atomic(
    p_entry_no TEXT,
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_idempotency_key TEXT,
    p_expected_updated_at TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_entry TEXT;
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_expected_ts TIMESTAMPTZ;
    v_cached_response JSONB;
    v_ret_rec RECORD;
    v_item RECORD;
    v_avail_qty INT;
    v_units_remaining INT;
    v_deduct_qty INT;
    v_batch_rec RECORD;
    v_closing_stock INT;
    v_new_updated_at TIMESTAMPTZ;
    v_response JSONB;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;
        IF FOUND THEN RETURN v_cached_response; END IF;
    END IF;

    v_clean_entry := TRIM(COALESCE(p_entry_no, ''));
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := TRIM(COALESCE(p_terminal_id, 'POS-01'));
    v_expected_ts := NULLIF(TRIM(COALESCE(p_expected_updated_at, '')), '')::TIMESTAMPTZ;

    SELECT * INTO v_ret_rec
    FROM public.sales_return_invoices
    WHERE entry_no = v_clean_entry
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'reason', 'NOT_FOUND', 'message', 'Sales return not found: ' || v_clean_entry);
    END IF;

    IF COALESCE(v_ret_rec.is_deleted, 0) = 1 THEN
        RETURN jsonb_build_object('success', true, 'entry_no', v_clean_entry, 'is_deleted', 1, 'updated_at', v_ret_rec.updated_at, 'message', 'Sales return already voided');
    END IF;

    IF v_expected_ts IS NOT NULL AND v_ret_rec.updated_at IS NOT NULL
       AND ABS(EXTRACT(EPOCH FROM (v_ret_rec.updated_at - v_expected_ts))) > 0.5 THEN
        RETURN jsonb_build_object('success', false, 'reason', 'CONFLICT_STALE_VERSION', 'server_updated_at', v_ret_rec.updated_at, 'message', 'Sales Return #' || v_clean_entry || ' was modified by another PC.');
    END IF;

    FOR v_item IN
        SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
               LOWER(TRIM(COALESCE(batch_number, ''))) AS b_norm,
               SUM(COALESCE(quantity, qty, 0)) AS total_req
        FROM public.sales_return_items
        WHERE return_no = v_clean_entry
        GROUP BY TRIM(COALESCE(product_id, '')), LOWER(TRIM(COALESCE(batch_number, '')))
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.prod_id
              AND LOWER(TRIM(batch_number)) = v_item.b_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty < v_item.total_req THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'STOCK_ALREADY_CONSUMED',
                'product_id', v_item.prod_id,
                'batch_number', v_item.b_norm,
                'available_stock', v_avail_qty,
                'required_deduct', v_item.total_req,
                'message', 'Cannot void sales return #' || v_clean_entry || ': Returned units of product ' || v_item.prod_id || ' batch ' || v_item.b_norm || ' were already sold.'
            );
        END IF;
    END LOOP;

    UPDATE public.sales_return_invoices
    SET is_deleted = 1, updated_at = NOW()
    WHERE entry_no = v_clean_entry
    RETURNING updated_at INTO v_new_updated_at;

    FOR v_item IN
        SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
               COALESCE(batch_number, '') AS b_raw,
               COALESCE(quantity, qty, 0) AS req_deduct
        FROM public.sales_return_items
        WHERE return_no = v_clean_entry
    LOOP
        v_units_remaining := v_item.req_deduct;
        FOR v_batch_rec IN
            SELECT id, current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.prod_id
              AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_item.b_raw))
              AND current_quantity > 0
            ORDER BY expiry_date ASC, id ASC
            FOR UPDATE
        LOOP
            IF v_units_remaining <= 0 THEN EXIT; END IF;
            v_deduct_qty := LEAST(v_units_remaining, v_batch_rec.current_quantity);
            UPDATE public.stock_batches
            SET current_quantity = current_quantity - v_deduct_qty, updated_at = NOW()
            WHERE id = v_batch_rec.id
            RETURNING current_quantity INTO v_closing_stock;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key, 'SALES_RETURN_VOID', v_clean_entry, v_item.prod_id, v_item.b_raw,
                -v_deduct_qty, 0, v_deduct_qty, COALESCE(v_closing_stock, 0),
                v_clean_branch, v_clean_term, 'Admin', NOW()
            );
            v_units_remaining := v_units_remaining - v_deduct_qty;
        END LOOP;
    END LOOP;

    v_response := jsonb_build_object(
        'success', true, 'entry_no', v_clean_entry, 'branch_id', v_clean_branch,
        'is_deleted', 1, 'updated_at', v_new_updated_at,
        'message', 'Sales return voided successfully'
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_clean_branch, v_clean_term, 'SALES_RETURN_VOID', v_clean_entry, v_response, NOW()
        ) ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;
    RETURN v_response;
END;
$$;

-- 14d. fn_void_purchase_return_atomic
CREATE OR REPLACE FUNCTION public.fn_void_purchase_return_atomic(
    p_entry_no TEXT,
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_idempotency_key TEXT,
    p_expected_updated_at TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_entry TEXT;
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_expected_ts TIMESTAMPTZ;
    v_cached_response JSONB;
    v_ret_rec RECORD;
    v_item RECORD;
    v_prod_id TEXT;
    v_restore_units INT;
    v_existing_batch_id TEXT;
    v_batch_key TEXT;
    v_closing_stock INT;
    v_new_updated_at TIMESTAMPTZ;
    v_response JSONB;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;
        IF FOUND THEN RETURN v_cached_response; END IF;
    END IF;

    v_clean_entry := TRIM(COALESCE(p_entry_no, ''));
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := TRIM(COALESCE(p_terminal_id, 'POS-01'));
    v_expected_ts := NULLIF(TRIM(COALESCE(p_expected_updated_at, '')), '')::TIMESTAMPTZ;

    SELECT * INTO v_ret_rec
    FROM public.purchase_return_entries
    WHERE entry_no = v_clean_entry
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'reason', 'NOT_FOUND', 'message', 'Purchase return not found: ' || v_clean_entry);
    END IF;

    IF COALESCE(v_ret_rec.is_deleted, 0) = 1 THEN
        RETURN jsonb_build_object('success', true, 'entry_no', v_clean_entry, 'is_deleted', 1, 'updated_at', v_ret_rec.updated_at, 'message', 'Purchase return already voided');
    END IF;

    IF v_expected_ts IS NOT NULL AND v_ret_rec.updated_at IS NOT NULL
       AND ABS(EXTRACT(EPOCH FROM (v_ret_rec.updated_at - v_expected_ts))) > 0.5 THEN
        RETURN jsonb_build_object('success', false, 'reason', 'CONFLICT_STALE_VERSION', 'server_updated_at', v_ret_rec.updated_at, 'message', 'Purchase Return #' || v_clean_entry || ' was modified by another PC.');
    END IF;

    UPDATE public.purchase_return_entries
    SET is_deleted = 1, updated_at = NOW()
    WHERE entry_no = v_clean_entry
    RETURNING updated_at INTO v_new_updated_at;

    FOR v_item IN
        SELECT
            COALESCE(NULLIF(TRIM(pri.product_id), ''),
                (SELECT pm.id FROM public.product_master pm WHERE LOWER(TRIM(pm.name)) = LOWER(TRIM(pri.product_name)) LIMIT 1),
                '') AS resolved_prod_id,
            COALESCE(pri.batch, pri.batch_number, '') AS b_raw,
            COALESCE(pri.expiry, pri.expiry_date, '') AS exp_raw,
            (COALESCE(pri.qty, pri.quantity, 0) * COALESCE(NULLIF(pri.packin, 0), NULLIF(pri.packing, 0), 1))
            + COALESCE(pri.loose_qty, 0)
            + (COALESCE(pri.f_qty, 0) * COALESCE(NULLIF(pri.packin, 0), NULLIF(pri.packing, 0), 1)) AS restore_units
        FROM public.purchase_return_items pri
        WHERE pri.entry_no = v_clean_entry
    LOOP
        v_prod_id := v_item.resolved_prod_id;
        v_restore_units := v_item.restore_units;
        IF v_prod_id <> '' AND v_restore_units > 0 THEN
            SELECT id INTO v_existing_batch_id
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_prod_id
              AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_item.b_raw))
            LIMIT 1
            FOR UPDATE;

            IF v_existing_batch_id IS NOT NULL THEN
                UPDATE public.stock_batches
                SET current_quantity = current_quantity + v_restore_units, updated_at = NOW()
                WHERE id = v_existing_batch_id
                RETURNING current_quantity INTO v_closing_stock;
            ELSE
                v_batch_key := regexp_replace(v_clean_branch || '_' || v_prod_id || '_' || v_item.b_raw || '_' || v_item.exp_raw, '[^a-zA-Z0-9_-]', '_', 'g');
                INSERT INTO public.stock_batches (
                    id, product_id, batch_number, expiry_date, current_quantity, branch_id, terminal_id, updated_at
                ) VALUES (
                    v_batch_key, v_prod_id, v_item.b_raw, v_item.exp_raw, v_restore_units, v_clean_branch, v_clean_term, NOW()
                )
                ON CONFLICT (id) DO UPDATE SET
                    current_quantity = stock_batches.current_quantity + EXCLUDED.current_quantity, updated_at = NOW()
                RETURNING current_quantity INTO v_closing_stock;
            END IF;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key, 'PURCHASE_RETURN_VOID', v_clean_entry, v_prod_id, v_item.b_raw,
                v_restore_units, v_restore_units, 0, COALESCE(v_closing_stock, 0),
                v_clean_branch, v_clean_term, 'Admin', NOW()
            );
        END IF;
    END LOOP;

    v_response := jsonb_build_object(
        'success', true, 'entry_no', v_clean_entry, 'branch_id', v_clean_branch,
        'is_deleted', 1, 'updated_at', v_new_updated_at,
        'message', 'Purchase return voided and stock restored successfully'
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_clean_branch, v_clean_term, 'PURCHASE_RETURN_VOID', v_clean_entry, v_response, NOW()
        ) ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;
    RETURN v_response;
END;
$$;

-- 14e. fn_void_stock_adjustment_atomic
CREATE OR REPLACE FUNCTION public.fn_void_stock_adjustment_atomic(
    p_entry_no TEXT,
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_idempotency_key TEXT,
    p_expected_updated_at TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_entry TEXT;
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_expected_ts TIMESTAMPTZ;
    v_cached_response JSONB;
    v_adj_rec RECORD;
    v_item RECORD;
    v_avail_qty INT;
    v_units_remaining INT;
    v_deduct_qty INT;
    v_batch_rec RECORD;
    v_existing_batch_id TEXT;
    v_batch_key TEXT;
    v_closing_stock INT;
    v_new_updated_at TIMESTAMPTZ;
    v_response JSONB;
BEGIN
    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        SELECT response_payload INTO v_cached_response
        FROM public.idempotency_keys
        WHERE idempotency_key = p_idempotency_key;
        IF FOUND THEN RETURN v_cached_response; END IF;
    END IF;

    v_clean_entry := TRIM(COALESCE(p_entry_no, ''));
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := TRIM(COALESCE(p_terminal_id, 'POS-01'));
    v_expected_ts := NULLIF(TRIM(COALESCE(p_expected_updated_at, '')), '')::TIMESTAMPTZ;

    SELECT * INTO v_adj_rec
    FROM public.stock_adjustments
    WHERE entry_no = v_clean_entry
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'reason', 'NOT_FOUND', 'message', 'Stock adjustment not found: ' || v_clean_entry);
    END IF;

    IF COALESCE(v_adj_rec.is_deleted, 0) = 1 THEN
        RETURN jsonb_build_object('success', true, 'entry_no', v_clean_entry, 'is_deleted', 1, 'updated_at', v_adj_rec.updated_at, 'message', 'Stock adjustment already voided');
    END IF;

    IF v_expected_ts IS NOT NULL AND v_adj_rec.updated_at IS NOT NULL
       AND ABS(EXTRACT(EPOCH FROM (v_adj_rec.updated_at - v_expected_ts))) > 0.5 THEN
        RETURN jsonb_build_object('success', false, 'reason', 'CONFLICT_STALE_VERSION', 'server_updated_at', v_adj_rec.updated_at, 'message', 'Adjustment #' || v_clean_entry || ' was modified by another PC.');
    END IF;

    -- Pre-flight check for originally positive adjustments (removing added stock)
    FOR v_item IN
        SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
               LOWER(TRIM(COALESCE(batch_number, ''))) AS b_norm,
               SUM(COALESCE(qty, 0)) AS net_added
        FROM public.stock_adjustment_items
        WHERE adjustment_no = v_clean_entry
        GROUP BY TRIM(COALESCE(product_id, '')), LOWER(TRIM(COALESCE(batch_number, '')))
        HAVING SUM(COALESCE(qty, 0)) > 0
    LOOP
        WITH locked_batches AS (
            SELECT current_quantity
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.prod_id
              AND LOWER(TRIM(batch_number)) = v_item.b_norm
            FOR UPDATE
        )
        SELECT COALESCE(SUM(current_quantity), 0) INTO v_avail_qty FROM locked_batches;

        IF v_avail_qty < v_item.net_added THEN
            RETURN jsonb_build_object(
                'success', false,
                'reason', 'STOCK_ALREADY_CONSUMED',
                'product_id', v_item.prod_id,
                'batch_number', v_item.b_norm,
                'available_stock', v_avail_qty,
                'required_deduct', v_item.net_added,
                'message', 'Cannot void adjustment #' || v_clean_entry || ': Added units of product ' || v_item.prod_id || ' batch ' || v_item.b_norm || ' were already consumed.'
            );
        END IF;
    END LOOP;

    UPDATE public.stock_adjustments
    SET is_deleted = 1, updated_at = NOW()
    WHERE entry_no = v_clean_entry
    RETURNING updated_at INTO v_new_updated_at;

    FOR v_item IN
        SELECT TRIM(COALESCE(product_id, '')) AS prod_id,
               COALESCE(batch_number, '') AS b_raw,
               COALESCE(qty, 0) AS adj_qty
        FROM public.stock_adjustment_items
        WHERE adjustment_no = v_clean_entry
    LOOP
        IF v_item.adj_qty > 0 THEN
            v_units_remaining := v_item.adj_qty;
            FOR v_batch_rec IN
                SELECT id, current_quantity
                FROM public.stock_batches
                WHERE branch_id = v_clean_branch
                  AND product_id = v_item.prod_id
                  AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_item.b_raw))
                  AND current_quantity > 0
                ORDER BY expiry_date ASC, id ASC
                FOR UPDATE
            LOOP
                IF v_units_remaining <= 0 THEN EXIT; END IF;
                v_deduct_qty := LEAST(v_units_remaining, v_batch_rec.current_quantity);
                UPDATE public.stock_batches
                SET current_quantity = current_quantity - v_deduct_qty, updated_at = NOW()
                WHERE id = v_batch_rec.id
                RETURNING current_quantity INTO v_closing_stock;

                INSERT INTO public.stock_ledger (
                    idempotency_key, operation_type, reference_no, product_id, batch_number,
                    quantity_delta, qty_in, qty_out, closing_balance,
                    branch_id, terminal_id, user_id, created_at
                ) VALUES (
                    p_idempotency_key, 'ADJUSTMENT_VOID', v_clean_entry, v_item.prod_id, v_item.b_raw,
                    -v_deduct_qty, 0, v_deduct_qty, COALESCE(v_closing_stock, 0),
                    v_clean_branch, v_clean_term, 'Admin', NOW()
                );
                v_units_remaining := v_units_remaining - v_deduct_qty;
            END LOOP;
        ELSIF v_item.adj_qty < 0 THEN
            SELECT id INTO v_existing_batch_id
            FROM public.stock_batches
            WHERE branch_id = v_clean_branch
              AND product_id = v_item.prod_id
              AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_item.b_raw))
            LIMIT 1
            FOR UPDATE;

            IF v_existing_batch_id IS NOT NULL THEN
                UPDATE public.stock_batches
                SET current_quantity = current_quantity + ABS(v_item.adj_qty), updated_at = NOW()
                WHERE id = v_existing_batch_id
                RETURNING current_quantity INTO v_closing_stock;
            ELSE
                v_batch_key := regexp_replace(v_clean_branch || '_' || v_item.prod_id || '_' || v_item.b_raw, '[^a-zA-Z0-9_-]', '_', 'g');
                INSERT INTO public.stock_batches (
                    id, product_id, batch_number, expiry_date, current_quantity, branch_id, terminal_id, updated_at
                ) VALUES (
                    v_batch_key, v_item.prod_id, v_item.b_raw, '--/--', ABS(v_item.adj_qty), v_clean_branch, v_clean_term, NOW()
                )
                ON CONFLICT (id) DO UPDATE SET
                    current_quantity = stock_batches.current_quantity + EXCLUDED.current_quantity, updated_at = NOW()
                RETURNING current_quantity INTO v_closing_stock;
            END IF;

            INSERT INTO public.stock_ledger (
                idempotency_key, operation_type, reference_no, product_id, batch_number,
                quantity_delta, qty_in, qty_out, closing_balance,
                branch_id, terminal_id, user_id, created_at
            ) VALUES (
                p_idempotency_key, 'ADJUSTMENT_VOID', v_clean_entry, v_item.prod_id, v_item.b_raw,
                ABS(v_item.adj_qty), ABS(v_item.adj_qty), 0, COALESCE(v_closing_stock, 0),
                v_clean_branch, v_clean_term, 'Admin', NOW()
            );
        END IF;
    END LOOP;

    v_response := jsonb_build_object(
        'success', true, 'entry_no', v_clean_entry, 'branch_id', v_clean_branch,
        'is_deleted', 1, 'updated_at', v_new_updated_at,
        'message', 'Stock adjustment voided successfully'
    );

    IF p_idempotency_key IS NOT NULL AND p_idempotency_key <> '' THEN
        INSERT INTO public.idempotency_keys (
            idempotency_key, branch_id, terminal_id, operation_type, reference_no, response_payload, created_at
        ) VALUES (
            p_idempotency_key, v_clean_branch, v_clean_term, 'ADJUSTMENT_VOID', v_clean_entry, v_response, NOW()
        ) ON CONFLICT (idempotency_key) DO NOTHING;
    END IF;
    RETURN v_response;
END;
$$;

-- 14f. fn_void_stock_write_off_atomic
CREATE OR REPLACE FUNCTION public.fn_void_stock_write_off_atomic(
    p_id TEXT,
    p_branch_id TEXT,
    p_terminal_id TEXT,
    p_idempotency_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_clean_id TEXT;
    v_clean_branch TEXT;
    v_clean_term TEXT;
    v_wo_rec RECORD;
    v_closing_stock INT;
    v_response JSONB;
BEGIN
    v_clean_id := TRIM(COALESCE(p_id, ''));
    v_clean_branch := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_clean_term := TRIM(COALESCE(p_terminal_id, 'POS-01'));

    SELECT * INTO v_wo_rec FROM public.stock_write_offs WHERE id = v_clean_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'reason', 'NOT_FOUND', 'message', 'Write-off not found: ' || v_clean_id);
    END IF;
    IF COALESCE(v_wo_rec.is_deleted, 0) = 1 THEN
        RETURN jsonb_build_object('success', true, 'id', v_clean_id, 'is_deleted', 1, 'message', 'Write-off already voided');
    END IF;

    UPDATE public.stock_write_offs SET is_deleted = 1, updated_at = NOW() WHERE id = v_clean_id;

    UPDATE public.stock_batches
    SET current_quantity = current_quantity + COALESCE(v_wo_rec.quantity, 0), updated_at = NOW()
    WHERE branch_id = v_clean_branch
      AND product_id = v_wo_rec.product_id
      AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_wo_rec.batch_number))
    RETURNING current_quantity INTO v_closing_stock;

    INSERT INTO public.stock_ledger (
        idempotency_key, operation_type, reference_no, product_id, batch_number,
        quantity_delta, qty_in, qty_out, closing_balance,
        branch_id, terminal_id, user_id, created_at
    ) VALUES (
        p_idempotency_key, 'WRITE_OFF_VOID', v_clean_id, v_wo_rec.product_id, v_wo_rec.batch_number,
        COALESCE(v_wo_rec.quantity, 0), COALESCE(v_wo_rec.quantity, 0), 0, COALESCE(v_closing_stock, 0),
        v_clean_branch, v_clean_term, 'Admin', NOW()
    );

    v_response := jsonb_build_object('success', true, 'id', v_clean_id, 'is_deleted', 1, 'message', 'Write-off voided successfully');
    RETURN v_response;
END;
$$;

-- -------------------------------------------------------------------------
-- 15. PRODUCT MERGE RPC: fn_merge_products
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_merge_products(
    p_keep_product_id TEXT,
    p_delete_product_id TEXT,
    p_branch_id TEXT DEFAULT 'MAIN_STORE',
    p_terminal_id TEXT DEFAULT 'POS-01'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_keep_id TEXT := TRIM(COALESCE(p_keep_product_id, ''));
    v_del_id TEXT := TRIM(COALESCE(p_delete_product_id, ''));
    v_branch TEXT := TRIM(COALESCE(p_branch_id, 'MAIN_STORE'));
    v_del_batch RECORD;
    v_keep_batch_id TEXT;
BEGIN
    IF v_keep_id = '' OR v_del_id = '' OR v_keep_id = v_del_id THEN
        RETURN jsonb_build_object('success', false, 'message', 'Invalid keep or delete product ID');
    END IF;

    FOR v_del_batch IN
        SELECT * FROM public.stock_batches WHERE product_id = v_del_id FOR UPDATE
    LOOP
        SELECT id INTO v_keep_batch_id
        FROM public.stock_batches
        WHERE branch_id = COALESCE(v_del_batch.branch_id, v_branch)
          AND product_id = v_keep_id
          AND LOWER(TRIM(batch_number)) = LOWER(TRIM(v_del_batch.batch_number))
        LIMIT 1
        FOR UPDATE;

        IF v_keep_batch_id IS NOT NULL THEN
            UPDATE public.stock_batches
            SET current_quantity = current_quantity + COALESCE(v_del_batch.current_quantity, 0),
                updated_at = NOW()
            WHERE id = v_keep_batch_id;
            DELETE FROM public.stock_batches WHERE id = v_del_batch.id;
        ELSE
            UPDATE public.stock_batches
            SET product_id = v_keep_id, updated_at = NOW()
            WHERE id = v_del_batch.id;
        END IF;
    END LOOP;

    UPDATE public.sales_items SET product_id = v_keep_id WHERE product_id = v_del_id;
    UPDATE public.purchase_items SET product_id = v_keep_id WHERE product_id = v_del_id;
    UPDATE public.sales_return_items SET product_id = v_keep_id WHERE product_id = v_del_id;
    UPDATE public.purchase_return_items SET product_id = v_keep_id WHERE product_id = v_del_id;
    UPDATE public.stock_adjustment_items SET product_id = v_keep_id WHERE product_id = v_del_id;
    UPDATE public.stock_write_offs SET product_id = v_keep_id WHERE product_id = v_del_id;
    UPDATE public.stock_ledger SET product_id = v_keep_id WHERE product_id = v_del_id;

    DELETE FROM public.product_master WHERE id = v_del_id;

    RETURN jsonb_build_object(
        'success', true,
        'keep_product_id', v_keep_id,
        'deleted_product_id', v_del_id,
        'message', 'Products merged atomically on server'
    );
END;
$$;

-- -------------------------------------------------------------------------
-- 16. STOCK RECONCILIATION RPC: fn_reconcile_branch_stock_from_ledger
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_reconcile_branch_stock_from_ledger(
    p_branch_id TEXT DEFAULT 'MAIN_STORE'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_reconciled_count INT := 0;
    v_rec RECORD;
BEGIN
    FOR v_rec IN
        SELECT product_id, LOWER(TRIM(batch_number)) AS b_norm, SUM(quantity_delta) as calculated_stock
        FROM public.stock_ledger
        WHERE branch_id = p_branch_id
        GROUP BY product_id, LOWER(TRIM(batch_number))
    LOOP
        UPDATE public.stock_batches
        SET current_quantity = GREATEST(0, v_rec.calculated_stock),
            updated_at = NOW()
        WHERE branch_id = p_branch_id
          AND product_id = v_rec.product_id
          AND LOWER(TRIM(batch_number)) = v_rec.b_norm;

        v_reconciled_count := v_reconciled_count + 1;
    END LOOP;

    RETURN jsonb_build_object(
        'success', true,
        'branch_id', p_branch_id,
        'batches_reconciled', v_reconciled_count
    );
END;
$$;

-- -------------------------------------------------------------------------
-- 17. SECURE REALTIME PUBLICATION & PERMISSIONS
-- -------------------------------------------------------------------------
DO $$
DECLARE
    tbl text;
    realtime_tables text[] := ARRAY[
        'stock_batches', 'stock_ledger', 'sales_invoices', 'sales_items',
        'purchase_entries', 'purchase_items', 'sales_return_invoices',
        'sales_return_items', 'purchase_return_entries', 'purchase_return_items',
        'stock_adjustments', 'stock_adjustment_items', 'stock_write_offs'
    ];
BEGIN
    FOR i IN 1..array_length(realtime_tables, 1) LOOP
        tbl := realtime_tables[i];
        EXECUTE format('ALTER TABLE public.%I REPLICA IDENTITY FULL;', tbl);
        IF NOT EXISTS (
            SELECT 1 FROM pg_publication_tables
            WHERE pubname = 'supabase_realtime' AND tablename = tbl
        ) THEN
            EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I;', tbl);
        END IF;
    END LOOP;
END $$;

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL TABLES IN SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO anon, authenticated, service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';
