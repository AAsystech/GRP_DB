# GRP editable relationship diagrams

Status: design draft; diagram edges are conceptual unless a corresponding constraint is specified in the approved SQL. Existing schema relationships are authoritative in `../../baseline/schema.sql`. Nodes labeled proposed are not deployed. Diagrams are split only for readability; cross-schema references point to the same entities.

## Existing baseline

```mermaid
erDiagram
  countries ||--o{ users : country
  users ||--o{ emp_roles_map : membership
  emp_roles ||--o{ emp_roles_map : role
  users ||--o| emp_dept_map : department
  departments ||--o{ emp_dept_map : membership
  org_units o|--o{ org_units : parent
  users o|--o{ tickets : creates
  departments o|--o{ tickets : assigned
  org_units o|--o{ tickets : jurisdiction
  issue_categories o|--o{ tickets : category
  tickets o|--o{ ticket_assignments : assigned
  tickets o|--o{ ticket_status_history : history
  tickets o|--o{ ticket_comments : comments
  tickets o|--o{ ticket_attachments : attachments
  tickets o|--o{ field_visits : visits
  tickets o|--o{ work_orders : work
  ai_requests o|--o{ ai_extractions : extraction
```

## Proposed identity, geography and organization

```mermaid
erDiagram
  countries ||--o{ geo_areas : contains
  geo_areas o|--o{ geo_areas : parent
  users ||--o{ user_addresses : residence_history
  geo_areas ||--o{ user_addresses : selected_administrative_areas
  users ||--o{ user_contacts : owns
  users o|--o{ auth_challenges : initiates
  users ||--o{ auth_sessions : signs_in
  users ||--o{ user_role_grants : assigned
  emp_roles ||--o{ user_role_grants : grants
  emp_roles ||--o{ role_permissions : includes
  permissions ||--o{ role_permissions : maps
  departments ||--o{ staff_department_memberships : includes
  users ||--o{ staff_department_memberships : works_in
  org_units o|--o{ staff_department_memberships : office
  departments ||--o{ department_jurisdictions : serves
  geo_areas ||--o{ department_jurisdictions : area
  staff_department_memberships ||--o{ staff_jurisdictions : serves
  geo_areas ||--o{ staff_jurisdictions : area
  users ||--o{ staff_reporting_lines : subordinate
  users ||--o{ staff_reporting_lines : supervisor
  users o|--o{ audit_events : actor_cross_schema
```

## Proposed grievance and operational lifecycle

```mermaid
erDiagram
  users ||--o{ tickets : submits
  tickets ||--o{ grievance_locations : device_or_incident
  geo_areas o|--o{ grievance_locations : located_in
  tickets ||--o{ ticket_assignments : assigned
  users o|--o{ ticket_assignments : responsible
  tickets ||--o{ ticket_status_history : history
  tickets ||--o{ grievance_links : related
  tickets ||--o{ ticket_departments : coordination
  departments ||--o{ ticket_departments : participates
  tickets ||--o{ action_plans : plan_versions
  action_plans ||--o{ activities : includes
  activities ||--o{ activity_dependencies : predecessor_or_successor
  tickets ||--o{ field_visits : inspections
  tickets ||--o{ work_orders : work
  tickets ||--o{ ticket_attachments : evidence
  activities o|--o{ ticket_attachments : supports
  work_orders o|--o{ approval_requests : requires
  action_plans o|--o{ approval_requests : requires
  approval_requests ||--o{ approval_decisions : reviewed
  tickets ||--o{ hold_intervals : pauses
  calendars ||--o{ calendar_holidays : excludes
  tickets ||--o{ escalations : escalates
  tickets ||--o{ resolutions : reported
  resolutions ||--o{ citizen_confirmations : confirmed
  tickets ||--o{ reopen_requests : reopened
  tickets ||--o{ notifications : communicates
  notifications ||--o{ notification_deliveries : attempts
```

## Proposed AI and audit cross-schema relationships

```mermaid
erDiagram
  users o|--o{ ai_requests : created_by
  ai_requests ||--o{ ai_extractions : existing_extraction
  tickets o|--o{ ai_executions : grp_to_grp_audit
  users o|--o{ ai_executions : initiated_by
  ai_requests o|--o{ ai_executions : source
  ai_executions ||--o{ ai_steps : contains
  ai_steps ||--o{ ai_recommendations : outputs
  ai_recommendations ||--o{ ai_human_decisions : reviewed
  users o|--o{ ai_human_decisions : decides
  users o|--o{ audit_events : actor
  tickets o|--o{ audit_events : subject_reference
```

Conceptual event subject references are intentionally polymorphic and therefore are not implied foreign keys. Audit data and operational telemetry have different permissions and retention. Later objects and relations require exact DDL in their own approval batches.
