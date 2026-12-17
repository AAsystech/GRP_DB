# GRP_DB consolidation: final verification

Verification was performed on two isolated clean copies of the proposed working-tree contents, each with its own local Docker project, database and virtual environment. The final copy contained neither the original Neon dump nor CSV seed files and did not use the private archive or an existing database during initialization. The archive was accessed separately for source-data comparison. `grp_dev`, hosted databases, GRP_AIENGINE and GRP_UI were not modified. No commit, push, merge or Git-history rewrite was performed.

## Actual database and seed results

The final clean database contained 16 `grp` application tables, one `grp_audit` table, and the four expected LangGraph framework tables. Liquibase bookkeeping is separate. Catalog inspection found 37 application foreign keys, 24 check constraints, 17 primary keys, 13 unique constraints, 51 indexes, and no application functions or non-internal triggers.

| Entity | Expected | Actual |
|---|---:|---:|
| User types | 4 | 4 |
| Roles/designations | 22 | 22 |
| Departments | 7 | 7 |
| Countries | 2 | 2 |
| Geographic units | 118133 | 118133 |
| Government employees | 126 | 126 |
| Active, administratively verified employees with jurisdiction | 126 | 126 |
| Initial administrators | 1 | 1 |
| Citizens / vendors | 0 / 0 | 0 / 0 |
| Tickets, assignments, activities, attachments, plans, tasks, AI runs, agent executions, challenges and sessions | 0 each | 0 each |
| Audit events / checkpoints after test cleanup | 0 / 0 | 0 / 0 |

All 126 employee department, designation and jurisdiction mappings are populated; none lack an official email. Jurisdictions are 75 local bodies, 36 sub-districts, 12 districts and 3 state units. The owner-confirmed example IDs are documented in `seed.md`. Source comparisons found zero mismatches in the four user types, 22 role IDs and codes, seven department IDs, names and codes, and 126 employee IDs, role/department links and approved directory fields. Field-by-field comparison of the original source to the reference v2 database found zero differences in all 118,133 geography records and both countries; deterministic database-to-database checksums confirmed exact equality with the clean copy. Canonical seed file hashes matched across the original proposed content and clean copy.

Targeted source comparison found zero historical citizen phone/email values and zero source password hashes in the canonical seed. `test_seed_safety.py` checks the allowed seed tables and official directory columns and the absence of the original dump and CSVs. This is targeted verification, not a proof that arbitrary secrets can never be present in future changes. The source owner authorized the employee directory data in the seed.

## Test results

| Test or command | Actual result |
|---|---|
| Install exact checkpoint dependencies in fresh virtual environment | Pass, exit 0; `pip check` exit 0 |
| Clean-copy `local-db.ps1 -Action init -Project grpverify...` | Pass, exit 0; four changesets, administrator bootstrap, checkpoint setup and seed validation |
| Clean-copy `local-db.ps1 -Action verify` | Pass, exit 0; Liquibase reports up to date |
| Liquibase `validate`, `update`, `status`, `update-sql` | Pass, exit 0; update-sql was run on the initialized clean database |
| Repeat initialization | Pass, exit 0; an inactive employee and every field of a synthetic citizen, ticket, assignment, activity and session remained unchanged |
| `test_seed_safety.py`, `test_seed_data.py`, `test_seed_jurisdictions.py` | Pass, exit 0 |
| `test_schema_catalog.py` | Pass, exit 0; all application tables and documented columns, types, nullability, defaults, identity columns, 37 foreign-key definitions, check counts, documented index keys, principal partial-index predicates, seed sequences and ER entity/relationship pairs checked |
| `test_consolidated.py`, `test_integrity_constraints.py` | Pass, exit 0; synthetic records rolled back |
| `test_worker_claim_concurrency.py` | Pass, exit 0; competing connections tested with `FOR UPDATE SKIP LOCKED` and a lease |
| `test_checkpoint_smoke.py` | Pass, exit 0 for migration and application credentials; write, reconnect, read and cleanup |
| `test_runtime_security.py` | Pass, exit 0; application DDL, audit update/delete and checkpoint migration-ledger access rejected |
| `git diff --check`, Python compilation | Pass, exit 0 |
| Reset without explicit confirmation | Rejected as intended; destructive reset was not run |

The original 28 requested functional database scenarios were exercised by these tests: citizen and independent official accounts; normalized login uniqueness; role/type compatibility; challenges and sessions; immediate ticket creation, categorization and location; employee eligibility and assignment before login; active-assignment uniqueness and historical snapshots; activity and attachments; versioned plans and tasks; AI run creation, claiming, retry, lease recovery and stale-token rejection; hierarchical executions; checkpoint recovery; audit insertion and mutation denial; and seed repeat safety. Claim, replay and stale-token scenarios validate the required SQL transaction patterns; they do not constitute tests of the future GRP_AIENGINE implementation. All synthetic rows were removed or rolled back. One later compilation invocation initially failed because PowerShell did not expand a wildcard; the corrected explicit file list compiled successfully. A disposable cleanup attempt initially failed its label-template check, and the corrected label check and cleanup succeeded.

