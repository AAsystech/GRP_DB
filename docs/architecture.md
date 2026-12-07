# GRP_DB architecture and ownership

GRP_DB owns relational schema, approved DDL changes, migration history, database role/grant policy, schema snapshots, synthetic reference data and recovery lifecycle documentation. GRP_AIENGINE owns business rules and canonical shared context; it must not create schema automatically or create a competing migration stream.

The owner-approved sole starting baseline for future DB development is `baseline/schema.sql` (SHA-256 `163ada722f51b7810469dfd91e1e66830bce6279b98e6c3dce12d4c0aca4df98`). The older snapshot documented in `docs/schema-source/README.md` is historical and superseded; do not reconcile or use it for application development. Hosted schema compatibility and reference-data completeness remain unverified. Local DEV-01 uses PostgreSQL 17.6 and Liquibase Community 4.31.1; hosted database state, extension support and production access policy remain outside this validation. The approved local changesets and transformation are recorded in the GRP-004 spec and baseline documentation.

Generated shared context under `docs/shared/context/` is synchronized from AIENGINE. Do not edit it directly.
