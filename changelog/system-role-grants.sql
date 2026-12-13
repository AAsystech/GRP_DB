-- System-administration roles and employee designations are separate source
-- namespaces. No account receives a role or permission through this migration.
CREATE TABLE grp.system_role_permissions (
  system_role_id integer NOT NULL REFERENCES grp.sys_user_roles(id),
  permission_code varchar(100) NOT NULL REFERENCES grp.permissions(permission_code),
  PRIMARY KEY(system_role_id,permission_code)
);
CREATE TABLE grp.system_role_grants (
  grant_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  system_role_id integer NOT NULL REFERENCES grp.sys_user_roles(id),
  granted_by bigint REFERENCES grp.users(user_id),
  granted_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  CHECK (revoked_at IS NULL OR revoked_at >= granted_at)
);
CREATE UNIQUE INDEX system_role_grants_active_idx ON grp.system_role_grants(user_id,system_role_id) WHERE revoked_at IS NULL;
CREATE TRIGGER audit_system_role_grants AFTER INSERT OR UPDATE OR DELETE ON grp.system_role_grants
  FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
CREATE TRIGGER audit_system_role_permissions AFTER INSERT OR UPDATE OR DELETE ON grp.system_role_permissions
  FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();
