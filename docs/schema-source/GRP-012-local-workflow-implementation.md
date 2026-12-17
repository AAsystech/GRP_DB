# GRP-012 local workflow schema implementation

Checkpoint: 2026-12-15. This record documents the existing local `grp_dev` workflow schema checkpoint; it does not authorize hosted changes or claim that the citizen milestone has passed acceptance.

## Applied changes

Five incremental Liquibase changesets extend the existing schema for the durable grievance worker/outbox, one-submit grievance intake, staff/supervisor assignment access and routing, and assignment-candidate return-type compatibility. Applied changesets were not edited. The owner-approved consolidated seed was not re-imported.

## Validation evidence

- Disposable fresh initialization, Liquibase validation, repeat update, seed idempotency/checksum, geography API, synthetic identity/workflow, audit, isolation, concurrency, rate-limit and session-expiry checks passed in `scripts/test-fresh-liquibase.ps1`.
- A populated 31-changeset database upgraded to 36 changesets and passed validation/repeat-update in `scripts/test-supervisor-routing-upgrade.ps1`. Existing staff profiles, department memberships and designation mappings each remained at 126; the role backfill/audit each covered 126.
- `scripts/local-db.ps1 -Action migrate` applied the changes to the approved persistent local database after backup/restore verification.

| Measure | Before | After |
|---|---:|---:|
| Liquibase changesets | 31 | 36 |
| Users | 353 | 353 |
| Staff profiles | 126 | 126 |
| Staff department memberships | 126 | 126 |
| Geographic/organizational areas | 118,134 | 118,134 |
| Grievances | 7 | 7 |
| Assignments | 5 | 5 |
| Local seed runs | 1 | 1 |

There are no active staff application-role grants, verified staff contacts, authoritative active staff jurisdictions, or configured authorized central intake recipient in this checkpoint. No real staff assignment was inferred or manufactured. FZU-13 remains pending human/policy review and unassigned; its stored assessments were reused for inspection without sending its narrative externally. FZU-12 has a pending processing outbox row; keep the worker stopped until the applicable privacy approval for external grievance-content processing is verified.

The complete integrated status and command evidence are maintained canonically in `GRP_AIENGINE/docs/specs/GRP-012-hierarchical-grievance-intake/verification.md`.
