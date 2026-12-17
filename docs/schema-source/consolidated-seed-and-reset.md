# Consolidated private seed and local reset

## Source and privacy boundary

The owner-provided seed/neon-seed-full.sql is the one-time data source. It is ignored by Git and is not needed after generating seed/seed.sql. The generated seed contains actual personal and business data and exists only in the authorized local working copy. Do not stage, commit, push, publish, attach, or print the seed. The manifest contains aggregate counts and SHA-256 digests only. Builder, verifier, and database-apply diagnostics suppress row values.

The current Liquibase schema remains authoritative. The source database DDL and Alembic history are not restored. Historical reference-data Liquibase changesets keep their original definitions and are assigned the legacy_reference_seed context; the normal Compose Liquibase context filter excludes those changesets. Their data is loaded by the single consolidated SQL seed after migrations.

## Source-to-current mapping

The seed preserves original IDs and valid source fields. Each table is loaded into a temporary typed staging table, checked for primary-key and foreign-key consistency, compared against any existing row, and inserted without overwrite. The complete per-table mapping is versioned in seed/manifest.json.

| Neon source | Current destination | Transformation |
| --- | --- | --- |
| countries | grp.countries; country root in grp.geo_areas | IDs and flags retained; the supplied service-country values are preserved |
| departments, emp_roles, issue_categories | Matching grp reference tables | IDs and relationships retained |
| org_units | grp.org_units and one linked grp.geo_areas row per source ID | IDs, codes, names, active state, and parent IDs retained; duplicate codes and unnamed local bodies remain |
| sys_user_roles | grp.sys_user_roles | Role definitions retained; no role grants are created |
| user_type | grp.users.user_type | citizen and govt_emp are normalized to current numeric types |
| users | grp.users and grp.legacy_source_user_map | User IDs, names, contact values, password hashes, timestamps, and text addresses retained. Source activation/verification flags and an opaque row fingerprint are kept in the protected reconciliation table. Current accounts are set inactive, unverified, and PENDING. |
| users with a unique, valid address hierarchy | grp.user_addresses | Exact normalized name matches only; the geography trigger validates ancestry. CITY and VILLAGE retain their correct kinds. |
| emp_dept_map | grp.emp_dept_map and grp.staff_department_memberships | All source department relationships retained. Membership start time is the import snapshot time because no source relationship date exists. |
| emp_roles_map | grp.emp_roles_map and grp.staff_profiles | Designation ID/name retained. Staff profiles remain PENDING. employee_number is nullable because no source value exists. |
| ai_requests, ai_extractions | Matching grp tables | Source narratives, payloads, timestamps, and identifiers retained |
| tickets, ticket_assignments, ticket_status_history | Matching grp tables | IDs, details, assignments, status, and history retained |
| Empty source tables | No destination rows | The source tables contain no records |
| alembic_version | Excluded | Migration history is owned by Liquibase |

Phone/email values remain legacy user fields, not verified contact records. Password hashes remain stored but are unreadable to grp_app; the application authenticates through verified contacts. A legacy active/verified flag does not create a session or authorize access. No contact, session, application/system-role grant, reporting line, or official jurisdiction is inferred.

The source has no employee-number, work-office, or designated work-jurisdiction field. Government employee address fields are personal address data and are not copied into official staff jurisdictions. Department and designation relationships are mapped for all 126 employees; the 126 employees' supplied geographic text remains in grp.users. Only 171 of 352 personal addresses have a complete unique hierarchy for the strict current address table. The remaining 181 text addresses are preserved without fabricated geographic IDs.

## Seed and sequence behavior

seed/seed.sql is one transaction and is guarded to local grp_dev and named disposable test databases. It inserts owner reference data, source organization and civil geography, identities, compatible addresses, staff relationships, grievances, assignment/history, and AI rows in dependency order. It synchronizes sequences to the greater of the source next-ID watermark and current maximum ID. Existing mismatched IDs or values stop the transaction. The seed ledger records version and checksum; a matching previously applied version is detected before execution and treated as a no-op. A different recorded checksum requires the owner-authorized local reset.

The seed inserts an audit event in the same transaction. Audit triggers record only action and subject identifiers, never row values. Geography parent validity remains enforced on each inserted row, and parent/country updates retain cycle detection. The hierarchy lock is taken once per modifying statement rather than reacquired by every row trigger; this keeps concurrent hierarchy changes serialized during the 118k-row import.

## Local commands

Routine migrations and initialization:

    .\scripts\local-db.ps1 -Action migrate

Owner-authorized destructive local rebuild:

    .\scripts/local-db.ps1 -Action reset

Reset is constrained to the workspace's grp-ready PostgreSQL container, loopback port, named volume, and grp_dev database. It acquires the migration lock, verifies the admin owner, blocks and terminates connections, drops only grp_dev, recreates schema/extensions/permissions, applies Liquibase once, applies seed/seed.sql once, validates data/security counts, revokes temporary migration privileges, and grants grp_app access last. It never drops a Docker volume or changes cluster roles. Hosted Neon is not reachable through this workflow.

There is no backup or recovery path. If reset fails after dropping grp_dev, the partial database remains unavailable to grp_app. Correct the cause; if migrations and the full seed completed, `-Action finalize` rechecks every aggregate and checksum before restoring application access without another reset. Otherwise run the explicitly authorized reset again.

## Verification

The seed manifest accounts for 118,822 source rows, including the single excluded Alembic version row. It records 352 users (226 citizens, 126 government employees), 118,133 organizational/geographic units, 126 department links, 126 designation links, 171 uniquely mapped structured addresses, and the compatible grievance/assignment/history and AI rows. It also records that 181 structured addresses are unmapped, all imported accounts remain pending, and no app grants or staff jurisdictions are imported.

On 2026-12-16 the fresh test passed against disposable PostgreSQL: 36 changesets applied, two legacy data changesets filtered, Liquibase validation passed, all 118,821 source rows loaded atomically, and all 118,133 source geography relationships reconciled. Geography API, synthetic-provider citizen identity, one-submit processing, Officer-first routing, Supervisor fallback, dashboards, lifecycle, administrator/staff provisioning, authorization, audit, concurrency, rate limits, and session expiration passed. The populated GRP-026/027 upgrade preserved pre-existing identity, staff-profile, and legacy-map records; fail-fast behavior passed. The approved grp_dev reset completed and the local seed checksum test plus repeat migrate confirmed no duplicates, no extra audit event, zero pending changesets, and no seed SQL rerun. Current seed SHA-256: `2a718c8cdaf32289ede6d951150d92c69895bc297e83a1007e049688aa34d47b`.

The local verification scripts are `scripts/test-fresh-liquibase.ps1`, `scripts/test-populated-upgrade.ps1`, `scripts/test-local-db-failfast.ps1`, and `scripts/test-seed-idempotency.ps1`. The idempotency script operates only on the persistent local grp_dev after initialization. The identity, API, and lifecycle cases run inside the fresh disposable database test, so the private dataset is loaded only once per fresh test. No hosted database or live provider is part of these tests.

Verification status is updated after each local test run; no hosted database or provider is part of these tests.
