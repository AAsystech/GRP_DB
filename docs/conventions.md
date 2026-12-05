# GRP_DB conventions

Only approved, version-controlled changesets may alter schema. Never edit an applied changeset; use forward-compatible evolution with documented rollback/forward-fix. Validate fresh installation and previous-version upgrades, constraints, grants/permissions, drift, backup/recovery and compatibility in nonproduction. Keep seeds synthetic. Backend owns business logic; the DB enforces structural invariants. No migration tool or command has been initialized/validated.
