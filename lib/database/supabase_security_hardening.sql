-- =====================================================================
-- PharmaPro ERP - Supabase check + hardening (run in Supabase SQL Editor)
-- Review every part before running. Take a backup first.
--
-- PART 1  read-only diagnostics ........ SAFE, run any time
-- PART 2  schema gaps .................. SAFE, run existing scripts (see notes)
-- PART 3  real RLS (per branch) ........ BREAKS current terminals until the
--                                         app signs in with Supabase Auth.
--                                         Do NOT run until the app is updated.
-- =====================================================================


-- ---------------------------------------------------------------------
-- PART 1: DIAGNOSTICS (read-only)
-- ---------------------------------------------------------------------

-- 1a. Tables, RLS on/off, and policy count
SELECT c.relname AS table_name,
       c.relrowsecurity AS rls_enabled,
       (SELECT count(*) FROM pg_policies p
         WHERE p.schemaname = 'public' AND p.tablename = c.relname) AS policies
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r'
ORDER BY c.relname;

-- 1b. Wide-open policies (anything using "true" is open to everyone)
SELECT tablename, policyname, roles, cmd, qual, with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND (qual = 'true' OR with_check = 'true');

-- 1c. Functions that run with owner rights (review each one)
SELECT p.proname, p.prosecdef AS security_definer, p.proconfig AS settings
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.prosecdef;

-- 1d. Tables the app expects that are missing in your project
WITH expected(t) AS (VALUES
 ('batch_master'),('pharmacy_email_accounts'),('order_confirmations'),
 ('order_confirmation_items'),('edit_history_logs'),('monthly_closing_balances'),
 ('system_security'),('system_audit_logs'),('hsn_master'),('ProductMappings'),
 ('pending_deletions'),('sales_invoices'),('sales_items'),('patients'),
 ('purchase_entries'),('purchase_items'),('stock_batches'),('product_master'))
SELECT e.t AS missing_table
FROM expected e
LEFT JOIN information_schema.tables i
  ON i.table_schema = 'public' AND i.table_name = e.t
WHERE i.table_name IS NULL;

-- 1e. Which public tables have a branch_id column (needed for Part 3)
SELECT table_name,
       bool_or(column_name = 'branch_id') AS has_branch_id
FROM information_schema.columns
WHERE table_schema = 'public'
GROUP BY table_name
ORDER BY table_name;


-- ---------------------------------------------------------------------
-- PART 2: SCHEMA GAPS (missing tables / columns)
-- ---------------------------------------------------------------------
-- Do not hand-write these. The repo already has idempotent scripts that add
-- every table and column the app needs. Run them in this order in the SQL
-- Editor (each uses IF NOT EXISTS / ADD COLUMN IF NOT EXISTS):
--   1. lib/database/stock_convergence_master.sql
--   2. lib/database/setup_supabase_v4.2.3_update.sql
--   3. lib/database/setup_supabase_sync_journal_and_epoch.sql
-- Then re-run PART 1d. It should return zero rows.


-- ---------------------------------------------------------------------
-- PART 3: REAL RLS - per-branch access  (RUN ONLY AFTER APP UPDATE)
-- ---------------------------------------------------------------------
-- Prerequisites:
--   * App signs in via Supabase Auth (one user per pharmacy/terminal).
--   * Each user has app_metadata.branch_id set to its store id, e.g.
--     'MAIN_STORE' (set via the Auth admin API or dashboard, NOT user-editable).
--
-- Result: only signed-in users can read/write, and only rows for their branch.
-- Tables without a branch_id column are limited to signed-in users.

BEGIN;

CREATE OR REPLACE FUNCTION public.current_branch_id()
RETURNS text
LANGUAGE sql STABLE
AS $$
  SELECT auth.jwt() -> 'app_metadata' ->> 'branch_id'
$$;

DO $$
DECLARE
  p record;
  t record;
  has_branch boolean;
BEGIN
  FOR p IN SELECT schemaname, tablename, policyname
           FROM pg_policies WHERE schemaname = 'public'
  LOOP
    EXECUTE format('DROP POLICY %I ON %I.%I', p.policyname, p.schemaname, p.tablename);
  END LOOP;

  FOR t IN
    SELECT c.relname AS tbl
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind = 'r'
  LOOP
    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = t.tbl
        AND column_name = 'branch_id'
    ) INTO has_branch;

    IF has_branch THEN
      EXECUTE format(
        'CREATE POLICY branch_isolation ON public.%I
           FOR ALL TO authenticated
           USING (branch_id = public.current_branch_id())
           WITH CHECK (branch_id = public.current_branch_id())', t.tbl);
    ELSE
      EXECUTE format(
        'CREATE POLICY authenticated_only ON public.%I
           FOR ALL TO authenticated
           USING (public.current_branch_id() IS NOT NULL)
           WITH CHECK (public.current_branch_id() IS NOT NULL)', t.tbl);
    END IF;
  END LOOP;
END $$;

-- Remove the anonymous role's access completely
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon;
-- Functions are executable by PUBLIC by default, and anon inherits PUBLIC, so revoke from PUBLIC too.
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon;

-- Make sure signed-in users keep what the app needs
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT ALL ON ALL TABLES    IN SCHEMA public TO authenticated;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO authenticated, service_role;

-- Update-policy table: everyone may read it (update check), nobody but the owner may write it
DO $$
BEGIN
  IF to_regclass('public.app_versions') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "app_versions read only" ON public.app_versions';
    EXECUTE 'CREATE POLICY "app_versions read only" ON public.app_versions FOR SELECT TO anon, authenticated USING (true)';
    EXECUTE 'GRANT SELECT ON public.app_versions TO anon';
    EXECUTE 'REVOKE INSERT, UPDATE, DELETE ON public.app_versions FROM anon, authenticated';
  END IF;
END $$;

-- Lockdown marker: the app's embedded setup script and the setup_*.sql bootstrap scripts
-- check for this table and refuse to re-create "Allow All Access" / GRANT ALL to anon.
CREATE TABLE IF NOT EXISTS public._security_lockdown (
  locked_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO public._security_lockdown SELECT now() WHERE NOT EXISTS (SELECT 1 FROM public._security_lockdown);
ALTER TABLE public._security_lockdown ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public._security_lockdown FROM anon, authenticated;

COMMIT;

-- After running: rotate the publishable key in Project Settings > API Keys,
-- and remove the hardcoded default from lib/services/server_config_service.dart.
-- Roll back plan: re-run lib/database/setup_supabase_speed_optimizations.sql
-- (it recreates the "Allow All Access" policies and anon grants).
