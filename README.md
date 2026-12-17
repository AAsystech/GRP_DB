# GRP_DB

GRP_DB owns FixZup's PostgreSQL schema, Liquibase migrations, reference data and database access. This branch introduces a fresh consolidated baseline. Do not apply it to an existing database with the previous migration history; hosted deployment requires a separately approved migration strategy.

## Local initialization

Requirements: Windows PowerShell, local Docker Desktop/Compose, Python 3.11+ and PostgreSQL/Liquibase images named in `docker-compose.yml`. Configure `.env` by copying `.env.example` and replacing local-only password placeholders. The standard application database is `grp_dev`; `grp_dev_legacy` is the separately preserved prior database. Initialization creates `grp_dev` if needed and never resets an existing database. The default local host port is 55435. The source dump and Neon are not required.

```powershell
Copy-Item .env.example .env
# Edit .env and supply local-only passwords.
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-checkpoint.txt
$env:PATH = "$(Resolve-Path .venv\Scripts);$env:PATH"
$env:GRP_ADMIN_EMAIL = 'admin@fixzup.test'
.\scripts\local-db.ps1 -Action init
.\scripts\local-db.ps1 -Action verify
```

Set the administrator email appropriate to each environment; no password is created. Runtime authentication belongs in the backend. The local command checks Docker's local context and the expected Compose container, volume and loopback port. It never resets a database. Repeated initialization checks administrator identity and does not reapply the seed. A database whose existing application schemas do not match the tracked baseline is rejected. Configure the network and credentials for hosted environments separately; do not use this local lifecycle against hosted PostgreSQL.

Native LangGraph tables are initialized via the official `PostgresSaver.setup()` with migration credentials, separate from Liquibase. Upgrade the pinned checkpoint package deliberately and run its setup again with migration credentials. Runtime access cannot alter tables. GRP_DB pins patched checkpoint packages for initialization and enables strict MessagePack deserialization. GRP_AIENGINE still pins an incompatible older LangGraph version; Stage 2 must coordinate its upgrade and verify application compatibility before deployment.

## Scope and limitations

The canonical seed provides 4 user types, 22 roles, 7 departments, 2 countries, 118,133 source geographic units and 126 active administratively provisioned employees. It excludes historical citizens and grievances. All 126 employee jurisdictions are mapped to owner-confirmed work areas in the original hierarchy. Assignments must still be checked for employee activity and applicability in backend code. The backend must verify task/activity/attachment ticket consistency transactionally, enforce authorization, and use lease tokens to reject stale AI workers.

See [schema](docs/schema.md), [relationships](docs/erd.md), [seed](docs/seed.md) and [backend handoff](docs/backend-handoff.md). The read-only shared context mirror records prior architecture and is superseded for database design by this repository's consolidated schema.

## Troubleshooting and tests

Check the local Docker context and port binding if target validation fails. A failure never triggers an automatic reset. If `grp_dev` contains an incompatible schema or Liquibase history, stop and decide a separate migration or a separately authorized reset. Use the migration connection string in `GRP_MIGRATION_DSN`, with credentials supplied by environment, to run `python tests/test_seed_safety.py`, `python tests/test_seed_data.py`, `python tests/test_seed_jurisdictions.py`, `python tests/test_schema_catalog.py`, `python tests/test_consolidated.py`, `python tests/test_integrity_constraints.py`, `python tests/test_worker_claim_concurrency.py` and `python tests/test_checkpoint_smoke.py`; use `GRP_RUNTIME_DSN` with runtime credentials for `python tests/test_runtime_security.py`. Tests use synthetic records and clean them up. Checkpoint smoke tests require framework setup.

To explicitly delete only the validated local `grp_dev` database, first stop its connections, then run `.\scripts\reset-local-database.ps1 -Target grp_dev -ConfirmReset`. This is destructive; it does not run during initialization. Run initialization afterward to create a new database. For future schema changes add a new changeset to the master changelog, never edit an applied changeset, and test on a fresh isolated database and an appropriate populated upgrade fixture.

For isolated automated verification, `-Project grpverify<12 lowercase hexadecimal digits>` selects a separate Compose project. Use a unique local port and an isolated repository copy; the normal developer command defaults to `grp-ready`.

`tests/test_seed_data.py` and `tests/test_seed_jurisdictions.py` describe the initial seed and should run only against a fresh test database. `tests/test_repeat_initialization.py` is restricted to a disposable `grpverify` project and checks that a synthetic ticket and a deactivated employee survive initialization.
