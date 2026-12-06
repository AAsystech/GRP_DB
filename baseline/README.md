# Approved baseline

`schema.sql` is a byte-for-byte copy of the approved workspace export (`schema_neon_production.sql`). Its SHA-256 is `163ada722f51b7810469dfd91e1e66830bce6279b98e6c3dce12d4c0aca4df98`. Do not edit it.

The export is a PostgreSQL 17.12 schema-only dump produced by pg_dump 18.3. It contains Neon role ownership/default grants and psql-only `\restrict` directives. For disposable local PostgreSQL, `scripts/derive_portable_baseline.py` removes those environment-specific statements, pg_dump session directives, the schema creation statement (the bootstrap creates it owned by `grp_migration`), and extension comments (the local admin bootstrap installs the extensions). It retains business DDL, extensions, constraints, indexes, views, and identity/sequence definitions. Review the derivation rules before changing them.
