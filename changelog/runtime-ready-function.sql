CREATE OR REPLACE FUNCTION grp.runtime_migration_ready() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE found_count integer;
BEGIN
  EXECUTE 'SELECT count(DISTINCT id) FROM liquibase.databasechangelog WHERE (id, author) IN (($1, $2), ($3, $4), ($5, $6))'
    INTO found_count
    USING 'GRP-004-baseline-neon-2026-12-05', 'GRP_DB',
          'GRP-004-app-read-access-2026-12-05', 'GRP_DB',
          'GRP-004-least-privilege-runtime-ready-2026-12-06', 'GRP_DB';
  RETURN found_count = 3;
END;
$$;
