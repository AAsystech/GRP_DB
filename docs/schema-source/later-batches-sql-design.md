# Later-batch database designs

This is non-executable design documentation, not a Liquibase changeset or permission to run SQL. It is not approval-ready: policy, referential integrity, authorization, access grants and migration/recovery reviews must be completed before each future batch. Dependencies and B1 candidates are in `target-architecture-design.md`. Every existing relation and constraint remains in place unless a later approved migration explicitly changes it. Do not treat the names in the conceptual ER diagram as already deployed.

## Batch 2: intake, device and incident location

Recommended records: `grp.grievance_submissions` holds original source and idempotency; `grp.grievance_locations` records distinct capture and incident location events; `grp.grievance_links` records suggested/accepted relationships without merging grievances. Attachments remain in `grp.ticket_attachments`. Device permission denial is represented explicitly without fabricated coordinates.

```sql
CREATE TABLE grp.grievance_submissions (
  submission_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL UNIQUE REFERENCES grp.tickets(ticket_id),
  citizen_user_id bigint NOT NULL REFERENCES grp.users(user_id),
  idempotency_key uuid NOT NULL,
  request_digest bytea NOT NULL CHECK (octet_length(request_digest) = 32),
  input_mode varchar(10) NOT NULL CHECK (input_mode IN ('TEXT','VOICE')),
  original_text text,
  audio_object_key text,
  language_code varchar(20),
  submitted_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (citizen_user_id, idempotency_key),
  CHECK ((input_mode = 'TEXT' AND original_text IS NOT NULL) OR
         (input_mode = 'VOICE' AND audio_object_key IS NOT NULL))
);
CREATE TABLE grp.grievance_locations (
  location_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  location_kind varchar(12) NOT NULL CHECK (location_kind IN ('DEVICE','INCIDENT')),
  source varchar(30) NOT NULL,
  permission_outcome varchar(20) CHECK (permission_outcome IN ('GRANTED','DENIED','UNAVAILABLE','NOT_REQUESTED')),
  latitude numeric(9,6) CHECK (latitude BETWEEN -90 AND 90),
  longitude numeric(9,6) CHECK (longitude BETWEEN -180 AND 180),
  accuracy_m numeric(12,2) CHECK (accuracy_m >= 0),
  captured_at timestamptz,
  area_id bigint REFERENCES grp.geo_areas(area_id),
  description text,
  confirmed_by bigint REFERENCES grp.users(user_id),
  confirmed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((latitude IS NULL) = (longitude IS NULL)),
  CHECK (accuracy_m IS NULL OR latitude IS NOT NULL),
  CHECK (permission_outcome IS DISTINCT FROM 'DENIED' OR latitude IS NULL),
  CHECK ((confirmed_by IS NULL) = (confirmed_at IS NULL))
);
CREATE INDEX grievance_locations_ticket_kind_idx ON grp.grievance_locations(ticket_id,location_kind);
CREATE INDEX grievance_locations_area_idx ON grp.grievance_locations(area_id);
CREATE TABLE grp.grievance_links (
  link_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  related_ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  status varchar(16) NOT NULL CHECK (status IN ('SUGGESTED','CONFIRMED','REJECTED')),
  reviewed_by bigint REFERENCES grp.users(user_id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ticket_id < related_ticket_id),
  UNIQUE(ticket_id,related_ticket_id)
);
```

The base `tickets.priority` is NOT NULL and has legacy checks/default semantics; acceptance before routing requires a separately reviewed lifecycle/priority alteration or approved pending value. This cannot be solved by fabricating a priority. Existing input/coordinate values are retained with unknown provenance. Authorization, payload digest canonicalization, retention and reference-number allocation need implementation-level review.

## Batch 3: AI, organizational grounding and routing

Recommended approach retains existing AI tables in place until a dedicated move is approved. New tracking below references them; it does not claim that the legacy data is privacy compliant. Results use structured observable output, never chain of thought. References alone do not authorize cross-schema reads. `ticket_departments` preserves explicit lead/support records; `staff_availability` is grounded operational data and does not derive availability from an LLM.

