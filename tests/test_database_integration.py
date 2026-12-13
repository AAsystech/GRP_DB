"""Run against the disposable local DB with GRP_TEST_DATABASE_URL set."""
import os
import unittest
from unittest.mock import patch

import psycopg
from scripts.check_app_permissions import verify as verify_app_permissions
from scripts.compare_schema import local_dsn, signature


DATABASE_URL = os.getenv("GRP_TEST_DATABASE_URL")
MIGRATION_DATABASE_URL = os.getenv("GRP_MIGRATION_TEST_DATABASE_URL")


class DatabaseIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        for label, url in (("GRP_TEST_DATABASE_URL", DATABASE_URL), ("GRP_MIGRATION_TEST_DATABASE_URL", MIGRATION_DATABASE_URL)):
            if not url:
                raise RuntimeError(f"{label} is required; integration tests never skip missing database configuration")
            try:
                local_dsn(url)
            except ValueError as exc:
                raise RuntimeError(f"{label} must target the intended local PostgreSQL database") from exc

    def connect(self):
        return psycopg.connect(local_dsn(DATABASE_URL))

    def test_baseline_objects_extensions_and_liquibase_history(self):
        with self.connect() as connection, connection.cursor() as cur:
            cur.execute("SELECT current_setting('server_version_num')::int")
            self.assertGreaterEqual(cur.fetchone()[0], 170000)
            cur.execute("SELECT count(*) FROM pg_tables WHERE schemaname='grp'")
            self.assertEqual(cur.fetchone()[0], 38)
            cur.execute("SELECT count(*) FROM pg_views WHERE schemaname='grp'")
            self.assertEqual(cur.fetchone()[0], 3)
            cur.execute("SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='grp'")
            self.assertGreater(cur.fetchone()[0], 66)
            cur.execute("SELECT count(*) FILTER (WHERE contype='f'), count(*) FILTER (WHERE contype='u'), count(*) FILTER (WHERE contype='c'), count(*) FILTER (WHERE contype='p') FROM pg_constraint WHERE connamespace='grp'::regnamespace")
            foreign_keys, unique_constraints, check_constraints, primary_keys = cur.fetchone()
            self.assertGreater(foreign_keys, 0)
            self.assertGreater(unique_constraints, 0)
            self.assertGreater(check_constraints, 0)
            self.assertEqual(primary_keys, 38)
            cur.execute("SELECT confrelid='grp.departments'::regclass FROM pg_constraint WHERE conrelid='grp.tickets'::regclass AND conname='tickets_department_id_fkey'")
            self.assertTrue(cur.fetchone()[0])
            cur.execute("SELECT count(*) FROM pg_indexes WHERE schemaname='grp' AND indexname LIKE 'idx_%'")
            self.assertEqual(cur.fetchone()[0], 12)
            cur.execute("SELECT count(*) FROM pg_attribute a WHERE a.attrelid='grp.countries'::regclass AND a.attidentity <> ''")
            self.assertEqual(cur.fetchone()[0], 1)
            cur.execute("SELECT count(*) FROM pg_sequences WHERE schemaname='grp'")
            self.assertEqual(cur.fetchone()[0], 27)
            cur.execute("SELECT extname FROM pg_extension WHERE extname IN ('pg_trgm','pgcrypto') ORDER BY extname")
            self.assertEqual([row[0] for row in cur.fetchall()], ["pg_trgm", "pgcrypto"])
            cur.execute("SELECT to_regclass('grp.alembic_version')")
            self.assertIsNotNone(cur.fetchone()[0])
        with psycopg.connect(local_dsn(MIGRATION_DATABASE_URL)) as migration_connection:
            with migration_connection.cursor() as cur:
                cur.execute("SELECT to_regclass('liquibase.databasechangelog'), to_regclass('liquibase.databasechangeloglock')")
                self.assertTrue(all(cur.fetchone()))
                cur.execute("SELECT count(*) FROM liquibase.databasechangelog")
                self.assertEqual(cur.fetchone()[0], 16)

    def test_app_role_read_only_parameterized_queries_and_transactions(self):
        with self.connect() as connection, connection.cursor() as cur:
            cur.execute("SELECT %s::text", ("synthetic-parameter",))
            self.assertEqual(cur.fetchone()[0], "synthetic-parameter")
            cur.execute("SELECT count(ticket_id) FROM grp.tickets")
            self.assertGreaterEqual(cur.fetchone()[0], 0)
            cur.execute("SELECT has_table_privilege(current_user, 'grp.tickets', 'INSERT')")
            self.assertFalse(cur.fetchone()[0])
            cur.execute("SELECT has_column_privilege(current_user, 'grp.tickets', 'address_text', 'SELECT')")
            self.assertFalse(cur.fetchone()[0])
            with self.assertRaises(psycopg.errors.InsufficientPrivilege):
                cur.execute("SELECT password_hash FROM grp.users LIMIT 0")
            connection.rollback()
            with self.assertRaises(psycopg.errors.InsufficientPrivilege):
                cur.execute("CREATE TABLE grp.app_schema_write_probe(id integer)")
            connection.rollback()
            cur.execute("CREATE TEMP TABLE tx_probe(value text)")
            cur.execute("INSERT INTO tx_probe VALUES (%s)", ("committed",))
            connection.commit()
            cur.execute("INSERT INTO tx_probe VALUES (%s)", ("rolled-back",))
            connection.rollback()
            cur.execute("SELECT array_agg(value) FROM tx_probe")
            self.assertEqual(cur.fetchone()[0], ["committed"])


class DatabaseConnectionSafetyTests(unittest.TestCase):
    def test_connection_target_query_overrides_are_rejected_before_connect(self):
        target_overrides = (
            "host=example.com",
            "hostaddr=203.0.113.10",
            "port=5432",
            "dbname=other_db",
            "database=other_db",
            "service=remote",
            "sslmode=disable",
        )
        for query in target_overrides:
            url = f"postgresql://u:p@127.0.0.1:5433/grp_dev?{query}"
            for validate_or_connect in (local_dsn, signature, verify_app_permissions):
                with self.subTest(query=query, validator=validate_or_connect.__name__), patch("psycopg.connect") as connect:
                    with self.assertRaises(ValueError):
                        validate_or_connect(url)
                    connect.assert_not_called()

    def test_postgres_target_environment_overrides_are_rejected_before_connect(self):
        target_overrides = (
            "PGHOST",
            "PGHOSTADDR",
            "PGPORT",
            "PGDATABASE",
            "PGSERVICE",
            "PGSERVICEFILE",
            "PGSYSCONFDIR",
            "PGLOADBALANCEHOSTS",
            "PGTARGETSESSIONATTRS",
        )
        url = "postgresql://u:p@127.0.0.1:5433/grp_dev"
        for setting in target_overrides:
            for validate_or_connect in (signature, verify_app_permissions):
                with self.subTest(setting=setting, validator=validate_or_connect.__name__), patch.dict(os.environ, {setting: "remote.example.com"}), patch("psycopg.connect") as connect:
                    with self.assertRaises(ValueError):
                        validate_or_connect(url)
                    connect.assert_not_called()

    def test_encoded_credentials_are_preserved_for_local_target(self):
        url = "postgresql://app:p%40ss%3Aword@127.0.0.1:5433/grp_dev"
        self.assertEqual(local_dsn(url), url)


if __name__ == "__main__":
    unittest.main()
