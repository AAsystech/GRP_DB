-- GRP-005 incremental local identity foundation. No data import or account activation.
-- The existing users ID and legacy values remain intact; verified contacts are new records.
CREATE SCHEMA grp_audit AUTHORIZATION grp_migration;
REVOKE ALL ON SCHEMA grp_audit FROM PUBLIC;

ALTER TABLE grp.users ALTER COLUMN email DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN password_hash DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN address_line1 DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN city DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN state DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN postal_code DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN sub_district DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN district DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN local_body DROP NOT NULL;
ALTER TABLE grp.users ALTER COLUMN country_id DROP NOT NULL;
ALTER TABLE grp.users ADD COLUMN account_state varchar(16) NOT NULL DEFAULT 'PENDING'
  CHECK (account_state IN ('PENDING','ACTIVE','DEACTIVATED'));
ALTER TABLE grp.users ADD COLUMN preferred_language varchar(2) NOT NULL DEFAULT 'en'
  CHECK (preferred_language IN ('en','te'));

CREATE TABLE grp.geo_areas (
  area_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  country_id bigint NOT NULL REFERENCES grp.countries(country_id),
  parent_area_id bigint,
  area_kind varchar(24) NOT NULL CHECK (area_kind IN ('COUNTRY','STATE','DISTRICT','SUB_DISTRICT','LOCAL_BODY','CITY','OTHER')),
  official_code varchar(100) NOT NULL,
  name_en varchar(200) NOT NULL,
  name_te varchar(200),
  source_name varchar(200) NOT NULL,
  source_version varchar(100) NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  UNIQUE (country_id, area_id),
  UNIQUE (country_id, source_name, official_code),
  FOREIGN KEY (country_id, parent_area_id) REFERENCES grp.geo_areas(country_id, area_id),
  CHECK (area_id IS DISTINCT FROM parent_area_id),
  CHECK ((area_kind = 'COUNTRY' AND parent_area_id IS NULL) OR (area_kind <> 'COUNTRY' AND parent_area_id IS NOT NULL))
);
CREATE INDEX geo_areas_parent_active_idx ON grp.geo_areas(parent_area_id, is_active, name_en);

CREATE TABLE grp.user_contacts (
  contact_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  channel varchar(10) NOT NULL CHECK (channel IN ('SMS','EMAIL')),
  normalized_value varchar(320) NOT NULL,
  verified_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  retired_at timestamptz,
  CHECK (retired_at IS NULL OR retired_at >= created_at)
);
CREATE UNIQUE INDEX user_contacts_active_unique_idx ON grp.user_contacts(channel, normalized_value) WHERE retired_at IS NULL;
CREATE UNIQUE INDEX user_contacts_one_channel_idx ON grp.user_contacts(user_id, channel) WHERE retired_at IS NULL;

CREATE TABLE grp.user_addresses (
  address_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  country_id bigint NOT NULL REFERENCES grp.countries(country_id),
  state_area_id bigint NOT NULL,
  district_area_id bigint NOT NULL,
  sub_district_area_id bigint NOT NULL,
  local_body_area_id bigint NOT NULL,
  city_area_id bigint NOT NULL,
  address_line1 varchar(255) NOT NULL,
  address_line2 varchar(255),
  postal_code varchar(20) NOT NULL,
  valid_from timestamptz NOT NULL DEFAULT now(),
  valid_to timestamptz,
  CHECK (valid_to IS NULL OR valid_to > valid_from),
  FOREIGN KEY (country_id, state_area_id) REFERENCES grp.geo_areas(country_id, area_id),
  FOREIGN KEY (country_id, district_area_id) REFERENCES grp.geo_areas(country_id, area_id),
  FOREIGN KEY (country_id, sub_district_area_id) REFERENCES grp.geo_areas(country_id, area_id),
  FOREIGN KEY (country_id, local_body_area_id) REFERENCES grp.geo_areas(country_id, area_id),
  FOREIGN KEY (country_id, city_area_id) REFERENCES grp.geo_areas(country_id, area_id)
);
CREATE UNIQUE INDEX user_addresses_one_current_idx ON grp.user_addresses(user_id) WHERE valid_to IS NULL;

CREATE TABLE grp.auth_challenges (
  challenge_id uuid PRIMARY KEY,
  user_id bigint REFERENCES grp.users(user_id),
  purpose varchar(16) NOT NULL CHECK (purpose IN ('REGISTER','LOGIN','LINK','CHANGE','STEP_UP')),
  channel varchar(10) NOT NULL CHECK (channel IN ('SMS','EMAIL')),
  contact_hmac bytea NOT NULL CHECK (octet_length(contact_hmac) = 32),
  binding_hmac bytea NOT NULL CHECK (octet_length(binding_hmac) = 32),
  provider_request_ciphertext bytea,
  key_id varchar(100) NOT NULL,
  state varchar(16) NOT NULL CHECK (state IN ('PENDING','VERIFYING','VERIFIED','CONSUMED','FAILED','EXPIRED','UNCERTAIN')),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz,
  CHECK (expires_at > created_at),
  CHECK ((state = 'CONSUMED') = (consumed_at IS NOT NULL))
);
CREATE INDEX auth_challenges_expiry_idx ON grp.auth_challenges(expires_at);
CREATE INDEX auth_challenges_contact_idx ON grp.auth_challenges(contact_hmac, created_at);

CREATE TABLE grp.auth_sessions (
  session_id uuid PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  token_digest bytea NOT NULL UNIQUE CHECK (octet_length(token_digest) = 32),
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  CHECK (expires_at > created_at)
);
CREATE INDEX auth_sessions_active_idx ON grp.auth_sessions(user_id, expires_at) WHERE revoked_at IS NULL;

CREATE TABLE grp_audit.events (
  event_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  actor_user_id bigint REFERENCES grp.users(user_id),
  action varchar(100) NOT NULL,
  subject_type varchar(80) NOT NULL,
  subject_id varchar(100),
  correlation_id uuid NOT NULL,
  outcome varchar(24) NOT NULL
);
CREATE INDEX audit_events_subject_idx ON grp_audit.events(subject_type, subject_id, occurred_at);
CREATE INDEX audit_events_correlation_idx ON grp_audit.events(correlation_id);

-- No app grants are added yet: activation, scoped authorization, transactional audit,
-- ancestry checks, and the authentication services are not complete.
