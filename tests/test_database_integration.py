"""Run against the disposable local DB with GRP_TEST_DATABASE_URL set."""
import os
import unittest

import psycopg


DATABASE_URL = os.getenv("GRP_TEST_DATABASE_URL")
MIGRATION_DATABASE_URL = os.getenv("GRP_MIGRATION_TEST_DATABASE_URL")


@unittest.skipUnless(DATABASE_URL, "set GRP_TEST_DATABASE_URL to the disposable local DB")
class DatabaseIntegrationTests(unittest.TestCase):
    def connect(self):
        return psycopg.connect(DATABASE_URL)

    def test_baseline_objects_extensions_and_liquibase_history(self):
        with self.connect() as connection, connection.cursor() as cur:
            cur.execute("SELECT current_setting('server_version_num')::int")
            self.assertGreaterEqual(cur.fetchone()[0], 170000)
            cur.execute("SELECT count(*) FROM pg_tables WHERE schemaname='grp'")
            self.assertEqual(cur.fetchone()[0], 22)
            cur.execute("SELECT count(*) FROM pg_views WHERE schemaname='grp'")
            self.assertEqual(cur.fetchone()[0], 3)
            cur.execute("SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='grp'")
            self.assertEqual(cur.fetchone()[0], 66)
            cur.execute("SELECT count(*) FILTER (WHERE contype='f'), count(*) FILTER (WHERE contype='u'), count(*) FILTER (WHERE contype='c'), count(*) FILTER (WHERE contype='p') FROM pg_constraint WHERE connamespace='grp'::regnamespace")
            foreign_keys, unique_constraints, check_constraints, primary_keys = cur.fetchone()
            self.assertGreater(foreign_keys, 0)
            self.assertGreater(unique_constraints, 0)
            self.assertGreater(check_constraints, 0)
            self.assertEqual(primary_keys, 22)
            cur.execute("SELECT confrelid='grp.departments'::regclass FROM pg_constraint WHERE conrelid='grp.tickets'::regclass AND conname='tickets_department_id_fkey'")
            self.assertTrue(cur.fetchone()[0])
            cur.execute("SELECT count(*) FROM pg_indexes WHERE schemaname='grp' AND indexname LIKE 'idx_%'")
            self.assertEqual(cur.fetchone()[0], 12)
            cur.execute("SELECT count(*) FROM pg_attribute a WHERE a.attrelid='grp.countries'::regclass AND a.attidentity <> ''")
            self.assertEqual(cur.fetchone()[0], 1)
            cur.execute("SELECT count(*) FROM pg_sequences WHERE schemaname='grp'")
            self.assertEqual(cur.fetchone()[0], 18)
            cur.execute("SELECT extname FROM pg_extension WHERE extname IN ('pg_trgm','pgcrypto') ORDER BY extname")
            self.assertEqual([row[0] for row in cur.fetchall()], ["pg_trgm", "pgcrypto"])
            cur.execute("SELECT to_regclass('grp.alembic_version')")
            self.assertIsNotNone(cur.fetchone()[0])
        if not MIGRATION_DATABASE_URL:
            self.skipTest("set GRP_MIGRATION_TEST_DATABASE_URL to verify Liquibase tracking tables")
        with psycopg.connect(MIGRATION_DATABASE_URL) as migration_connection:
            with migration_connection.cursor() as cur:
                cur.execute("SELECT to_regclass('liquibase.databasechangelog'), to_regclass('liquibase.databasechangeloglock')")
                self.assertTrue(all(cur.fetchone()))
                cur.execute("SELECT count(*) FROM liquibase.databasechangelog")
                self.assertEqual(cur.fetchone()[0], 2)

    def test_app_role_read_only_parameterized_queries_and_transactions(self):
        with self.connect() as connection, connection.cursor() as cur:
            cur.execute("SELECT %s::text", ("synthetic-parameter",))
            self.assertEqual(cur.fetchone()[0], "synthetic-parameter")
            cur.execute("SELECT count(*) FROM grp.tickets")
            self.assertGreaterEqual(cur.fetchone()[0], 0)
            cur.execute("SELECT has_table_privilege(current_user, 'grp.tickets', 'INSERT')")
            self.assertFalse(cur.fetchone()[0])
            cur.execute("CREATE TEMP TABLE tx_probe(value text)")
            cur.execute("INSERT INTO tx_probe VALUES (%s)", ("committed",))
            connection.commit()
            cur.execute("INSERT INTO tx_probe VALUES (%s)", ("rolled-back",))
            connection.rollback()
            cur.execute("SELECT array_agg(value) FROM tx_probe")
            self.assertEqual(cur.fetchone()[0], ["committed"])


if __name__ == "__main__":
    unittest.main()
