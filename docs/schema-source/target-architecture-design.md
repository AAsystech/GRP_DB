# GRP target database architecture and approval design

Status: **design in progress, not an approved migration**. This document specifies the recommended architecture and the candidate first-batch SQL. The later batches are architectural definitions, not yet exact executable designs. No database or changeset has been altered by this document. This qualification is material: do not approve the entire application schema from this draft. The authoritative baseline is `../../baseline/schema.sql`, followed by `../../changelog/db.changelog-master.yaml`; actual data, schema drift, permissions, dependencies, and reference data remain unverified.

## Boundaries and current object disposition

`grp` holds authoritative records and `grp_audit` holds mutable execution telemetry separately from append-only audit events. Shared service roles are not row-level end-user identities: API authorization is mandatory on every request; grants below prevent accidental access but do not themselves enforce department/jurisdiction scope. A distinct owner/migration principal must own objects and never be the application login. No blanket default DML grants. Do not rely on RLS until pooled session identity, owner bypass, reset and tests are designed. Audit writer has INSERT only, audit reader SELECT only; neither has ownership, UPDATE, DELETE, TRUNCATE or DDL. Database owner/superuser can still alter data, so this is tamper-resistant rather than tamper-proof; independent controlled backup/export remains necessary. AI operational tables can be updated by a dedicated service role, with audit decisions separately immutable.

| Existing object | Disposition | Rationale / compatibility |
|---|---|---|
| `users` | Alter additively; relax password_hash and email nullability | Preserve IDs, names and old address text; contacts and geography become new authoritative associations after controlled migration. Legacy writes must be inventoried; never infer verified status. |
| `countries` | Retain | Country IDs and existing FK remain; contents and translations unverified. |
| `org_units` | Retain | Government organizational tree remains distinct from civil geography. Existing FKs preserved. |
| `departments` | Retain; later extend through related tables | Do not replace IDs; responsibilities and territorial scopes require explicit authoritative relationships. |
| `emp_dept_map` | Retain for legacy compatibility; deprecate as sole assignment source after reviewed migration | Its user PK permits one department only; new temporal staff memberships support multiple. No unsynchronized dual writes. |
| `emp_roles`, `emp_roles_map` | Extend with permission mappings and temporal grants | Existing role mappings preserved; explicit user roles needed for citizens and temporal staff assignments. Do not infer role from domain. |
| `sys_user_roles`, `user_type` | Retain as legacy; do not infer grants | No baseline relationship establishing their full authorization semantics; reconcile consumer use before deprecation. |
| `routing_rules`, `escalation_rules` | Retain as legacy; do not activate keyword or hourly defaults as policy | No approved rule semantics inferred. |
| `tickets` | Later alter additively | Preserve IDs and reference; add idempotency, incident/source relationships and approved lifecycle support. Existing coordinates are legacy until provenance is established. |
| `ticket_assignments` | Extend later | Preserve assignment history; validate eligibility and transfers. |
| `ticket_status_history` | Retain; extend if required | Business lifecycle stays in `grp`. |
| `ticket_comments`, `ticket_attachments` | Retain; later extend | Review visibility, storage authorization, retention and evidence provenance. |
| `field_visits`, `work_orders` | Retain; later extend | Existing rows do not establish inspection evidence, authorization or approval histories. |
| `issue_categories` | Retain | Actual categories and responsibilities require validation; never hardcode routing. |
| `ai_requests`, `ai_extractions` | Retain temporarily in `grp`; propose move to `grp_audit` only after dependency/privacy review | Reuse IDs/records, do not duplicate. Actual raw text/audio URLs need retention and access review. A proposed later move must include sequence ownership, dependent FKs, consumers and grants; not part of batch 1. |
| `alembic_version` | Retain unchanged as legacy metadata | Liquibase owns future migration history; do not delete old history. |
| `vw_assignee_workload`, `vw_daily_ticket_trend`, `vw_ticket_sla` | Retain legacy, do not expose as authoritative dashboards | Workload view needs current assignment/scoping review; SLA defaults are not approved policy. No replacement view yet. |
| Sequences/extensions | Retain | Preserve ownership and existing IDs. No pgvector/PostGIS assumption or extension proposal in batch 1. |
| `grp.runtime_migration_ready()` | Retain | GRP-004 readiness compatibility must be tested; it does not certify future migration state. |

