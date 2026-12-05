# GRP_DB architecture and ownership

GRP_DB owns relational schema, approved DDL changes, migration history, database role/grant policy, schema snapshots, synthetic reference data and recovery lifecycle documentation. GRP_AIENGINE owns business rules and canonical shared context; it must not create schema automatically or create a competing migration stream.

The project owner confirms the supplied PostgreSQL schema-only dump is a snapshot of the existing database, not a proposed greenfield design. Its deployed compatibility and reference-data completeness remain unverified. Preserve existing data and compatible objects. Before an approved Liquibase baseline, validate the actual database against the snapshot and inspect existing migration history; make only reviewed incremental changes. The architecture direction proposes PostgreSQL and Liquibase-owned changes, but version/edition compatibility, extension availability, access model and cloud are not validated or selected here. GRP-001 added no migrations or database runtime configuration; future DB work requires a separate approved feature task.

Generated shared context under `docs/shared/context/` is synchronized from AIENGINE. Do not edit it directly.
