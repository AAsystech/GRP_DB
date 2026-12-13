# Application database gap review — working draft

Status: analysis only. No DDL, changeset, backfill, database connection or hosted deployment is authorized by this document. The complete, approval-ready design and exact operations remain to be prepared. Baseline: `../../baseline/schema.sql`; subsequent history: `../../changelog/db.changelog-master.yaml`. Actual data, deployed grants and schema drift have not been inspected.

## Existing inventory and constraints

The baseline has 22 tables: `ai_extractions`, `ai_requests`, `alembic_version`, `countries`, `departments`, `emp_dept_map`, `emp_roles`, `emp_roles_map`, `escalation_rules`, `field_visits`, `issue_categories`, `org_units`, `routing_rules`, `sys_user_roles`, `ticket_assignments`, `ticket_attachments`, `ticket_comments`, `ticket_status_history`, `tickets`, `user_type`, `users`, `work_orders`. It contains three views (`vw_assignee_workload`, `vw_daily_ticket_trend`, `vw_ticket_sla`), 18 sequences, the `pg_trgm` and `pgcrypto` extensions, and twelve explicit secondary indexes. The approved GRP-004 migration history adds a readiness function and restricts the local app role to ticket ID/status reads and the function; baseline owner/default privileges are not evidence of deployed grants. No baseline trigger was identified. Verify all details against an authorized database before implementation.

Existing `users` IDs are referenced across the application. `email` and `password_hash` are required, `phone` is nullable, phone/email indexes are not unique, and verification is a single ambiguous boolean. Most geographic profile fields are mandatory text, while country is an FK. `emp_roles_map` supports several roles, but `sys_user_roles` is not a complete account-to-permission model. `emp_dept_map` has `user_id` as its primary key and therefore permits at most one mapped department per user. `org_units` provides a parent hierarchy, not a proven complete country/state/district/mandal/local-body/city dataset or jurisdiction membership model. Neither the schema nor this review establishes reference-record population or authoritative translations.

`tickets` provides a unique reference, description, status and one pair of coordinates, but not an idempotency key, explicit source and accuracy of captured coordinates, independent incident-location confirmation, or complete closure confirmation. Assignment and status history, attachments, comments, field visits and work orders are useful foundations but do not establish complete lifecycle controls, evidence, planning, approvals or preservation of jurisdiction history. Existing status/SLA views, routing keywords, priority and time defaults are not policy approval. In particular the existing escalation rules use hours rather than the approved five-working-day rule.

`ai_requests` retains raw/translated text and audio URL; `ai_extractions` links to requests and holds model, prompt and structured output. They lack comprehensive workflow, token/cost, provenance, validation and human-decision tracking. They are not a complete security or change audit. Avoid creating an unreviewed duplicate or copying personal data indefinitely.

## Current conceptual relationships

```mermaid
erDiagram
  countries ||--o{ users : country
  users ||--o{ tickets : creates
  users ||--o{ emp_roles_map : has
  emp_roles ||--o{ emp_roles_map : maps
  users ||--o| emp_dept_map : has
  departments ||--o{ emp_dept_map : maps
  org_units ||--o{ org_units : parent
  tickets ||--o{ ticket_assignments : assignments
  tickets ||--o{ ticket_status_history : history
  tickets ||--o{ ticket_attachments : attachments
  tickets ||--o{ ticket_comments : comments
  tickets ||--o{ field_visits : visits
  tickets ||--o{ work_orders : orders
  ai_requests ||--o{ ai_extractions : extracts
```

The diagram is conceptual; nullable foreign keys and other baseline relationships are defined by the SQL itself.

## Target direction and pending batches

Retain `grp` as the authoritative business schema. Evaluate `grp_audit` with separate mutable operational AI records and restricted append-only audit records. Cross-schema foreign keys can reference stable core IDs, subject to deletion, least-privilege and retention decisions. Do not move the two existing AI tables until their consumers, sensitive contents, dependent foreign keys, sequences, views and migration compatibility have been inspected; retaining them temporarily may be safer. Partitioning is not justified without measured volume and retention decisions. Backup/restore must cover both schemas and their dependencies together.

* Identity and profile, DEV-02/03: preserve user IDs; design passwordless-compatible nullability, per-contact ownership and verification, bound challenges, hashed opaque sessions, role mappings and language preference. Separate registration verification from sign-in; registration does not issue a session. A legacy-contact reconciliation policy, secure contact-change/recovery and privileged MFA remain open. Staff provisioning and official email requirements need role-aware enforcement. Avoid treating old `is_verified` as evidence of contact ownership or official identity.
* Geography, DEV-02/04: retain countries; determine whether authoritative `org_units` can represent actual administrative units and parent relationships before selecting an extension or a separate geographic model. Persist stable profile selections and validate ancestor relationships; preserve old text until an approved mapping is available. No guessed mappings or fabricated reference records.
* Intake and registration, DEV-05–08: preserve original input; model accepted, independently traceable tickets, idempotency, related-case links and explicit incident location. Store device location with source, capture time, accuracy and permission outcome only as approved; profile address, device coordinates and grievance location are distinct.
* Organization and assignment, DEV-04/09/10/17: assess responsibilities, operational jurisdiction, availability, reporting and multi-department participation; retain assignment history and use validated real identifiers. A single primary-key-per-user department mapping cannot represent multiple departments unchanged.
* Plans, operations and lifecycle, DEV-11–18: model versioned plans and activities/dependencies, actual inspections and evidence, work-order approvals, reminders, calendars/holds/escalation, resolution, citizen confirmation and reopening history. The existing records are partial foundations and do not by themselves enforce these requirements.
* Governance, DEV-03/19/20: support workflow execution and steps, prompt/model versions, validation, cost, uncertainty and human decisions, with minimized access-controlled audit events. Scoped deterministic counts derive from authoritative records; AI interprets them but cannot alter counts or approve actions.

## Migration and validation approach

Before any changes, inventory dependent consumers and perform authorized read-only schema, reference-data and aggregate collision checks without exporting personal information. Decide compatibility and conflict remediation rather than automatically claiming accounts, inferring location IDs, deleting existing data or blessing existing flags. Design incremental Liquibase changes with preconditions, reviewed grants, synthetic populated-upgrade and fresh-install tests, repeatability, race and permission tests, failure injection, existing-consumer regression and a rehearsed restore/forward-repair plan. An inverse DDL script does not reverse data transformations. A separate owner approval is required for an exact batch, and another for hosted execution.

## Open work

This is not the requested complete approval package: exact table/column definitions, all foreign keys and indexes, detailed grants, full target ERD, SQL proposals, backfills and per-capability traceability still require design. Do not interpret this draft as permission to create or modify Liquibase changesets. Provider security, privacy/retention, contact recovery, role landing/privileged MFA, geographic source data, official identity and escalation details also require decisions. The prior GRP-005 draft's automatically created/login-first account journey conflicts with the owner's newer explicit separate registration and login requirements and must be reconciled before dependent work.
