-- fix_realtime_enrollment.sql
-- Purpose: let every counter receive live "database reset" and "deleted record" notices.
-- The app subscribes to public.sync_journal (delete/wipe notices) and public.system_security
-- (data-epoch changes). If these two tables are not in the supabase_realtime publication,
-- the app logs a subscribe error for each. This script is safe to run more than once.
--
-- STEP 1 (read-only): see what is enrolled now.
SELECT tablename FROM pg_publication_tables
WHERE pubname = 'supabase_realtime' AND tablename IN ('sync_journal', 'system_security');

-- STEP 2: enrol both tables. system_security holds only epoch counters (no secrets);
-- the existing "Allow All" policies already govern who can read it.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class WHERE relname = 'sync_journal' AND relnamespace = 'public'::regnamespace) THEN
    ALTER TABLE public.sync_journal REPLICA IDENTITY FULL;
    IF NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'sync_journal') THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.sync_journal;
    END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class WHERE relname = 'system_security' AND relnamespace = 'public'::regnamespace) THEN
    ALTER TABLE public.system_security REPLICA IDENTITY FULL;
    IF NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND tablename = 'system_security') THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.system_security;
    END IF;
  END IF;
END $$;

-- STEP 3 (check): must return 2 rows.
SELECT tablename FROM pg_publication_tables
WHERE pubname = 'supabase_realtime' AND tablename IN ('sync_journal', 'system_security');
