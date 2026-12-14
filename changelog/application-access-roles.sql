-- Application authorization is independent of government job designations
-- (emp_roles) and the legacy system-role catalog. No privileged user is seeded.
CREATE TABLE grp.application_roles (
  role_id smallint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  role_code varchar(32) NOT NULL UNIQUE CHECK (role_code IN ('ADMINISTRATOR','OFFICER','SUPERVISOR')),
  display_name_en varchar(80) NOT NULL,
  display_name_te varchar(120) NOT NULL
);

CREATE TABLE grp.application_permissions (
  permission_code varchar(100) PRIMARY KEY,
  description text NOT NULL
);

CREATE TABLE grp.application_role_permissions (
  role_id smallint NOT NULL REFERENCES grp.application_roles(role_id),
  permission_code varchar(100) NOT NULL REFERENCES grp.application_permissions(permission_code),
  PRIMARY KEY(role_id,permission_code)
);

CREATE TABLE grp.user_application_role_grants (
  grant_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  role_id smallint NOT NULL REFERENCES grp.application_roles(role_id),
  granted_by bigint REFERENCES grp.users(user_id),
  granted_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  CHECK (revoked_at IS NULL OR revoked_at >= granted_at)
);
CREATE UNIQUE INDEX user_application_role_grants_active_idx
  ON grp.user_application_role_grants(user_id,role_id) WHERE revoked_at IS NULL;

INSERT INTO grp.application_roles(role_code,display_name_en,display_name_te) VALUES
  ('ADMINISTRATOR','Administrator','నిర్వాహకుడు'),
  ('OFFICER','Officer','అధికారి'),
  ('SUPERVISOR','Supervisor','పర్యవేక్షకుడు');

INSERT INTO grp.application_permissions(permission_code,description) VALUES
  ('ADMIN_DASHBOARD','View the administrator application area.'),
  ('OFFICER_DASHBOARD','View the officer application area.'),
  ('SUPERVISOR_DASHBOARD','View the supervisor application area.'),
  ('CITIZEN_PROVISION','Provision citizen accounts through approved administrator workflows.'),
  ('STAFF_PROVISION','Provision staff accounts through approved administrator workflows.');

INSERT INTO grp.application_role_permissions(role_id,permission_code)
SELECT r.role_id,p.permission_code
FROM grp.application_roles r
JOIN grp.application_permissions p ON
  (r.role_code='ADMINISTRATOR' AND p.permission_code IN ('ADMIN_DASHBOARD','CITIZEN_PROVISION','STAFF_PROVISION')) OR
  (r.role_code='OFFICER' AND p.permission_code='OFFICER_DASHBOARD') OR
  (r.role_code='SUPERVISOR' AND p.permission_code='SUPERVISOR_DASHBOARD');

CREATE TRIGGER audit_application_role_grants AFTER INSERT OR UPDATE OR DELETE
  ON grp.user_application_role_grants FOR EACH ROW EXECUTE FUNCTION grp_audit.capture_identity_change();

-- Staff authentication may check active/inactive state without direct access
-- to employment records or role-grant tables.
GRANT SELECT (employment_status) ON grp.staff_profiles TO grp_app;

REVOKE ALL ON grp.application_roles,grp.application_permissions,
  grp.application_role_permissions,grp.user_application_role_grants FROM PUBLIC,grp_app;

CREATE FUNCTION grp_api.current_application_access()
RETURNS TABLE(role_code varchar,permission_code varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT r.role_code,p.permission_code
  FROM grp.user_application_role_grants g
  JOIN grp.application_roles r ON r.role_id=g.role_id
  JOIN grp.application_role_permissions rp ON rp.role_id=r.role_id
  JOIN grp.application_permissions p ON p.permission_code=rp.permission_code
  JOIN grp.users u ON u.user_id=g.user_id AND u.account_state='ACTIVE'
    AND u.is_active IS TRUE AND u.user_type='2'
  JOIN grp.staff_profiles s ON s.user_id=u.user_id AND s.employment_status='ACTIVE'
  WHERE g.user_id=NULLIF(current_setting('grp.actor_user_id',true),'')::bigint
    AND g.revoked_at IS NULL
    AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
      AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
    AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
      AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
$function$;
REVOKE ALL ON FUNCTION grp_api.current_application_access() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_application_access() TO grp_app;

CREATE FUNCTION grp_api.current_staff_dashboard()
RETURNS TABLE(first_name varchar,last_name varchar,designation varchar,department_names text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT u.first_name,u.last_name,s.designation,
    COALESCE(array_agg(DISTINCT d.dept_name) FILTER (WHERE d.dept_name IS NOT NULL),ARRAY[]::text[])
  FROM grp.users u
  JOIN grp.staff_profiles s ON s.user_id=u.user_id AND s.employment_status='ACTIVE'
  LEFT JOIN grp.staff_department_memberships m ON m.user_id=u.user_id AND m.ends_at IS NULL
  LEFT JOIN grp.departments d ON d.department_id=m.department_id
  WHERE u.user_id=NULLIF(current_setting('grp.actor_user_id',true),'')::bigint
    AND u.user_type='2' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
    AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
      AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
    AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
      AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
    AND EXISTS (SELECT 1 FROM grp.user_application_role_grants g JOIN grp.application_role_permissions rp ON rp.role_id=g.role_id
      WHERE g.user_id=u.user_id AND g.revoked_at IS NULL
        AND rp.permission_code IN ('ADMIN_DASHBOARD','OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD'))
  GROUP BY u.user_id,s.designation
$function$;
REVOKE ALL ON FUNCTION grp_api.current_staff_dashboard() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_staff_dashboard() TO grp_app;

CREATE FUNCTION grp_api.current_staff_work_queue()
RETURNS TABLE(ticket_id bigint,ticket_number varchar,title varchar,current_status varchar,priority varchar,created_at timestamp without time zone)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT DISTINCT ON (t.ticket_id) t.ticket_id,t.ticket_number,t.title,t.current_status,t.priority,t.created_at
  FROM grp.tickets t
  JOIN grp.ticket_assignments a ON a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL
  WHERE (
    (a.assigned_to_user_id=NULLIF(current_setting('grp.actor_user_id',true),'')::bigint AND EXISTS (
      SELECT 1 FROM grp.user_application_role_grants g JOIN grp.application_roles r ON r.role_id=g.role_id
      WHERE g.user_id=a.assigned_to_user_id AND g.revoked_at IS NULL AND r.role_code='OFFICER'))
    OR EXISTS (
      SELECT 1 FROM grp.staff_reporting_lines h
      JOIN grp.user_application_role_grants g ON g.user_id=h.supervisor_id AND g.revoked_at IS NULL
      JOIN grp.application_roles r ON r.role_id=g.role_id AND r.role_code='SUPERVISOR'
      WHERE h.subordinate_id=a.assigned_to_user_id AND h.supervisor_id=NULLIF(current_setting('grp.actor_user_id',true),'')::bigint
        AND h.ends_at IS NULL))
  ORDER BY t.ticket_id,a.assigned_at DESC
$function$;
REVOKE ALL ON FUNCTION grp_api.current_staff_work_queue() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_staff_work_queue() TO grp_app;