```sql
CREATE TABLE grp.department_responsibilities (
  responsibility_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  department_id bigint NOT NULL REFERENCES grp.departments(department_id),
  description text NOT NULL,
  source_reference text NOT NULL,
  valid_from timestamptz NOT NULL DEFAULT now(),
  valid_to timestamptz,
  CHECK (valid_to IS NULL OR valid_to > valid_from)
);
CREATE TABLE grp.staff_availability (
  availability_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  availability varchar(20) NOT NULL CHECK (availability IN ('AVAILABLE','UNAVAILABLE')),
  starts_at timestamptz NOT NULL,
  ends_at timestamptz,
  recorded_by bigint NOT NULL REFERENCES grp.users(user_id),
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE INDEX staff_availability_user_time_idx ON grp.staff_availability(user_id, starts_at, ends_at);
CREATE TABLE grp.ticket_departments (
  ticket_department_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  department_id bigint NOT NULL REFERENCES grp.departments(department_id),
  participation varchar(12) NOT NULL CHECK (participation IN ('LEAD','SUPPORT')),
  started_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz,
  CHECK (ended_at IS NULL OR ended_at > started_at)
);
CREATE UNIQUE INDEX ticket_department_current_idx ON grp.ticket_departments(ticket_id,department_id) WHERE ended_at IS NULL;
CREATE UNIQUE INDEX ticket_one_lead_idx ON grp.ticket_departments(ticket_id) WHERE ended_at IS NULL AND participation='LEAD';

CREATE TABLE grp_audit.ai_executions (
  execution_id uuid PRIMARY KEY,
  ticket_id bigint REFERENCES grp.tickets(ticket_id),
  ai_request_id bigint REFERENCES grp.ai_requests(ai_request_id),
  actor_id bigint REFERENCES grp.users(user_id),
  workflow_name varchar(100) NOT NULL,
  workflow_version varchar(100) NOT NULL,
  correlation_id uuid NOT NULL,
  status varchar(24) NOT NULL,
  started_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  CHECK (completed_at IS NULL OR completed_at >= started_at)
);
CREATE INDEX ai_executions_ticket_idx ON grp_audit.ai_executions(ticket_id,started_at);
CREATE TABLE grp_audit.ai_steps (
  step_id uuid PRIMARY KEY,
  execution_id uuid NOT NULL REFERENCES grp_audit.ai_executions(execution_id),
  step_name varchar(100) NOT NULL,
  attempt integer NOT NULL CHECK (attempt > 0),
  provider varchar(100), model varchar(150), prompt_version varchar(100),
  status varchar(24) NOT NULL, validation_status varchar(24),
  input_tokens bigint CHECK (input_tokens >= 0),
  output_tokens bigint CHECK (output_tokens >= 0),
  cost_amount numeric(18,8) CHECK (cost_amount >= 0),
  cost_currency char(3), cost_is_estimate boolean,
  duration_ms bigint CHECK (duration_ms >= 0),
  error_code varchar(100),
  started_at timestamptz NOT NULL DEFAULT now(), completed_at timestamptz,
  UNIQUE(execution_id,step_name,attempt),
  CHECK (completed_at IS NULL OR completed_at >= started_at),
  CHECK ((cost_amount IS NULL) = (cost_currency IS NULL))
);
CREATE TABLE grp_audit.ai_recommendations (
  recommendation_id uuid PRIMARY KEY,
  step_id uuid NOT NULL REFERENCES grp_audit.ai_steps(step_id),
  recommendation_type varchar(60) NOT NULL,
  structured_output jsonb NOT NULL,
  uncertainty text,
  provenance jsonb NOT NULL DEFAULT '{}'::jsonb,
  validation_outcome varchar(24) NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ai_recommendations_step_idx ON grp_audit.ai_recommendations(step_id);
CREATE TABLE grp_audit.ai_human_decisions (
  decision_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  recommendation_id uuid NOT NULL REFERENCES grp_audit.ai_recommendations(recommendation_id),
  actor_id bigint NOT NULL REFERENCES grp.users(user_id),
  decision varchar(16) NOT NULL CHECK (decision IN ('ACCEPT','MODIFY','REJECT')),
  explanation text,
  decided_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ai_human_decisions_recommendation_idx ON grp_audit.ai_human_decisions(recommendation_id);
```

Every recommendation is untrusted until deterministically validated. The required granular role grants, scope-specific AI tool metadata, checkpoint retention and existing AI move are not yet specified. Safe cross-schema transfer, if later approved, needs `ALTER TABLE ... SET SCHEMA` for both legacy tables and owned sequences as required by PostgreSQL, dependency verification and changed application references; no such transfer is approved or finalized here.

## Batch 4 and 5 design inventory

The following records are required but exact columns, constraints, grants and SQL remain to be specified: versioned `action_plans`; `activities` and `activity_dependencies`; inspection/evidence links to existing `field_visits` and `ticket_attachments`; `approval_requests` and append-only `approval_decisions`; `notifications` and idempotent `notification_deliveries`; `calendars` and `calendar_holidays`; `hold_intervals`; `escalations`; `resolutions`; `citizen_confirmations`; `reopen_requests`. These are not being offered as an approval-ready implementation. Money authorization, state transitions, calendar timezone, reminder/retry policy and retention depend on decisions recorded in the existing business register. Never make closure possible merely because a resolution row exists.
