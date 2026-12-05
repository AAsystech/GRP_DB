# GRP_DB architecture and ownership

GRP_DB owns relational schema, approved DDL changes, migration history, database role/grant policy, schema snapshots, synthetic reference data and recovery lifecycle documentation. GRP_AIENGINE owns business rules and canonical shared context; it must not create schema automatically or create a competing migration stream.

The supplied PostgreSQL schema-only dump is evidence for design review, not an approved baseline. The architecture direction proposes PostgreSQL and Liquibase-owned changes, but version/edition compatibility, extension availability, access model, migration strategy and cloud are not validated or selected here. GRP-001 adds no migrations or database runtime configuration.

Generated shared context under `docs/shared/context/` is synchronized from AIENGINE. Do not edit it directly.