The catalog/documentation test compares actual column definitions and foreign keys to `docs/schema.md`, verifies the ER diagram includes each actual foreign-key table pair, checks all 21 explicitly named index keys and key partial predicates, and exercises every documented check-constraint category with invalid synthetic values. The schema deliberately relies on a backend transaction to ensure a task referenced by an activity or attachment belongs to the same ticket; this is documented in the schema and Stage 2 handoff.

## Acceptance criteria

| Criterion | Status | Evidence |
|---|---|---|
| AC-01 | Pass | Consolidated 17-table schema applied; catalog and integrity tests pass. Backend-only cross-ticket checks remain a Stage 2 responsibility. |
| AC-02 | Pass | Actual catalog: 16 `grp`, 1 `grp_audit`. |
| AC-03 | Pass | Official checkpoint setup and runtime write/read/recovery pass locally. |
| AC-04 | Pass | Four clean baseline changesets; no old chain in active master. |
| AC-05 | Pass | One canonical application seed. |
| AC-06 | Pass | Obsolete working-tree seed/CSV copies removed after restricted backup verification; Git history exposure remains. |
| AC-07?AC-08 | Pass | 126 employees and one administrator in clean database. |
| AC-09?AC-10 | Pass | Zero initial citizens/grievances; 126 active, administratively verified employees. |
| AC-11?AC-12 | Pass | Source comparisons and jurisdiction tests pass for all 126. |
| AC-13?AC-14 | Pass | 118133 geography rows and both countries match source-validated reference. |
| AC-15 | Pass | Actual catalog and synthetic integrity tests pass as described above. |
| AC-16 | Pass | Complete documented initialization succeeded in a second isolated clean copy. |
| AC-17 | Pass | Repeat initialization retained existing synthetic operational rows and inactive employee without change. |
| AC-18 | Pass | The 28 database scenarios pass at SQL/test-pattern level; future backend integration is not claimed. |
| AC-19 | Pass | Runtime DDL, audit and checkpoint-ledger restrictions tested; runtime checkpoint recovery works. |
| AC-20 | Pass for approved seed scope | Authorized directory columns only; targeted source contact/hash comparisons found no matches. Future changes still require review. |
| AC-21?AC-22 | Pass | README and AGENTS updated; schema and ER catalog comparisons pass. The shared mirror is identified as historical where superseded. |
| AC-23 | Pass for active working tree | Obsolete active migration, seed, CSV and script files removed. Historical shared context and Git history remain. |
| AC-24?AC-25 | Pass | Related repositories clean; no commit, push, merge, hosted deployment or original grp_dev change. |

## Checkpoint package and remaining decisions

GRP_DB now pins `langgraph-checkpoint==4.3.0`, `langgraph-checkpoint-postgres==3.3.0` and `psycopg[binary]==3.3.10`, with `LANGGRAPH_STRICT_MSGPACK=true` during setup and smoke tests. The pinned versions are outside the affected ranges of the reviewed checkpoint advisories, including GHSA-wwqv-p2pp-99h5, GHSA-fjqc-hq36-qh5p, GHSA-47pj-3jcm-6whg and GHSA-6hmw-9432-67qq; PyPI metadata showed no package advisories for those versions at review time. This is not a complete transitive vulnerability audit or production approval. The existing GRP_AIENGINE `langgraph==0.2.60` requires checkpoint `<3`, so it cannot use this set unchanged. A candidate including `langgraph==1.2.16` resolves under Python 3.12 against the other current backend dependency pins when psycopg is updated, but backend runtime/API compatibility has not been tested. See `backend-handoff.md` and `security.md`.

Task-to-ticket consistency for activity and attachment task references, identity ownership and replay handling, authorization, and lease-token guarded updates must be implemented and tested in the Stage 2 backend. Current database tests demonstrate SQL patterns only. Hosted migration history remains unverified; any environment that must retain old operational data requires a separately approved migration strategy. The old private source and seed remain in existing Git history and need separately authorized remediation.

The cleanup removed the old baseline, obsolete changelogs, CSVs, private dump, superseded scripts, fixtures and schema-source documents. The clean baseline, canonical seed, lifecycle scripts, tests and documentation were added or updated. Exact working-tree status follows.

## Git status