## Recommended domain model

Civil geography uses `geo_areas` (country, kind, parent, official source/code, labels) as a versioned, stable-ID rooted tree. `countries` remains the country root and existing `org_units` remains organizational. A parent is nullable only for a country-level root area. Parent and child country, permitted kinds and complete residential path are checked by application transactions against authoritative data; a simple self-FK alone cannot prove hierarchy validity or prevent cycles. Implement administrative validation with cycle detection, approved source/version and transaction-safe updates before reference administration is enabled. The administrative hierarchy must accommodate rural and urban differences; do not force a fictional uniform tree or fabricate a city. The design uses five selected geographic FKs in a residence for the owner's mandatory fields and validates that each is a compatible descendant, allowing intermediate hierarchy levels. Whether real urban/rural records can supply every mandatory field requires source-data validation and owner decision when not applicable.

Personal `user_addresses` are separate from staff membership/jurisdiction and reporting. Use authority source files from the responsible national/state/local authorities, with provenance, licensing and bilingual label review; no actual source completeness has been verified. Stage imported records, validate IDs, hierarchy, duplicates and referenced records, review a diff and obtain separate approval before any load/backfill. Do not map legacy free text automatically; retain it and provide reviewed reconciliation.

Registration uses a short-lived purpose-bound `auth_challenges` row and a submitted profile held by the client until completion; verification alone creates no session. Bind the normalized contact and immutable registration-payload digest to a challenge via a server-keyed HMAC; an encrypted provider request ID allows server-side verification without storing an OTP or token. Final account/contact/address creation and challenge consumption are transactional. Challenge TTL, key lifecycle, provider binding and resend rules need security review. Passwordless login requires a fresh challenge. A verified contact belongs to one account; unique active contacts prevent silent reuse. Lost contact recovery requires an approved procedure. Staff can be provisioned in a pending state; mobile and official email must be independently verified before activation. Role grants and staff membership are administrative operations, never self-selected. Backend enforces both-contact verification and actor permissions transactionally; a simple SQL check cannot enforce this across rows.

The baseline has `tickets.latitude/longitude`; retain and do not rewrite legacy data. Later `grievance_locations` should distinguish device capture and incident location with `source`, permission outcome, WGS84 latitude/longitude, accuracy meters and captured-at timestamp, plus a geographic area FK and confirmation actor/time where applicable. Coordinates must be paired and within valid ranges. Denied/unavailable permissions have no device coordinates. Address, device position and problem location are independent; no continuous tracking. AI interprets context and backend validates approved geographic relationships and jurisdiction. Do not automatically assume GPS proves location or jurisdiction.

## Batches and dependencies

1. **B1 identity, geography, organization and audit foundation:** candidate SQL below; DEV-02/03/04. Requires authorization/security policy and provider behavior reviews. No real records or hosted deployment are included.
2. **B2 intake and registration:** DEV-05–08, depends B1; add submission source, original text/audio reference, device/incident locations, idempotency and independently traceable related grievances. Defer actual location storage until needed.
3. **B3 AI observability and routing:** DEV-07/09/10/19 and 17; depends B1/B2; execution/steps/recommendations/human review, provider/model/cost, organizational responsibilities, availability, department coordination and recommendation validation. Decide existing AI table transfer only after preflight.
4. **B4 plans, work, approvals and communication:** DEV-11/12/15/18, depends B3; versions, activities/dependencies, inspection/evidence, approval requests/decisions, notifications/outbox and idempotent deliveries.
5. **B5 calendars, escalation, resolution and dashboards:** DEV-13/14/16/20, depends B4; calendar and hold intervals, escalation history, resolution, citizen confirmation, reopen requests, scoped dashboard query/index review. Working-day escalation is not an SLA.

Detailed later-batch columns and exact SQL are still required before their separate approvals. Decisions cannot be inferred from the batches; no fixed SLA, escalation reset, calendar, evidence or role policy is being invented.

