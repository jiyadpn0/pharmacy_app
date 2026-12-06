-- ============================================================================
-- SUPABASE POSTGRESQL NUMERIC MAXIMUM SEQUENCE & ATOMIC ALLOCATION FIX
-- 1. Ensures is_deleted column exists across all transaction tables
-- 2. Eliminates Terminal / Module prefixes and enforces pure integer numbering (1, 2, 3...)
-- 3. Removes terminal-based composite constraints
-- 4. Enforces strict uniqueness per financial year and pure numeric entry_no
-- 5. Provides Pre-Save Cloud Atomic Sequence Lock via allocate_entry_sequence(p_table, p_fy)
-- ============================================================================

-- 1. ENSURE IS_DELETED COLUMN EXISTS ON ALL TRANSACTION TABLES
ALTER TABLE IF EXISTS public.sales_invoices ADD COLUMN IF NOT EXISTS is_deleted INT DEFAULT 0;
ALTER TABLE IF EXISTS public.purchase_entries ADD COLUMN IF NOT EXISTS is_deleted INT DEFAULT 0;
ALTER TABLE IF EXISTS public.sales_return_invoices ADD COLUMN IF NOT EXISTS is_deleted INT DEFAULT 0;
ALTER TABLE IF EXISTS public.purchase_return_entries ADD COLUMN IF NOT EXISTS is_deleted INT DEFAULT 0;
ALTER TABLE IF EXISTS public.stock_adjustments ADD COLUMN IF NOT EXISTS is_deleted INT DEFAULT 0;

-- 2. REMOVE LEGACY TERMINAL-BASED CONSTRAINTS IF PRESENT
ALTER TABLE public.sales_invoices DROP CONSTRAINT IF EXISTS uq_sales_invoices_entry_terminal;
ALTER TABLE public.purchase_entries DROP CONSTRAINT IF EXISTS uq_purchase_entries_entry_terminal;
ALTER TABLE public.sales_return_invoices DROP CONSTRAINT IF EXISTS uq_sales_return_invoices_entry_terminal;
ALTER TABLE public.purchase_return_entries DROP CONSTRAINT IF EXISTS uq_purchase_return_entries_entry_terminal;
ALTER TABLE public.stock_adjustments DROP CONSTRAINT IF EXISTS uq_stock_adjustments_entry_terminal;

-- 3. ENFORCE STRICT PURE NUMERIC UNIQUENESS PER FINANCIAL YEAR
CREATE UNIQUE INDEX IF NOT EXISTS uq_sales_invoices_fy_entry_pure
ON public.sales_invoices (financial_year, (entry_no::INTEGER))
WHERE (COALESCE(is_deleted::text, '0') NOT IN ('1', 'true'));

CREATE UNIQUE INDEX IF NOT EXISTS uq_purchase_entries_fy_entry_pure
ON public.purchase_entries (financial_year, (entry_no::INTEGER))
WHERE (COALESCE(is_deleted::text, '0') NOT IN ('1', 'true'));

CREATE UNIQUE INDEX IF NOT EXISTS uq_sales_return_invoices_fy_entry_pure
ON public.sales_return_invoices (financial_year, (entry_no::INTEGER))
WHERE (COALESCE(is_deleted::text, '0') NOT IN ('1', 'true'));

CREATE UNIQUE INDEX IF NOT EXISTS uq_purchase_return_entries_fy_entry_pure
ON public.purchase_return_entries (financial_year, (entry_no::INTEGER))
WHERE (COALESCE(is_deleted::text, '0') NOT IN ('1', 'true'));

CREATE UNIQUE INDEX IF NOT EXISTS uq_stock_adjustments_fy_entry_pure
ON public.stock_adjustments (financial_year, (entry_no::INTEGER))
WHERE (COALESCE(is_deleted::text, '0') NOT IN ('1', 'true'));

-- 4. CLOUD VOUCHER SEQUENCES TRACKING TABLE
CREATE TABLE IF NOT EXISTS public.voucher_sequences (
    voucher_type TEXT NOT NULL,
    financial_year TEXT NOT NULL,
    last_sequence INT NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ DEFAULT NOW(),
    PRIMARY KEY (voucher_type, financial_year)
);

CREATE INDEX IF NOT EXISTS idx_voucher_sequences_lookup
ON public.voucher_sequences(voucher_type, financial_year);

GRANT ALL ON TABLE public.voucher_sequences TO anon, authenticated, service_role;

-- 5. ATOMIC POSTGRESQL SEQUENCE ALLOCATOR (allocate_entry_sequence)
DROP FUNCTION IF EXISTS public.allocate_entry_sequence(TEXT, TEXT, TEXT) CASCADE;
DROP FUNCTION IF EXISTS public.allocate_entry_sequence(TEXT, TEXT) CASCADE;

CREATE OR REPLACE FUNCTION public.allocate_entry_sequence(
    p_table TEXT,
    p_fy TEXT
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_last_seq INT := 0;
    v_max_existing INT := 0;
    v_next INT := 0;
BEGIN
    INSERT INTO public.voucher_sequences (voucher_type, financial_year, last_sequence, updated_at)
    VALUES (p_table, p_fy, 0, NOW())
    ON CONFLICT (voucher_type, financial_year) DO NOTHING;

    SELECT last_sequence INTO v_last_seq
    FROM public.voucher_sequences
    WHERE voucher_type = p_table AND financial_year = p_fy
    FOR UPDATE;

    IF v_last_seq IS NULL THEN v_last_seq := 0; END IF;

    EXECUTE format('SELECT COALESCE(MAX(CAST(entry_no AS INTEGER)), 0) FROM public.%I WHERE financial_year = %L AND entry_no ~ %L AND (COALESCE(is_deleted::text, %L) NOT IN (%L, %L))',
                   p_table, p_fy, '^[0-9]+$', '0', '1', 'true') INTO v_max_existing;

    IF v_max_existing IS NULL THEN v_max_existing := 0; END IF;

    v_next := GREATEST(v_last_seq, v_max_existing) + 1;

    UPDATE public.voucher_sequences
    SET last_sequence = v_next, updated_at = NOW()
    WHERE voucher_type = p_table AND financial_year = p_fy;

    RETURN v_next;
END;
$$;

GRANT EXECUTE ON FUNCTION public.allocate_entry_sequence(TEXT, TEXT) TO anon, authenticated, service_role;
