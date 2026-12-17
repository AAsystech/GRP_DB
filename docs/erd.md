# Consolidated database relationships

```mermaid
erDiagram
 user_type ||--o{ roles : classifies
 user_type ||--o{ users : classifies
 roles o|--o{ users : designates
 departments o|--o{ users : employs
 countries o|--o{ users : includes
 org_units o|--o{ org_units : contains
 org_units o|--o{ users : jurisdiction
 users o|--o{ auth_challenges : initiates
 users ||--o{ auth_sessions : owns
 users ||--o{ tickets : submits
 org_units o|--o{ tickets : locates
 departments o|--o{ tickets : handles
 tickets ||--o{ ticket_assignments : has
 users ||--o{ ticket_assignments : receives
 users o|--o{ ticket_assignments : assigns
 departments o|--o{ ticket_assignments : snapshots
 roles o|--o{ ticket_assignments : snapshots
 org_units o|--o{ ticket_assignments : snapshots
 tickets ||--o{ ticket_activity : records
 users o|--o{ ticket_activity : performs
 tickets ||--o{ ticket_attachments : contains
 users o|--o{ ticket_attachments : uploads
 ticket_activity o|--o{ ticket_attachments : groups
 tickets ||--o{ ticket_resolution_plans : plans
 ticket_resolution_plans ||--o{ ticket_tasks : contains
 users o|--o{ ticket_resolution_plans : creates
 users o|--o{ ticket_resolution_plans : reviews
 users o|--o{ ticket_tasks : assigned
 ticket_tasks o|--o{ ticket_activity : references
 ticket_tasks o|--o{ ticket_attachments : references
 tickets o|--o{ ai_runs : processes
 users o|--o{ ai_runs : initiates
 ai_runs ||--o{ ai_agent_executions : contains
 ai_agent_executions o|--o{ ai_agent_executions : delegates
 ai_agent_executions o|--o{ ticket_assignments : informs
 ai_agent_executions o|--o{ ticket_resolution_plans : informs
 users o|--o{ audit_events : acts
```

`ai_runs.thread_id` is the application association to the framework checkpoint thread; there is no foreign key to LangGraph internals.
