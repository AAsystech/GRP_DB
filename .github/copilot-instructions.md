# GitHub Copilot repository instructions

Read root `AGENTS.md`, `docs/shared/context/AGENTS.md`, shared architecture/security/requirements and the approved spec before work. This adapter states database-specific ownership; instruction loading/precedence differs across Copilot surfaces.

GRP_DB alone owns DDL and migrations. AIENGINE owns business policy and canonical context. Supplied SQL is not an approved baseline; do not infer policy from defaults. Use synthetic data only. Never run production/destructive SQL without explicit human authorization. For GRP-001, do not create migrations, install dependencies, create active CI/CD, provision, access production/secrets, or commit/push/merge. Human review and real verification evidence are required.
