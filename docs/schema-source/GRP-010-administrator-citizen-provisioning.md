# GRP-010 administrator-created citizen accounts

Liquibase changeset: `GRP-010-administrator-citizen-provisioning-2026-12-13`.

## Database behavior

- `grp_api.admin_provision_citizen(...)` requires a current actor with `CITIZEN_PROVISION`, validates the service country and required profile/address values, rejects legacy contact collisions, and creates a pending citizen, unverified contacts and address in one transaction.
- `grp_api.activate_provisioned_citizen(bigint,uuid)` requires the citizen actor, the associated `CITIZEN_VERIFY` SMS challenge in `VERIFYING`, a verified active SMS contact and a complete pending citizen address. It consumes that challenge and activates the account without creating a session.
- Trigger-based audit remains in the existing transaction. The runtime role receives execute on these functions; it does not receive direct user insertion privilege.
- `CITIZEN_VERIFY` is added to the challenge purpose constraint. The backend encrypts the provider handle and binds verification to purpose, contact, expiry and challenge ID.

Existing geographic identifiers and relationships remain unchanged. A village identifier may occupy the required city/settlement address slot, consistent with the accepted rural-address behavior. The feature adds no new source reference data or hosted changes.

## Verification

The changeset applied to the persistent local `grp_dev` using `scripts/local-db.ps1 -Action migrate` after a verified local backup. Liquibase validation passed. Local catalog checks report 21 changesets, no direct `grp_app` user INSERT privilege, and execute privilege on both citizen functions. The fresh database and populated-upgrade scripts and the synthetic API/browser citizen lifecycle passed. See GRP-010 verification in GRP_AIENGINE for exact test commands and limitations.
