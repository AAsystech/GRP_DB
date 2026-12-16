-- GRP-016: seed bookkeeping and explicitly marked development-only coverage.
-- A synthetic jurisdiction is historical fixture data and cannot authorize work.
ALTER TABLE grp.staff_jurisdictions
  ADD COLUMN is_synthetic boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT staff_jurisdictions_synthetic_ended_check
    CHECK (NOT is_synthetic OR ends_at IS NOT NULL);
ALTER TABLE grp.department_jurisdictions
  ADD COLUMN is_synthetic boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT department_jurisdictions_synthetic_ended_check
    CHECK (NOT is_synthetic OR ends_at IS NOT NULL);

CREATE TABLE grp.local_seed_runs (
  seed_version varchar(80) PRIMARY KEY,
  sha256 bytea NOT NULL CHECK (octet_length(sha256)=32),
  applied_at timestamptz NOT NULL DEFAULT now(),
  source_rows integer NOT NULL CHECK (source_rows >= 0)
);
REVOKE ALL ON grp.local_seed_runs FROM PUBLIC,grp_app;
GRANT SELECT,INSERT ON grp.local_seed_runs TO grp_admin;

-- Historical CSV consumers required an apostrophe-prefixed phone code. The
-- consolidated seed stores the source value; normalize only that known export
-- artifact without changing the already-applied reference-data changeset.
UPDATE grp.countries
   SET phone_code=substring(phone_code FROM 2)
 WHERE phone_code ~ '^''[0-9]+';

