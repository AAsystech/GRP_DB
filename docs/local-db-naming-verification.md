# Local database naming verification

The current local application database is `grp_dev`; the earlier database is separately retained as `grp_dev_legacy`. The `docs/consolidation-report.md` record describes earlier validation at the time it was performed and is preserved as historical evidence.

The existing `grp_dev` was verified as owned by `grp_migration` and contained four previously applied Liquibase changesets. Repeat initialization completed successfully with zero changesets run. Before and after that operation, deterministic fingerprints of all 23 application, audit, checkpoint and Liquibase tables and all 13 sequences were identical. The canonical seed, changelog files and local `.env` were byte-for-byte unchanged. The configured local port remained 55435. No operation connected to or altered `grp_dev_legacy`.

A clean copy with its own local `grpverify` Docker project and empty volume initialized successfully. PostgreSQL's initial bootstrap created `grp_dev` and transferred ownership to `grp_migration`. Inspection showed only `postgres` and `grp_dev` as connectable non-template databases; `grp_migration` had database CREATE privilege. The initial seed contained 126 employees and 126 jurisdiction mappings, and Liquibase recorded four changesets. The complete database, checkpoint, runtime-security and repeat-initialization test suite passed in the disposable project.

The first disposable startup attempt exposed a race while PostgreSQL restarted after bootstrap. It failed before migrations; the local target check was updated to retry the maintenance connection while retaining container, project, volume and loopback validation. A new empty disposable volume then initialized successfully.

Reset checks rejected a missing confirmation switch, a `grp_dev_legacy` target and a disposable `grp_dev` with an active connection. A confirmed reset was exercised only in the disposable project; its `grp_dev` was dropped and a subsequent initialization recreated and initialized it successfully. A mismatched owner was also rejected in the disposable project, after which its owner was restored. The user's existing `grp_dev` and `grp_dev_legacy` were never reset or recreated.

Search of active repository files found no remaining references to the former consolidated database name. Existing Liquibase changeset identifiers, checksums and historical validation reports were not edited.