## Candidate B1 SQL — design only, never execute directly

These are proposed PostgreSQL operations, not Liquibase changesets and not authorization. The `grp_app` role is the existing local application role. `grp_audit_writer` and `grp_audit_reader` are **NOLOGIN** group roles to be mapped to separate service identities only after infrastructure/security review. The scripts must later be split into reviewed Liquibase changesets with preconditions and environment-specific ownership after explicit approval. See compatibility caveats below.

```sql
CREATE SCHEMA grp_audit;
REVOKE ALL ON SCHEMA grp_audit FROM PUBLIC;
CREATE ROLE grp_audit_writer NOLOGIN;
CREATE ROLE grp_audit_reader NOLOGIN;
GRANT USAGE ON SCHEMA grp_audit TO grp_audit_writer, grp_audit_reader;

ALTER TABLE grp.users ALTER COLUMN email DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN password_hash DROP NOT NULL;
ALTER TABLE grp.users ADD COLUMN preferred_language varchar(2) NOT NULL DEFAULT 'en'
  CHECK (preferred_language IN ('en','te'));

CREATE TABLE grp.geo_areas (
  area_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  country_id bigint NOT NULL REFERENCES grp.countries(country_id),
  parent_area_id bigint REFERENCES grp.geo_areas(area_id),
  area_kind varchar(24) NOT NULL CHECK (area_kind IN
    ('COUNTRY','STATE','DISTRICT','SUB_DISTRICT','LOCAL_BODY','CITY','OTHER')),
  official_code varchar(100) NOT NULL,
  name_en varchar(200) NOT NULL,
  name_te varchar(200),
  source_name varchar(200) NOT NULL,
  source_version varchar(100) NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (country_id, source_name, official_code),
  CHECK (parent_area_id IS DISTINCT FROM area_id),
  CHECK ((area_kind = 'COUNTRY' AND parent_area_id IS NULL) OR
         (area_kind <> 'COUNTRY' AND parent_area_id IS NOT NULL))
);
CREATE INDEX geo_areas_parent_active_idx ON grp.geo_areas(parent_area_id, is_active, name_en);
CREATE INDEX geo_areas_country_kind_idx ON grp.geo_areas(country_id, area_kind, is_active);

CREATE TABLE grp.user_addresses (
  address_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  country_id bigint NOT NULL REFERENCES grp.countries(country_id),
  state_area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  district_area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  sub_district_area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  local_body_area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  city_area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  address_line1 varchar(255) NOT NULL,
  address_line2 varchar(255),
  postal_code varchar(20) NOT NULL,
  valid_from timestamptz NOT NULL DEFAULT now(),
  valid_to timestamptz,
  CHECK (valid_to IS NULL OR valid_to > valid_from)
);
CREATE UNIQUE INDEX user_addresses_one_current_idx ON grp.user_addresses(user_id) WHERE valid_to IS NULL;

CREATE TABLE grp.user_contacts (
  contact_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  channel varchar(10) NOT NULL CHECK (channel IN ('SMS','EMAIL')),
  normalized_value varchar(320) NOT NULL,
  verified_at timestamptz,
  valid_from timestamptz NOT NULL DEFAULT now(),
  retired_at timestamptz,
  CHECK (retired_at IS NULL OR retired_at >= valid_from)
);
CREATE UNIQUE INDEX user_contacts_active_unique_idx ON grp.user_contacts(channel, normalized_value) WHERE retired_at IS NULL;
CREATE INDEX user_contacts_user_idx ON grp.user_contacts(user_id, channel) WHERE retired_at IS NULL;

CREATE TABLE grp.auth_challenges (
  challenge_id uuid PRIMARY KEY,
  user_id bigint REFERENCES grp.users(user_id),
  purpose varchar(24) NOT NULL CHECK (purpose IN ('REGISTER','LOGIN','LINK','CHANGE','STEP_UP')),
  channel varchar(10) NOT NULL CHECK (channel IN ('SMS','EMAIL')),
  contact_hmac bytea NOT NULL CHECK (octet_length(contact_hmac) = 32),
  binding_hmac bytea NOT NULL CHECK (octet_length(binding_hmac) = 32),
  provider_request_ciphertext bytea,
  key_id varchar(100) NOT NULL,
  status varchar(16) NOT NULL CHECK (status IN ('PENDING','VERIFYING','VERIFIED','CONSUMED','FAILED','EXPIRED','UNCERTAIN')),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz,
  CHECK (expires_at > created_at),
  CHECK ((status = 'CONSUMED') = (consumed_at IS NOT NULL))
);
CREATE INDEX auth_challenges_expiry_idx ON grp.auth_challenges(expires_at);
CREATE INDEX auth_challenges_contact_created_idx ON grp.auth_challenges(contact_hmac, created_at);

CREATE TABLE grp.auth_sessions (
  session_id uuid PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  token_digest bytea NOT NULL UNIQUE CHECK (octet_length(token_digest) = 32),
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  CHECK (expires_at > created_at)
);
CREATE INDEX auth_sessions_user_active_idx ON grp.auth_sessions(user_id, expires_at) WHERE revoked_at IS NULL;

CREATE TABLE grp.auth_rate_limits (
  scope varchar(24) NOT NULL,
  key_hmac bytea NOT NULL CHECK (octet_length(key_hmac) = 32),
  window_start timestamptz NOT NULL,
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  blocked_until timestamptz,
  PRIMARY KEY (scope, key_hmac, window_start)
);
CREATE INDEX auth_rate_limits_cleanup_idx ON grp.auth_rate_limits(window_start);

CREATE TABLE grp.permissions (
  permission_code varchar(100) PRIMARY KEY,
  description text NOT NULL
);
CREATE TABLE grp.role_permissions (
  role_id bigint NOT NULL REFERENCES grp.emp_roles(role_id),
  permission_code varchar(100) NOT NULL REFERENCES grp.permissions(permission_code),
  PRIMARY KEY (role_id, permission_code)
);
CREATE TABLE grp.user_role_grants (
  grant_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  role_id bigint NOT NULL REFERENCES grp.emp_roles(role_id),
  granted_by bigint REFERENCES grp.users(user_id),
  granted_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  CHECK (revoked_at IS NULL OR revoked_at >= granted_at)
);
CREATE UNIQUE INDEX user_role_grants_active_idx ON grp.user_role_grants(user_id, role_id) WHERE revoked_at IS NULL;

CREATE TABLE grp.staff_department_memberships (
  membership_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  department_id bigint NOT NULL REFERENCES grp.departments(department_id),
  org_unit_id bigint REFERENCES grp.org_units(org_unit_id),
  is_primary boolean NOT NULL DEFAULT false,
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX staff_department_current_idx ON grp.staff_department_memberships(user_id, department_id) WHERE ends_at IS NULL;
CREATE UNIQUE INDEX staff_department_primary_idx ON grp.staff_department_memberships(user_id) WHERE is_primary AND ends_at IS NULL;
CREATE INDEX staff_department_dept_idx ON grp.staff_department_memberships(department_id, user_id) WHERE ends_at IS NULL;

CREATE TABLE grp.department_jurisdictions (
  department_jurisdiction_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  department_id bigint NOT NULL REFERENCES grp.departments(department_id),
  area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX department_jurisdictions_current_idx ON grp.department_jurisdictions(department_id, area_id) WHERE ends_at IS NULL;
CREATE TABLE grp.staff_jurisdictions (
  staff_jurisdiction_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  membership_id bigint NOT NULL REFERENCES grp.staff_department_memberships(membership_id),
  area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX staff_jurisdictions_current_idx ON grp.staff_jurisdictions(membership_id, area_id) WHERE ends_at IS NULL;
CREATE INDEX staff_jurisdictions_area_idx ON grp.staff_jurisdictions(area_id) WHERE ends_at IS NULL;
CREATE TABLE grp.staff_reporting_lines (
  reporting_line_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  subordinate_id bigint NOT NULL REFERENCES grp.users(user_id),
  supervisor_id bigint NOT NULL REFERENCES grp.users(user_id),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (subordinate_id <> supervisor_id),
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX staff_reporting_current_idx ON grp.staff_reporting_lines(subordinate_id) WHERE ends_at IS NULL;

CREATE TABLE grp_audit.events (
  event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  actor_user_id bigint REFERENCES grp.users(user_id),
  action varchar(100) NOT NULL,
  subject_type varchar(80) NOT NULL,
  subject_id varchar(100),
  correlation_id uuid NOT NULL,
  outcome varchar(24) NOT NULL,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX audit_events_subject_idx ON grp_audit.events(subject_type, subject_id, occurred_at);
CREATE INDEX audit_events_actor_idx ON grp_audit.events(actor_user_id, occurred_at);
CREATE INDEX audit_events_correlation_idx ON grp_audit.events(correlation_id);

GRANT USAGE ON SCHEMA grp TO grp_app;
GRANT SELECT ON grp.countries, grp.geo_areas, grp.departments, grp.org_units,
  grp.emp_roles, grp.permissions, grp.role_permissions, grp.user_role_grants,
  grp.staff_department_memberships, grp.department_jurisdictions,
  grp.staff_jurisdictions, grp.staff_reporting_lines TO grp_app;
GRANT SELECT, INSERT, UPDATE ON grp.users, grp.user_addresses, grp.user_contacts,
  grp.auth_challenges, grp.auth_sessions, grp.auth_rate_limits TO grp_app;
GRANT INSERT, UPDATE ON grp.user_role_grants, grp.staff_department_memberships,
  grp.department_jurisdictions, grp.staff_jurisdictions, grp.staff_reporting_lines TO grp_app;
GRANT USAGE, SELECT ON SEQUENCE grp.geo_areas_area_id_seq, grp.user_addresses_address_id_seq,
  grp.user_contacts_contact_id_seq, grp.user_role_grants_grant_id_seq,
  grp.staff_department_memberships_membership_id_seq,
  grp.department_jurisdictions_department_jurisdiction_id_seq,
  grp.staff_jurisdictions_staff_jurisdiction_id_seq,
  grp.staff_reporting_lines_reporting_line_id_seq TO grp_app;
GRANT USAGE, SELECT ON SEQUENCE grp.users_user_id_seq TO grp_app;
GRANT INSERT ON grp_audit.events TO grp_audit_writer;
GRANT USAGE, SELECT ON SEQUENCE grp_audit.events_event_id_seq TO grp_audit_writer;
GRANT SELECT ON grp_audit.events TO grp_audit_reader;
```

