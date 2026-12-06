-- =========================================================================
-- PHARMA PRO ERP - SEQUENCE ALLOCATOR & EPOCH SYNC INDUSTRIAL FIX
-- =========================================================================
-- Run this in Supabase Dashboard -> SQL Editor (Click 'Run').
-- =========================================================================

-- DROP PREVIOUS VERSIONS FIRST TO PREVENT PARAMETER DEFAULT CONFLICTS
DROP FUNCTION IF EXISTS public.get_max_entry_sequence(TEXT, TEXT, TEXT) CASCADE;
DROP FUNCTION IF EXISTS public.allocate_entry_sequence(TEXT, TEXT, TEXT) CASCADE;
DROP FUNCTION IF EXISTS public.fn_increment_sync_epoch(TEXT) CASCADE;

-- 1. FIX fn_increment_sync_epoch (safe update with WHERE true)
CREATE OR REPLACE FUNCTION public.fn_increment_sync_epoch(p_reason TEXT DEFAULT 'DATABASE_WIPE')
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_current INT := 1;
    v_next INT := 2;
BEGIN
    SELECT COALESCE(setting_value::INT, 1) INTO v_current
    FROM public.system_security
    WHERE setting_key = 'DATA_EPOCH';

    v_next := COALESCE(v_current, 1) + 1;

    UPDATE public.system_security
    SET setting_value = v_next::TEXT, updated_at = NOW()
    WHERE setting_key = 'DATA_EPOCH';

    -- Reset sequence counters on server with WHERE true
    UPDATE public.voucher_sequences
    SET last_sequence = 0, updated_at = NOW()
    WHERE true;

    -- Record WIPE tombstone in sync journal
    INSERT INTO public.sync_journal (table_name, entity_id, action, terminal_id, payload, created_at)
    VALUES (
        'ALL',
        'SYSTEM_RESET',
        'WIPE',
        'SERVER',
        jsonb_build_object('reason', p_reason, 'epoch', v_next, 'wiped_at', NOW()),
        NOW()
    );

    RETURN v_next;
END;
$$;

-- 2. NUMERIC MAXIMUM ENTRY SEQUENCE CALCULATOR
CREATE OR REPLACE FUNCTION public.get_max_entry_sequence(
    p_table TEXT,
    p_fy TEXT,
    p_prefix TEXT DEFAULT ''
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    max_seq INT := 0;
BEGIN
    IF p_table = 'sales_invoices' THEN
        IF p_prefix IS NOT NULL AND p_prefix <> '' THEN
            SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(REPLACE(entry_no, p_prefix, '') FROM '[0-9]+$'), '') AS INT)), 0)
            INTO max_seq
            FROM public.sales_invoices
            WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy)
              AND entry_no LIKE p_prefix || '%';
        ELSE
            SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(entry_no FROM '^[0-9]+$'), '') AS INT)), 0)
            INTO max_seq
            FROM public.sales_invoices
            WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy);
        END IF;
    ELSIF p_table = 'purchase_entries' THEN
        IF p_prefix IS NOT NULL AND p_prefix <> '' THEN
            SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(REPLACE(entry_no, p_prefix, '') FROM '[0-9]+$'), '') AS INT)), 0)
            INTO max_seq
            FROM public.purchase_entries
            WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy)
              AND entry_no LIKE p_prefix || '%';
        ELSE
            SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(entry_no FROM '^[0-9]+$'), '') AS INT)), 0)
            INTO max_seq
            FROM public.purchase_entries
            WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy);
        END IF;
    ELSIF p_table = 'sales_return_invoices' THEN
        SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(entry_no FROM '^[0-9]+$'), '') AS INT)), 0)
        INTO max_seq
        FROM public.sales_return_invoices
        WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy);
    ELSIF p_table = 'purchase_return_entries' THEN
        SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(entry_no FROM '^[0-9]+$'), '') AS INT)), 0)
        INTO max_seq
        FROM public.purchase_return_entries
        WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy);
    ELSIF p_table = 'stock_adjustments' THEN
        SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(entry_no FROM '^[0-9]+$'), '') AS INT)), 0)
        INTO max_seq
        FROM public.stock_adjustments
        WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy);
    ELSIF p_table = 'stock_write_offs' THEN
        SELECT COALESCE(MAX(CAST(NULLIF(SUBSTRING(id FROM '^[0-9]+$'), '') AS INT)), 0)
        INTO max_seq
        FROM public.stock_write_offs
        WHERE (p_fy IS NULL OR p_fy = '' OR financial_year = p_fy);
    END IF;

    -- Strip out corrupted numbers >= 1000000 (e.g. 2026284)
    IF max_seq >= 1000000 THEN
        max_seq := 0;
    END IF;

    RETURN max_seq;
END;
$$;

-- 3. CLEAN ATOMIC SEQUENCE ALLOCATOR
CREATE OR REPLACE FUNCTION public.allocate_entry_sequence(
    p_table TEXT,
    p_fy TEXT,
    p_prefix TEXT DEFAULT ''
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_voucher_key TEXT;
    v_last_seq INT := 0;
    v_max_existing INT := 0;
    v_allocated INT := 0;
    v_clean_fy TEXT := COALESCE(p_fy, '');
    v_clean_prefix TEXT := COALESCE(p_prefix, '');
BEGIN
    SET LOCAL lock_timeout = '3s';
    v_voucher_key := p_table || CASE WHEN v_clean_prefix <> '' THEN '_' || v_clean_prefix ELSE '' END;

    -- Ensure row exists for this voucher type and FY
    INSERT INTO public.voucher_sequences (voucher_type, financial_year, last_sequence, updated_at)
    VALUES (v_voucher_key, v_clean_fy, 0, NOW())
    ON CONFLICT (voucher_type, financial_year) DO NOTHING;

    -- Acquire exclusive row lock
    SELECT last_sequence INTO v_last_seq
    FROM public.voucher_sequences
    WHERE voucher_type = v_voucher_key AND financial_year = v_clean_fy
    FOR UPDATE;

    IF v_last_seq IS NULL THEN
        v_last_seq := 0;
    END IF;

    -- Check true maximum committed in target table
    v_max_existing := public.get_max_entry_sequence(p_table, v_clean_fy, v_clean_prefix);
    IF v_max_existing IS NULL THEN
        v_max_existing := 0;
    END IF;

    -- Sequence alignment:
    -- If last_sequence is corrupted (e.g. >= 1000000), reset it to max existing
    IF v_last_seq >= 1000000 THEN
        v_last_seq := v_max_existing;
    END IF;

    -- Atomic sequence increment guarantee:
    -- Never regress v_last_seq if v_max_existing is smaller (e.g. when concurrent saves haven't committed rows yet).
    v_allocated := GREATEST(v_last_seq, v_max_existing) + 1;

    -- Update sequence table atomically with the newly allocated sequence
    UPDATE public.voucher_sequences
    SET last_sequence = v_allocated, updated_at = NOW()
    WHERE voucher_type = v_voucher_key AND financial_year = v_clean_fy;

    RETURN v_allocated;
END;
$$;

-- 4. CLEAN UP CORRUPTED SEQUENCES IN TABLE NOW
TRUNCATE TABLE public.voucher_sequences;

-- 5. PERMISSIONS
GRANT ALL ON TABLE public.voucher_sequences TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_max_entry_sequence(TEXT, TEXT, TEXT) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.allocate_entry_sequence(TEXT, TEXT, TEXT) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_increment_sync_epoch(TEXT) TO anon, authenticated, service_role;
