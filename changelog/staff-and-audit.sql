-- Staff and audit structures; no reference data or privileged users are seeded.
CREATE TABLE grp.permissions (
  permission_code varchar(100) PRIMARY KEY,
  description text NOT NULL
);
CREATE TABLE grp.role_permissions (
  role_id bigint NOT NULL REFERENCES grp.emp_roles(role_id),
  permission_code varchar(100) NOT NULL REFERENCES grp.permissions(permission_code),
  PRIMARY KEY (role_id, permission_code)
);
CREATE TABLE grp.user_role_grants (
  grant_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  role_id bigint NOT NULL REFERENCES grp.emp_roles(role_id),
  granted_by bigint REFERENCES grp.users(user_id),
  granted_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  CHECK (revoked_at IS NULL OR revoked_at >= granted_at)
);
CREATE UNIQUE INDEX user_role_grants_active_idx ON grp.user_role_grants(user_id, role_id) WHERE revoked_at IS NULL;
CREATE TABLE grp.staff_profiles (
  user_id bigint PRIMARY KEY REFERENCES grp.users(user_id),
  employee_number varchar(100) NOT NULL UNIQUE,
  designation varchar(150) NOT NULL,
  employment_status varchar(20) NOT NULL CHECK (employment_status IN ('PENDING','ACTIVE','INACTIVE')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE grp.staff_department_memberships (
  membership_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.staff_profiles(user_id),
  department_id bigint NOT NULL REFERENCES grp.departments(department_id),
  org_unit_id bigint REFERENCES grp.org_units(org_unit_id),
  is_primary boolean NOT NULL DEFAULT false,
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX staff_department_current_idx ON grp.staff_department_memberships(user_id, department_id) WHERE ends_at IS NULL;
CREATE UNIQUE INDEX staff_department_primary_idx ON grp.staff_department_memberships(user_id) WHERE is_primary AND ends_at IS NULL;
CREATE TABLE grp.department_jurisdictions (
  department_jurisdiction_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  department_id bigint NOT NULL REFERENCES grp.departments(department_id),
  area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX department_jurisdictions_current_idx ON grp.department_jurisdictions(department_id,area_id) WHERE ends_at IS NULL;
CREATE TABLE grp.staff_jurisdictions (
  staff_jurisdiction_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  membership_id bigint NOT NULL REFERENCES grp.staff_department_memberships(membership_id),
  area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX staff_jurisdictions_current_idx ON grp.staff_jurisdictions(membership_id,area_id) WHERE ends_at IS NULL;
CREATE TABLE grp.staff_reporting_lines (
  reporting_line_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  subordinate_id bigint NOT NULL REFERENCES grp.staff_profiles(user_id),
  supervisor_id bigint NOT NULL REFERENCES grp.staff_profiles(user_id),
  starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz,
  CHECK (subordinate_id <> supervisor_id),
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE UNIQUE INDEX staff_reporting_current_idx ON grp.staff_reporting_lines(subordinate_id) WHERE ends_at IS NULL;

-- The role owning this function also owns the tables. The fixed search path and
-- qualified names prevent caller-controlled object resolution. No row data is logged.
-- The application role has no direct permissions on the audited tables yet.
CREATE FUNCTION grp_audit.capture_identity_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
DECLARE
  audit_correlation uuid;
  audit_actor bigint;
  row_content jsonb;
  subject_key text;
BEGIN
  audit_correlation := NULLIF(current_setting('grp.correlation_id', true), '')::uuid;
  audit_actor := NULLIF(current_setting('grp.actor_user_id', true), '')::bigint;
  IF audit_correlation IS NULL THEN
    RAISE EXCEPTION 'audit correlation is required' USING ERRCODE = '22023';
  END IF;
  row_content := CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
  subject_key := COALESCE(row_content->>'user_id', row_content->>'area_id',
    row_content->>'membership_id', row_content->>'department_id', row_content->>'role_id',
    row_content->>'subordinate_id', row_content->>'permission_code', row_content->>'session_id');
  INSERT INTO grp_audit.events(actor_user_id, action, subject_type, subject_id, correlation_id, outcome)
    VALUES (audit_actor, TG_OP, TG_TABLE_NAME, subject_key, audit_correlation, 'SUCCESS');
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$function$;
REVOKE ALL ON FUNCTION grp_audit.capture_identity_change() FROM PUBLIC;

CREATE TRIGGER audit_users AFTER INSERT OR UPDATE OR DELETE ON grp.users FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_contacts AFTER INSERT OR UPDATE OR DELETE ON grp.user_contacts FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_addresses AFTER INSERT OR UPDATE OR DELETE ON grp.user_addresses FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_sessions AFTER INSERT OR UPDATE OR DELETE ON grp.auth_sessions FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_staff AFTER INSERT OR UPDATE OR DELETE ON grp.staff_profiles FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_role_grants AFTER INSERT OR UPDATE OR DELETE ON grp.user_role_grants FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_memberships AFTER INSERT OR UPDATE OR DELETE ON grp.staff_department_memberships FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_geo AFTER INSERT OR UPDATE OR DELETE ON grp.geo_areas FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_department_jurisdictions AFTER INSERT OR UPDATE OR DELETE ON grp.department_jurisdictions FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_staff_jurisdictions AFTER INSERT OR UPDATE OR DELETE ON grp.staff_jurisdictions FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_reporting AFTER INSERT OR UPDATE OR DELETE ON grp.staff_reporting_lines FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_permissions AFTER INSERT OR UPDATE OR DELETE ON grp.permissions FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_role_permissions AFTER INSERT OR UPDATE OR DELETE ON grp.role_permissions FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();

-- Shared database credentials cannot prove actor identity. API authorization and
-- transactional actor binding remain mandatory. No production readiness implied.
