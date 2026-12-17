# Database architecture

The active database design is the consolidated Liquibase changelog and the 17 application tables documented in [schema.md](schema.md). The source Neon schema and earlier migration chain are superseded for new installations. `grp_dev` and any hosted installations with the earlier history require a separately approved migration; they must not receive this baseline. Framework-owned checkpoint tables use the official LangGraph setup API in a dedicated schema.

Backend authorization and integrity checks remain essential, including same-ticket validation for task references, safe worker leases, and identity verification. The shared context mirror describes the existing backend and historical design; it is not a migration specification for this database.
