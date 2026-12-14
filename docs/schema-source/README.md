# Supplied schema provenance and handling

Current incremental identity implementation evidence is recorded in [GRP-010 administrator-created citizen accounts](GRP-010-administrator-citizen-provisioning.md). It does not alter the approved baseline artifact.

## Current development authority

The project owner has since approved `GRP_DB/baseline/schema.sql` as the sole starting baseline for future database development. It is the unmodified 43,073-byte workspace export with SHA-256 `163ada722f51b7810469dfd91e1e66830bce6279b98e6c3dce12d4c0aca4df98`. The older `_reference/schema.sql` record below is retained as historical evidence only; it is superseded and must not be compared, reconciled, or used for GRP-004 development. The hosted branch match remains owner-confirmed and was not independently checked.

The source artifact is `_reference/schema.sql` in the workspace (not automatically copied into this repository). It is UTF-16 with BOM, 75,478 original bytes, decoded 1,360 logical lines, and SHA-256 `9e1a273c6d7355522f60b97ca818a02814fa8a8cfbc251d2127b632fe27bc9e4`. Header identifies PostgreSQL 17.8 and pg_dump 18.3; schema `grp`; extensions `pg_trgm` and `pgcrypto`; 20 tables; 9 inline constraints and 52 separate `ADD CONSTRAINT` statements. Original-byte checksum is distinct from any normalized/transcoded copy.

The project owner confirms this dump is a snapshot of the existing PostgreSQL database. This confirmation does not establish that a deployed database matches it, approve the dump as migration input, authorize extensions or roles, or make its defaults/enums government business policy. Before any approved baseline, compare the actual database to this snapshot and inspect migration history. Preserve existing data and compatible objects; use reviewed incremental migrations only. Review schema ownership, identity/password fields, role mappings, audit completeness, attachment storage, status transitions, data minimization, grants, extensions, portability and migration/rollback. Do not run this dump against a database or include realistic data without separate task authorization.