This candidate exposes a deliberate review issue: `grp_app` has broad table DML needed by the proposed API and must enforce authorization internally; it is not a per-user security boundary. Split service roles or narrowly scoped stored procedures before deployment if stronger DB compartmentalization is required. The audit writer needs a separately configured connection; it cannot safely share an elevated application login. Transactional audit with a separate connection is not atomic: a transactional outbox or narrowly scoped security-definer append interface must be designed and reviewed before B1 can be approved. The current SQL therefore is **not yet approval-ready**. Similarly, staff profile attributes and bootstrap of the first administrator require precise design, and existing `users` mandatory address fields affect staff provisioning; do not create dummy values. Security constraints, admin permissions, minimum active contacts, temporal overlaps and audit metadata redaction require backend enforcement plus negative/concurrency tests. The current SQL does not grant geo-reference administration; that needs a distinct reviewed role and batch or explicit B1 amendment.

Recommended audit correction: prefer a narrowly scoped `SECURITY DEFINER` append function owned by a NOLOGIN role with INSERT-only access to `grp_audit.events`; grant `grp_app` EXECUTE only, fix its `search_path` to trusted schemas, qualify all objects, revoke PUBLIC execution, validate bounded allowlisted metadata, and invoke it in the same transaction as each protected change. This avoids a dual-write gap; failure aborts the business transaction. The function cannot prove an asserted end-user identity when all traffic shares one database role, so the trusted backend authenticates and binds the actor and authorization; protect the app credential and explicitly test spoofing/forgery limits. Database owners can still alter audit records. This is a recommendation requiring exact function DDL, role ownership/grants, privilege tests and security approval, not an addition silently included in B1. A durable outbox is an alternative when independent export is required, but is not a substitute for an atomic local audit record.

