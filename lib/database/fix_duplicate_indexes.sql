-- fix_duplicate_indexes.sql
-- Purpose: remove indexes that are exact copies of another index on the same table
-- (they only slow down saves and use space). Safe to run more than once.
-- Never touches primary keys, unique indexes, or indexes that back a constraint.
--
-- STEP 1 (read-only): list duplicate groups. If this returns no rows, you are done.
SELECT tablename, array_agg(indexname ORDER BY indexname) AS identical_indexes
FROM (
  SELECT schemaname, tablename, indexname,
         regexp_replace(indexdef, 'INDEX \S+ ON', 'INDEX ON') AS shape
  FROM pg_indexes WHERE schemaname = 'public'
) s
GROUP BY schemaname, tablename, shape
HAVING count(*) > 1;

-- STEP 2: drop the extra copies, keeping the alphabetically-first one in each group.
DO $$
DECLARE r record; dropped int := 0;
BEGIN
  FOR r IN
    SELECT i.indexname FROM (
      SELECT indexname, indexdef,
             row_number() OVER (PARTITION BY tablename, regexp_replace(indexdef, 'INDEX \S+ ON', 'INDEX ON')
                                ORDER BY indexname) AS rn
      FROM pg_indexes WHERE schemaname = 'public'
    ) i
    WHERE i.rn > 1
      AND i.indexdef NOT ILIKE 'CREATE UNIQUE%'
      AND NOT EXISTS (SELECT 1 FROM pg_constraint c
                      JOIN pg_class ic ON ic.oid = c.conindid
                      WHERE ic.relname = i.indexname)
  LOOP
    EXECUTE format('DROP INDEX IF EXISTS public.%I', r.indexname);
    dropped := dropped + 1;
    RAISE NOTICE 'Dropped duplicate index %', r.indexname;
  END LOOP;
  RAISE NOTICE 'Duplicate indexes dropped: %', dropped;
END $$;

-- STEP 3 (check): must return no rows now.
SELECT tablename, array_agg(indexname) AS still_duplicated
FROM (
  SELECT tablename, indexname,
         regexp_replace(indexdef, 'INDEX \S+ ON', 'INDEX ON') AS shape
  FROM pg_indexes WHERE schemaname = 'public' AND indexdef NOT ILIKE 'CREATE UNIQUE%'
) s
GROUP BY tablename, shape HAVING count(*) > 1;
