# GRP_DB

GRP_DB owns the PostgreSQL schema, Liquibase migrations, database access policies, reference data, and local database lifecycle.

## Local database

Copy .env.example to .env, set local-only passwords, and run:

    .\scripts\local-db.ps1 -Action migrate

The workflow checks that Docker is local and the database belongs to this workspace, derives the checksum-verified Liquibase baseline, applies the latest migrations, and applies seed/seed.sql once. Re-running migrate with the same seed checksum is a no-op for seed data. Historical Liquibase reference-data changesets are retained for migration history but excluded from the local workflow; the consolidated seed now supplies those rows.

The persistent local PostgreSQL container is grp-ready-postgres-1, bound to loopback port 55435. The default port is 5433 on new installations.

## Local-only seed data

seed/seed.sql is a private local development seed generated from the owner-provided seed/neon-seed-full.sql. Both files contain actual identity, contact, address, grievance, and AI data. The raw dump is ignored by Git. The generated seed replaces the sanitized seed only in this local working copy; **do not stage, commit, push, publish, or attach it**. The manifest and validation scripts report counts and hashes without printing record values.

The seed preserves source IDs, names, phone/email values, password hashes, textual addresses, reference data, employee designations and departments, tickets, assignments, history, and AI records. Source account flags are retained in the protected reconciliation table; imported accounts remain PENDING, inactive, and unverified. No contact is marked verified, and no application/system role grants or staff jurisdictions are inferred. The application database role cannot read password hashes.

Address strings remain intact in grp.users. A structured grp.user_addresses row is created only where exact names form a unique, valid geographic path. The seed maps 171 addresses; 181 remain text-only because their source relationships are incomplete or ambiguous. Government employee personal geography is preserved as supplied; it is not treated as an official working jurisdiction. No employee number is invented when the source has none.

The full mapping, counts, limitations, and verification evidence are recorded in docs/schema-source/consolidated-seed-and-reset.md.

## Reset

The owner-authorized destructive one-time local rebuild is:

    .\scripts\local-db.ps1 -Action reset

It verifies the workspace-owned grp-ready container, loopback binding, named volume, grp_dev database, and administrative role before dropping only that local database. It locks migration work, terminates database sessions, recreates the database and required schemas/extensions/roles, runs Liquibase once, applies the consolidated seed once, validates source counts and security state, and grants application access last. There is no backup, restore, temporary recovery database, or automatic recovery. If the completed seed needs a final verification after a non-destructive error, `-Action finalize` checks the full aggregate signature before enabling grp_app; it never drops or rewrites the database. The Docker volume and cluster roles are retained. Hosted Neon is never a target.

Action verify validates the changelog and seed; Action preview displays Liquibase SQL; Action stop stops the local container while retaining its volume. grp_migration receives temporary database CREATE and TEMP privileges only during migrations.

## Verification commands

    python scripts/verify-seed.py
    .\scripts/test-fresh-liquibase.ps1
    .\scripts/test-populated-upgrade.ps1
    .\scripts/test-identity-upgrade.ps1
    .\scripts/test-local-db-failfast.ps1
    .\scripts/test-seed-idempotency.ps1

The fresh test exercises the full owner dataset, API geography, identity, workflows, authorization, audit, challenge concurrency, rate limits, and session expiration using disposable local PostgreSQL. The populated-upgrade test verifies GRP-026/027 preserve existing identity and staff rows. The fail-fast test verifies lifecycle failures stop safely. The seed-idempotency test is intentionally restricted to the persistent local grp_dev database after initialization and confirms no data or audit changes on a matching checksum.

## Latest local verification

On 2026-12-16, fresh initialization applied 36 Liquibase changesets (2 legacy data changesets filtered), validated the changelog, loaded 118,821 source rows atomically, and reconciled all 118,133 geography records and parent links. API, identity, grievance lifecycle, role dashboards, staff/admin authorization, audit, concurrency, rate-limit, and session-expiration tests passed against disposable PostgreSQL. The populated GRP-026/027 upgrade and fail-fast tests passed. The approved local grp_dev reset and seed completed; `-Action finalize` verified the full aggregate signature and enabled app access. A repeat `-Action migrate` ran 0 changesets and the matching seed was a no-op. Seed SHA-256: `2a718c8cdaf32289ede6d951150d92c69895bc297e83a1007e049688aa34d47b`.
