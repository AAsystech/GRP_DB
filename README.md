# GRP_DB
Government Resource Planning PostgreSQL database schema, Liquibase migrations, reference data and database lifecycle management.

## Repository foundation
GRP_DB owns database schema, migrations, access policies and recovery lifecycle. GRP_AIENGINE owns business requirements and shared system context; GRP_UI owns client experience. Read `AGENTS.md` and generated `docs/shared/context/` before work.

## GRP-004 local database

`baseline/schema.sql` is a byte-for-byte copy of the approved Neon export, SHA-256 `163ada722f51b7810469dfd91e1e66830bce6279b98e6c3dce12d4c0aca4df98`. It is the sole starting baseline for future DB development; historical references to the earlier `schema.sql` remain unchanged. The raw export is never executed through Liquibase. `scripts/derive_portable_baseline.py` verifies its checksum and removes only documented Neon ownership/default-grant, psql, session, schema-bootstrap and extension-comment statements for local use.

Copy `.env.example` to `.env`, replace all three local passwords with random values, and run `./scripts/local-db.ps1 -Action migrate`. PostgreSQL 17.6 runs on `127.0.0.1:5433` by default; the current local installation uses the configured `POSTGRES_HOST_PORT` (55435). The script verifies the local Compose container, project directory, named volume, loopback port and database identity. Before migration it makes a custom-format database backup under ignored `.tmp/backups/` and restores a copy into a disposable database to verify it. It temporarily grants database CREATE to the separate `grp_migration` role only if needed and revokes its temporary grant afterward. A forced termination can interrupt cleanup: verify the role if the script is killed. Protect backups as sensitive data and manage their retention; database-level backups do not include cluster-wide role credentials. `-Action verify` validates the Liquibase changelog; `-Action preview` displays SQL; `-Action stop` stops the container while retaining its volume. Liquibase 4.31.1 tracks migrations in `liquibase.DATABASECHANGELOG` and `liquibase.DATABASECHANGELOGLOCK`. `grp_migration` owns and migrates the `grp` schema; `grp_app` receives only explicitly granted access. Integration checks are in `tests/`.

The provisioning account uses the local container's `grp_admin` database role via the container's local socket. Database, migration and application roles remain separate. This workflow is deliberately limited to local Docker and `grp_dev`; other deployments need their own reviewed provisioning and backup/restore process. Hosted Neon is not targeted.

Stop application writes before migrating: `pg_dump` is a consistent snapshot, but writes committed after that snapshot would not be present in the backup if a restore became necessary. Restore rehearsals use a separate temporary database; they never overwrite `grp_dev`. Database backups do not cover cluster roles or external files, and the backup directory is ignored by Git but is not automatically encrypted or access-managed.

The project owner confirms Neon production, staging and development share this schema; that remains owner-provided information, not independently verified database state. No Neon access, remote migration, production data or credentials are in scope. Verify synchronized context from the workspace root with `python GRP_AIENGINE/scripts/sync_context.py --check`.

Run scripts/test-adoption.ps1 to simulate and verify the approved baseline on a second disposable database. scripts/test-incompatible-schema.ps1 confirms an incompatible schema stops before Liquibase records the baseline. scripts/test-liquibase.ps1 applies and rolls back a test-only changeset. Each isolated test database is removed in a inally block; the local development volume is retained.
