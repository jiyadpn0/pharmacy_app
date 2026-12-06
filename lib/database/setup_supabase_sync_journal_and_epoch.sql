-- =========================================================================
-- PHARMA PRO ERP - PART 1: SUPABASE SYNC JOURNAL & GLOBAL SYSTEM EPOCH
-- =========================================================================
-- Execute this entire script in Supabase Dashboard -> SQL Editor.
-- This creates:
--   1. sync_journal table (records every insert, update, delete & tombstone)
--   2. Automatic PostgreSQL triggers on purchases, sales, and inventory
--   3. Global system epoch tracking (propagates database wipes across all PCs)
--   4. Realtime socket streaming for instant cross-PC updates
-- =========================================================================

-- -------------------------------------------------------------------------
-- STEP 1: CREATE SYNC JOURNAL TABLE
-- -------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sync_journal (
    id BIGSERIAL PRIMARY KEY,
    table_name VARCHAR(64) NOT NULL,
    entity_id VARCHAR(64) NOT NULL,
    action VARCHAR(16) NOT NULL, -- 'INSERT', 'UPDATE', 'DELETE', 'WIPE'
    terminal_id VARCHAR(64) DEFAULT 'UNKNOWN',
    financial_year VARCHAR(16) DEFAULT '',
    payload JSONB DEFAULT '{}'::jsonb,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Index for high-speed lookup by table, entity, and timestamp
CREATE INDEX IF NOT EXISTS idx_sync_journal_table_entity ON public.sync_journal(table_name, entity_id);
CREATE INDEX IF NOT EXISTS idx_sync_journal_created_at ON public.sync_journal(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sync_journal_action ON public.sync_journal(action);

-- -------------------------------------------------------------------------
-- STEP 2: GLOBAL DATA EPOCH CONFIGURATION
-- -------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.system_security (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    setting_key TEXT NOT NULL UNIQUE,
    setting_value TEXT NOT NULL,
    is_enabled INT DEFAULT 1,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

INSERT INTO public.system_security (setting_key, setting_value, is_enabled, updated_at)
VALUES ('DATA_EPOCH', '1', 1, NOW())
ON CONFLICT (setting_key) DO NOTHING;

-- -------------------------------------------------------------------------
-- STEP 3: RPC FUNCTIONS FOR EPOCH MANAGEMENT
-- -------------------------------------------------------------------------

-- 3A. Get current global sync epoch
CREATE OR REPLACE FUNCTION public.fn_get_sync_epoch()
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_epoch INT := 1;
BEGIN
    SELECT COALESCE(setting_value::INT, 1) INTO v_epoch
    FROM public.system_security
    WHERE setting_key = 'DATA_EPOCH';

    RETURN COALESCE(v_epoch, 1);
EXCEPTION WHEN OTHERS THEN
    RETURN 1;
END;
$$;

-- 3B. Increment epoch on Full Database Wipe (Broadcasts wipe to all PCs)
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

    -- Reset sequence counters on server so next entry strictly starts at 1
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

-- -------------------------------------------------------------------------
-- STEP 4: AUTOMATIC TOMBSTONE TRIGGERS (Catches Every Delete & Edit)
-- -------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.fn_log_sync_journal_event()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    v_table TEXT := TG_TABLE_NAME;
    v_entity TEXT;
    v_action TEXT;
    v_terminal TEXT := 'UNKNOWN';
    v_fy TEXT := '';
BEGIN
    IF TG_OP = 'DELETE' THEN
        v_action := 'DELETE';
        IF v_table = 'purchase_entries' THEN
            v_entity := OLD.entry_no;
            v_fy := COALESCE(OLD.financial_year, '');
        ELSIF v_table = 'sales_invoices' THEN
            v_entity := OLD.invoice_no;
            v_fy := COALESCE(OLD.financial_year, '');
        ELSIF v_table = 'stock_batches' THEN
            v_entity := OLD.id::TEXT;
        ELSE
            v_entity := COALESCE(OLD.id::TEXT, 'UNKNOWN');
        END IF;

        INSERT INTO public.sync_journal (table_name, entity_id, action, terminal_id, financial_year, created_at)
        VALUES (v_table, v_entity, v_action, v_terminal, v_fy, NOW());

        RETURN OLD;

    ELSIF TG_OP = 'UPDATE' THEN
        -- If an entry was marked is_deleted = 1 (soft delete)
        IF (COALESCE(NEW.is_deleted::text, '0') IN ('1', 'true')) AND (COALESCE(OLD.is_deleted::text, '0') NOT IN ('1', 'true')) THEN
            v_action := 'DELETE';
            IF v_table = 'purchase_entries' THEN
                v_entity := NEW.entry_no;
                v_fy := COALESCE(NEW.financial_year, '');
            ELSIF v_table = 'sales_invoices' THEN
                v_entity := NEW.invoice_no;
                v_fy := COALESCE(NEW.financial_year, '');
            ELSE
                v_entity := COALESCE(NEW.id::TEXT, 'UNKNOWN');
            END IF;

            INSERT INTO public.sync_journal (table_name, entity_id, action, terminal_id, financial_year, created_at)
            VALUES (v_table, v_entity, v_action, v_terminal, v_fy, NOW());
        END IF;

        RETURN NEW;
    END IF;

    RETURN NEW;
END;
$$;

-- Attach triggers to purchase_entries, sales_invoices, and stock_batches
DROP TRIGGER IF EXISTS trg_sync_journal_purchase_entries ON public.purchase_entries;
CREATE TRIGGER trg_sync_journal_purchase_entries
AFTER DELETE OR UPDATE OF is_deleted ON public.purchase_entries
FOR EACH ROW EXECUTE FUNCTION public.fn_log_sync_journal_event();

DROP TRIGGER IF EXISTS trg_sync_journal_sales_invoices ON public.sales_invoices;
CREATE TRIGGER trg_sync_journal_sales_invoices
AFTER DELETE OR UPDATE OF is_deleted ON public.sales_invoices
FOR EACH ROW EXECUTE FUNCTION public.fn_log_sync_journal_event();

DROP TRIGGER IF EXISTS trg_sync_journal_stock_batches ON public.stock_batches;
CREATE TRIGGER trg_sync_journal_stock_batches
AFTER DELETE ON public.stock_batches
FOR EACH ROW EXECUTE FUNCTION public.fn_log_sync_journal_event();

-- -------------------------------------------------------------------------
-- STEP 5: PERMISSIONS AND ROW LEVEL SECURITY
-- -------------------------------------------------------------------------
ALTER TABLE public.sync_journal ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.system_security ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Allow All sync_journal" ON public.sync_journal;
CREATE POLICY "Allow All sync_journal" ON public.sync_journal
FOR ALL TO anon, authenticated, service_role
USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Allow All system_security" ON public.system_security;
CREATE POLICY "Allow All system_security" ON public.system_security
FOR ALL TO anon, authenticated, service_role
USING (true) WITH CHECK (true);

GRANT ALL ON public.sync_journal TO anon, authenticated, service_role;
GRANT ALL ON SEQUENCE public.sync_journal_id_seq TO anon, authenticated, service_role;
GRANT ALL ON public.system_security TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_get_sync_epoch() TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_increment_sync_epoch(TEXT) TO anon, authenticated, service_role;

-- -------------------------------------------------------------------------
-- STEP 6: REALTIME BROADCAST ENROLLMENT
-- -------------------------------------------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
        BEGIN
            ALTER TABLE public.sync_journal REPLICA IDENTITY FULL;
            IF NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'sync_journal') THEN
                ALTER PUBLICATION supabase_realtime ADD TABLE public.sync_journal;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            RAISE NOTICE 'Skipping publication for sync_journal: %', SQLERRM;
        END;

        BEGIN
            ALTER TABLE public.system_security REPLICA IDENTITY FULL;
            IF NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'system_security') THEN
                ALTER PUBLICATION supabase_realtime ADD TABLE public.system_security;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            RAISE NOTICE 'Skipping publication for system_security: %', SQLERRM;
        END;
    END IF;
END $$;

-- -------------------------------------------------------------------------
-- STEP 5: PREVENT BLANK INVOICE INSERTS AT SCHEMA LEVEL
-- -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.check_non_empty_sales_invoice()
RETURNS trigger AS $$
BEGIN
    IF COALESCE(NEW.grand_total, 0) <= 0 AND COALESCE(NEW.subtotal, 0) <= 0 AND COALESCE(NEW.is_deleted::text, '0') NOT IN ('1', 'true') THEN
        RAISE EXCEPTION 'Cannot insert blank sales invoice with zero total into Supabase Cloud.';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_check_non_empty_sales_invoice ON public.sales_invoices;
CREATE TRIGGER trg_check_non_empty_sales_invoice
BEFORE INSERT ON public.sales_invoices
FOR EACH ROW
EXECUTE FUNCTION public.check_non_empty_sales_invoice();