## Grouped decisions and recommended approach

| Decision | Alternatives and recommendation | Effect and approval |
|---|---|---|
| Geo hierarchy | Extend `org_units`, or separate geographic areas. Recommend separate `geo_areas` linked to countries and explicit jurisdiction links: government organization and civil geography have different parentage. | Preserves legacy org IDs; owner approval of exact structural batch, authoritative source and any loaded data required. |
| Mandatory administrative fields | Force every rural/urban address into all fields, or allow documented not-applicable paths. Recommend validate actual authoritative source first and seek an owner-approved rule where a required city/local-body level genuinely does not apply; no fabricated area. | Registration may be blocked for unsupported geographies until policy/source is resolved; business approval required. |
| Existing contacts | Automatically trust/import legacy contacts or require verified ownership. Recommend no automatic verification or merging; provide a separately approved reconciliation workflow. | Existing account activation is delayed but avoids takeover and incorrect links; approval required for backfill and recovery policy. |
| Multi-role access | Pick one role at login or union authorized permissions with explicit active workspace. Recommend a server-scoped active workspace with least-privilege permissions for that context; account may switch only among granted roles, with audit and no privilege inference. | Prevents accidental mixing of department scopes; owner/security approval of landing priority and switching required. |
| Privileged authentication | SMS/email OTP alone, or additional factor for staff admins. Recommend phishing-resistant MFA for administrators and other privileged roles, with enrollment and recovery reviewed before privileged production access. | Additional onboarding complexity; security/owner approval and implementation design required. |
| Audit atomicity | Separate writer connection or same-transaction restricted append function. Recommend the latter plus protected off-box export. | Avoids missing events on commit but database owner can still tamper; security approval required. |
| AI legacy tables | Move immediately, copy into duplicates, or preserve and later move. Recommend preserve in place temporarily, assess content and dependencies, then move without duplication only under a dedicated approved batch. | Cross-schema legacy references remain until migration; privacy/retention approval and separate structural approval required. |
| Data processing | Automatic unrestricted model routing or allowlisted approved endpoints. Recommend allowlist, strict data policy and no real citizen data until model-provider processing and residency are approved. | Some speech endpoints cannot pin per-request providers; capability must remain blocked when requirements cannot be met. Security/privacy approval required. |
| Escalation | Invent schedule/reset rules or use approved five working days and pause unresolved implementation decisions. Recommend five-day rule with weekend/approved holiday/hold exclusion, retain officer accountability, and request grouped owner decisions on calendar source, clock reset and missing supervisor. | No implied resolution SLA; business policy approval required. |
| Bootstrap and migration | Seed a fixed administrator or a credential out of band. Recommend an owner-controlled, auditable one-time bootstrap runbook without embedded credentials, followed by routine admin provisioning. | Bootstrap identity and execution remain approval-gated; never ship default credentials. |

## Migration, recovery and tests

Run aggregate read-only preflight only against an explicitly authorized database: schema signatures, dependent objects and grants, duplicate normalized contacts without exporting values, legacy invalid country IDs, users with conflicting IDs, role/membership mapping, views and old client write assumptions. Add structures first; no automatic contact verification, geo mapping, role assignment or unverified account claiming. Preserve the baseline and legacy values. Disable new flows where authoritative data is absent. Plan a reviewed administrative reconciliation for existing users; any data backfill requires its own exact, separately approved operations.

Prove fresh baseline plus batch, synthetic populated upgrade, unchanged IDs/foreign keys, transaction rollback on partial failure, migration repeat/locking, duplicate registration and challenge consumption races, replay/timeout and cleanup, minimum privilege and direct-denial checks, GRP-004 compatibility, geographic ancestry/cycles, audit coupling, restore and forward repair. Liquibase rollback is insufficient for transformed data: take and test a consistent backup of both schemas, capture migration ledger, and prefer forward repair where data was written; restore only under an approved recovery plan. Local disposable testing and hosted application are separate approvals. No data migration SQL is proposed until mapping decisions are made; this document does not authorize one.
