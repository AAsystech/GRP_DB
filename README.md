# GRP_DB
Government Resource Planning PostgreSQL database schema, Liquibase migrations, reference data and database lifecycle management.

## Repository foundation
GRP_DB owns database schema, migrations, access policies and recovery lifecycle. GRP_AIENGINE owns business requirements and shared system context; GRP_UI owns client experience. Read `AGENTS.md` and generated `docs/shared/context/` before work.

## GRP-004 local database

`baseline/schema.sql` is a byte-for-byte copy of the approved Neon export, SHA-256 `163ada722f51b7810469dfd91e1e66830bce6279b98e6c3dce12d4c0aca4df98`. It is the sole starting baseline for future DB development; historical references to the earlier `schema.sql` remain unchanged. The raw export is never executed through Liquibase. `scripts/derive_portable_baseline.py` verifies its checksum and removes only documented Neon ownership/default-grant, psql, session, schema-bootstrap and extension-comment statements for local use.

Copy `.env.example` to `.env`, replace all three local passwords with random values, and run `./scripts/local-db.ps1 -Action migrate`. PostgreSQL 17.6 runs on `127.0.0.1:5433` by default; change `POSTGRES_HOST_PORT` if the port is unavailable. `-Action verify` validates the Liquibase changelog; `-Action preview` displays the SQL Liquibase would execute; `-Action stop` stops the container while retaining its volume. The disposable database is synthetic. Liquibase 4.31.1 tracks migrations in `liquibase.DATABASECHANGELOG` and `liquibase.DATABASECHANGELOGLOCK`. `grp_migration` owns and migrates the `grp` schema; `grp_app` has read-only access. Integration checks are in `tests/`.

The project owner confirms Neon production, staging and development share this schema; that remains owner-provided information, not independently verified database state. No Neon access, remote migration, production data or credentials are in scope. Verify synchronized context from the workspace root with `python GRP_AIENGINE/scripts/sync_context.py --check`.

Run scripts/test-adoption.ps1 to simulate and verify the approved baseline on a second disposable database. scripts/test-incompatible-schema.ps1 confirms an incompatible schema stops before Liquibase records the baseline. scripts/test-liquibase.ps1 applies and rolls back a test-only changeset. Each isolated test database is removed in a inally block; the local development volume is retained.
