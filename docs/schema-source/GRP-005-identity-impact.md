# GRP-005 database planning

Status: draft; no schema change or hosted access approved. Canonical detailed assessment: `../../../GRP_AIENGINE/docs/specs/GRP-005-citizen-identity-profile/database-impact.md`; specification: `../../../GRP_AIENGINE/docs/specs/GRP-005-citizen-identity-profile/spec.md`.

Preserve immutable baseline and existing `grp.users` IDs and foreign keys. Assess mandatory password and profile fields, non-unique contact indexes, countries, user roles, legacy consumers and application grants. Design an authoritative verified-contact association and durable session/challenge records only where justified; no dummy passwords or data and no automatic claim of existing unverified users. Separate contact status from official identity. Use reviewed, compatible Liquibase-only migrations, minimally scoped grants and applicable RLS as defense in depth.

Preflight duplicate/legacy collisions, define safe rollback or forward recovery and backup approach, and prove fresh installation, populated upgrade, constraints, access policies, injected failure, concurrent linking and existing consumer compatibility on disposable PostgreSQL. Actual production/staging state remains unverified and hosted changes require separate authorization.
