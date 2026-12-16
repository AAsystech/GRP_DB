-- Reconciliation key for owner-supplied local legacy exports.
-- This stores source identifiers and fingerprints only; authentication state,
-- role grants, staff eligibility and work jurisdiction are never inferred here.
CREATE TABLE grp.legacy_source_user_map (
  source_system varchar(40) NOT NULL,
  source_user_id bigint NOT NULL,
  local_user_id bigint NOT NULL UNIQUE REFERENCES grp.users(user_id),
  source_is_active boolean NOT NULL,
  source_fingerprint bytea NOT NULL CHECK (octet_length(source_fingerprint) = 32),
  imported_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (source_system, source_user_id)
);

REVOKE ALL ON TABLE grp.legacy_source_user_map FROM PUBLIC;
REVOKE ALL ON TABLE grp.legacy_source_user_map FROM grp_app;
