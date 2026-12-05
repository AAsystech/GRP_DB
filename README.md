# GRP_DB
Government Resource Planning PostgreSQL database schema, Liquibase migrations, reference data and database lifecycle management.

## Repository foundation
GRP_DB owns database schema, migrations, access policies and recovery lifecycle. GRP_AIENGINE owns business requirements and shared system context; GRP_UI owns client experience. Read `AGENTS.md` and generated `docs/shared/context/` before work. The project owner confirms the supplied SQL is a snapshot of the existing database, not an approved migration or business policy; deployed compatibility remains unverified. No migration tooling, schema changes, database commands or runtime dependencies are initialized. Use synthetic data; never access production or secrets. Verify synchronized context from the workspace root with `python GRP_AIENGINE/scripts/sync_context.py --check`.
