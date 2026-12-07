-- =====================================================================
-- Lock the update-policy table (SAFE to run now; does not affect billing/sync)
-- Before: anyone with the public key could rewrite app_versions.download_url
-- and make every counter download and run an attacker's program.
-- After:  clients can only READ it; only you (dashboard / service_role) can write.
-- =====================================================================
BEGIN;

ALTER TABLE public.app_versions ENABLE ROW LEVEL SECURITY;

-- Drop every policy that allows writing (the "Allow All" ones)
DO $$
DECLARE p record;
BEGIN
  FOR p IN SELECT policyname FROM pg_policies
           WHERE schemaname = 'public' AND tablename = 'app_versions'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.app_versions', p.policyname);
  END LOOP;
END $$;

CREATE POLICY "app_versions read only" ON public.app_versions
  FOR SELECT TO anon, authenticated USING (true);

REVOKE ALL ON public.app_versions FROM anon, authenticated;
GRANT SELECT ON public.app_versions TO anon, authenticated;
GRANT ALL ON public.app_versions TO service_role;

COMMIT;

-- Verify: should list only the SELECT policy
SELECT policyname, cmd, roles FROM pg_policies
WHERE schemaname = 'public' AND tablename = 'app_versions';