```text
## feature/GRP-005-citizen-identity-profile...origin/feature/GRP-005-citizen-identity-profile
 M .gitignore
 M AGENTS.md
 M README.md
 D baseline/README.md
 D baseline/schema.sql
 M bootstrap/init-roles.sh
 D changelog/account-activation.sql
 D changelog/administrator-citizen-provisioning.sql
 D changelog/administrator-staff-provisioning.sql
 D changelog/application-access-roles.sql
 D changelog/application-admin-dashboard.sql
 D changelog/application-role-correction.sql
 D changelog/assignment-candidate-type-fix.sql
 D changelog/audit-event-metadata.sql
 D changelog/auth-security.sql
 D changelog/citizen-email-verification.sql
 D changelog/citizen-identity-access.sql
 D changelog/citizen-profile-update.sql
 D changelog/consolidated-geography-schema.sql
 D changelog/country-phone-code-export-normalization.sql
 M changelog/db.changelog-master.yaml
 D changelog/first-admin-bootstrap.sql
 D changelog/first-admin-system-user.sql
 D changelog/geography-integrity.sql
 D changelog/grievance-ai-workflow.sql
 D changelog/grievance-intake.sql
 D changelog/grievance-worker.sql
 D changelog/identity-foundation.sql
 D changelog/legacy-seed-reconciliation-fields.sql
 D changelog/legacy-user-reconciliation.sql
 D changelog/local-seed-controls.sql
 D changelog/runtime-ready-function.sql
 D changelog/rural-address.sql
 D changelog/seed-geography.sql
 D changelog/seed-merge.sql
 D changelog/seed-staging.sql
 D changelog/single-submit-grievance.sql
 D changelog/staff-and-audit.sql
 D changelog/staff-progress.sql
 D changelog/staff-workflow.sql
 D changelog/supervisor-assignment-access.sql
 D changelog/supervisor-routing.sql
 D changelog/system-role-grants.sql
 M docker-compose.yml
 M docs/architecture.md
 D docs/schema-source/GRP-005-identity-impact.md
 D docs/schema-source/GRP-005-local-implementation.md
 D docs/schema-source/GRP-010-administrator-citizen-provisioning.md
 D docs/schema-source/GRP-012-local-workflow-implementation.md
 D docs/schema-source/README.md
 D docs/schema-source/application-gap-review-2026-12-12.md
 D docs/schema-source/b1-audit-function-design.md
 D docs/schema-source/consolidated-seed-and-reset.md
 D docs/schema-source/later-batches-sql-design.md
 D docs/schema-source/target-architecture-design.md
 D docs/schema-source/target-er-diagrams.md
 M docs/security.md
 M liquibase.properties.example
 D scripts/advance-persistent-synthetic-work.py
 D scripts/apply-consolidated-seed.py
 D scripts/build-consolidated-seed.py
 D scripts/check-existing-baseline.ps1
 D scripts/check_app_permissions.py
 D scripts/compare_schema.py
 D scripts/derive_portable_baseline.py
 D scripts/finalize-local-database.ps1
 D scripts/inspect-seed.py
 M scripts/local-db.ps1
 M scripts/reset-local-database.ps1
 D scripts/test-adoption.ps1
 D scripts/test-baseline-atomicity.ps1
 D scripts/test-citizen-flow.py
 D scripts/test-fresh-liquibase.ps1
 D scripts/test-geography-api.py
 D scripts/test-identity-upgrade.ps1
 D scripts/test-incompatible-schema.ps1
 D scripts/test-liquibase.ps1
 D scripts/test-local-db-failfast.ps1
 D scripts/test-persistent-synthetic-workflow.py
 D scripts/test-populated-upgrade.ps1
 D scripts/test-provisioning.ps1
 D scripts/test-schema-equivalence.ps1
 D scripts/test-seed-conflict.ps1
 D scripts/test-seed-idempotency.ps1
 D scripts/verify-persistent-synthetic-workflow.py
 D scripts/verify-seed.py
 D seed/README.md
 D seed/countries.csv
 D seed/departments.csv
 D seed/emp_roles.csv
 D seed/issue_categories.csv
 D seed/manifest.json
 D seed/neon-seed-full.sql
 D seed/org_units.csv
 M seed/seed.sql
 D seed/sys_user_roles.csv
 D seed/user_type.csv
 D tests/rollback-changelog.yaml
 D tests/test_baseline.py
 D tests/test_database_integration.py
?? .gitattributes
?? changelog/001-initial-schema.sql
?? changelog/002-indexes-constraints.sql
?? changelog/003-database-access.sql
?? docs/backend-handoff.md
?? docs/consolidation-report.md
?? docs/erd.md
?? docs/schema.md
?? docs/seed.md
?? requirements-checkpoint.txt
?? scripts/bootstrap-admin.py
?? scripts/init-checkpoints.py
?? scripts/validate-seed.py
?? tests/test_checkpoint_smoke.py
?? tests/test_consolidated.py
?? tests/test_integrity_constraints.py
?? tests/test_repeat_initialization.py
?? tests/test_runtime_security.py
?? tests/test_schema_catalog.py
?? tests/test_seed_data.py
?? tests/test_seed_jurisdictions.py
?? tests/test_seed_safety.py
?? tests/test_worker_claim_concurrency.py
```
