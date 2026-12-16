-- GRP-017: one explicit four-role authorization model.
-- Existing role IDs are immutable: 1=ADMINISTRATOR, 2=OFFICER, 3=SUPERVISOR.
DO $role_preflight$
BEGIN
  IF EXISTS (SELECT 1 FROM grp.application_roles WHERE role_id=4 AND role_code<>'CITIZEN')
     OR EXISTS (SELECT 1 FROM grp.application_roles WHERE role_code='CITIZEN' AND role_id<>4) THEN
    RAISE EXCEPTION 'application role identifier conflict';
  END IF;
END;
$role_preflight$;
ALTER TABLE grp.application_roles DROP CONSTRAINT application_roles_role_code_check;
ALTER TABLE grp.application_roles ADD CONSTRAINT application_roles_role_code_check
  CHECK (role_code IN ('ADMINISTRATOR','OFFICER','SUPERVISOR','CITIZEN'));
INSERT INTO grp.application_roles(role_id,role_code,display_name_en,display_name_te)
OVERRIDING SYSTEM VALUE
VALUES (4,'CITIZEN','Citizen','పౌరుడు')
ON CONFLICT (role_id) DO NOTHING;
DO $role_check$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM grp.application_roles WHERE role_id=4 AND role_code='CITIZEN')
     OR (SELECT count(*) FROM grp.application_roles WHERE role_code IN
       ('ADMINISTRATOR','OFFICER','SUPERVISOR','CITIZEN'))<>4 THEN
    RAISE EXCEPTION 'four application role definitions are incomplete';
  END IF;
END;
$role_check$;
SELECT setval(pg_get_serial_sequence('grp.application_roles','role_id'),
  GREATEST((SELECT last_value FROM grp.application_roles_role_id_seq),4),true);

INSERT INTO grp.application_permissions(permission_code,description) VALUES
  ('CITIZEN_DASHBOARD','View the citizen application area.'),
  ('CITIZEN_PROFILE_READ','Read the authenticated citizen profile.'),
  ('CITIZEN_PROFILE_UPDATE','Update the authenticated citizen profile.'),
  ('CITIZEN_GRIEVANCE_SUBMIT','Submit a grievance for the authenticated citizen.'),
  ('CITIZEN_GRIEVANCE_READ','Read grievances owned by the authenticated citizen.')
ON CONFLICT (permission_code) DO NOTHING;
DO $permission_check$
BEGIN
  IF EXISTS (SELECT 1 FROM (VALUES
    ('CITIZEN_DASHBOARD'),('CITIZEN_PROFILE_READ'),('CITIZEN_PROFILE_UPDATE'),
    ('CITIZEN_GRIEVANCE_SUBMIT'),('CITIZEN_GRIEVANCE_READ')) required(permission_code)
    WHERE NOT EXISTS (SELECT 1 FROM grp.application_permissions p
      WHERE p.permission_code=required.permission_code)) THEN
    RAISE EXCEPTION 'citizen permission definitions are incomplete';
  END IF;
END;
$permission_check$;
INSERT INTO grp.application_role_permissions(role_id,permission_code)
SELECT 4,p.permission_code FROM grp.application_permissions p
WHERE p.permission_code IN ('CITIZEN_DASHBOARD','CITIZEN_PROFILE_READ',
  'CITIZEN_PROFILE_UPDATE','CITIZEN_GRIEVANCE_SUBMIT','CITIZEN_GRIEVANCE_READ')
ON CONFLICT DO NOTHING;

CREATE FUNCTION grp_api.staff_application_scope_valid(p_user_id bigint)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  WITH RECURSIVE pairs AS (
    SELECT m.membership_id,m.department_id,sj.area_id AS staff_area_id,dj.area_id AS department_area_id
      FROM grp.staff_department_memberships m
      JOIN grp.staff_jurisdictions sj ON sj.membership_id=m.membership_id
        AND sj.ends_at IS NULL AND sj.is_synthetic IS FALSE
      JOIN grp.department_jurisdictions dj ON dj.department_id=m.department_id
        AND dj.ends_at IS NULL AND dj.is_synthetic IS FALSE
      JOIN grp.geo_areas sa ON sa.area_id=sj.area_id AND sa.is_active IS TRUE
      JOIN grp.geo_areas da ON da.area_id=dj.area_id AND da.is_active IS TRUE
     WHERE m.user_id=p_user_id AND m.ends_at IS NULL AND m.starts_at<=now()
  ), area_paths(membership_id,department_id,staff_area_id,department_area_id,path_kind,area_id,depth) AS (
    SELECT membership_id,department_id,staff_area_id,department_area_id,'STAFF'::text,staff_area_id,0 FROM pairs
    UNION ALL
    SELECT membership_id,department_id,staff_area_id,department_area_id,'DEPARTMENT'::text,department_area_id,0 FROM pairs
    UNION ALL
    SELECT p.membership_id,p.department_id,p.staff_area_id,p.department_area_id,p.path_kind,
      parent.parent_area_id,p.depth+1
      FROM area_paths p JOIN grp.geo_areas parent ON parent.area_id=p.area_id AND parent.is_active IS TRUE
     WHERE parent.parent_area_id IS NOT NULL AND p.depth<32
  )
  SELECT EXISTS (SELECT 1 FROM area_paths p WHERE
    (p.path_kind='STAFF' AND p.area_id=p.department_area_id) OR
    (p.path_kind='DEPARTMENT' AND p.area_id=p.staff_area_id))
$function$;
REVOKE ALL ON FUNCTION grp_api.staff_application_scope_valid(bigint) FROM PUBLIC;

CREATE OR REPLACE FUNCTION grp_api.current_application_access()
RETURNS TABLE(role_code varchar,permission_code varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT r.role_code,p.permission_code
    FROM grp.user_application_role_grants g
    JOIN grp.application_roles r ON r.role_id=g.role_id
    JOIN grp.application_role_permissions rp ON rp.role_id=r.role_id
    JOIN grp.application_permissions p ON p.permission_code=rp.permission_code
    JOIN grp.users u ON u.user_id=g.user_id AND u.account_state='ACTIVE' AND u.is_active IS TRUE
   WHERE g.user_id=NULLIF(current_setting('grp.actor_user_id',true),'')::bigint
     AND g.revoked_at IS NULL
     AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
       AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
     AND (
       (r.role_code='CITIZEN' AND u.user_type='1'
        AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles s WHERE s.user_id=u.user_id)
        AND EXISTS (SELECT 1 FROM grp.user_addresses a WHERE a.user_id=u.user_id AND a.valid_to IS NULL))
       OR
       (r.role_code='ADMINISTRATOR' AND u.user_type IN ('2','3')
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND (u.user_type='3' OR EXISTS (SELECT 1 FROM grp.staff_profiles s
          WHERE s.user_id=u.user_id AND s.employment_status='ACTIVE')))
       OR
       (r.role_code IN ('OFFICER','SUPERVISOR') AND u.user_type='2'
        AND EXISTS (SELECT 1 FROM grp.staff_profiles s WHERE s.user_id=u.user_id
          AND s.employment_status='ACTIVE')
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND grp_api.staff_application_scope_valid(u.user_id)
        AND (r.role_code='OFFICER' OR EXISTS (SELECT 1 FROM grp.staff_reporting_lines h
          JOIN grp.staff_profiles subordinate ON subordinate.user_id=h.subordinate_id
            AND subordinate.employment_status='ACTIVE'
          JOIN grp.users subordinate_user ON subordinate_user.user_id=subordinate.user_id
            AND subordinate_user.account_state='ACTIVE' AND subordinate_user.is_active IS TRUE
         WHERE h.supervisor_id=u.user_id AND h.ends_at IS NULL)))
     )
$function$;
REVOKE ALL ON FUNCTION grp_api.current_application_access() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_application_access() TO grp_app;

-- Citizen permissions are granted in the same transaction that activates a
-- fully verified citizen with a current address. Legacy user_type alone grants nothing.
CREATE FUNCTION grp_api.grant_active_citizen_application_role() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE citizen_role smallint;
BEGIN
  IF NEW.user_type='1' AND NEW.account_state='ACTIVE' AND NEW.is_active IS TRUE
     AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=NEW.user_id
       AND c.channel='SMS' AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
     AND EXISTS (SELECT 1 FROM grp.user_addresses a WHERE a.user_id=NEW.user_id AND a.valid_to IS NULL) THEN
    SELECT role_id INTO citizen_role FROM grp.application_roles WHERE role_code='CITIZEN';
    IF citizen_role IS NULL THEN RAISE EXCEPTION 'citizen application role is unavailable'; END IF;
    INSERT INTO grp.user_application_role_grants(user_id,role_id)
      VALUES(NEW.user_id,citizen_role) ON CONFLICT (user_id,role_id) WHERE revoked_at IS NULL DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.grant_active_citizen_application_role() FROM PUBLIC;
CREATE TRIGGER grant_active_citizen_application_role
  AFTER INSERT OR UPDATE OF account_state,is_active,user_type ON grp.users
  FOR EACH ROW EXECUTE FUNCTION grp_api.grant_active_citizen_application_role();

-- Existing active citizens are migrated only when contact and address evidence
-- already exists. The trigger audit remains transactional and correlated.
SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000017',true);
INSERT INTO grp.user_application_role_grants(user_id,role_id)
SELECT u.user_id,r.role_id FROM grp.users u
JOIN grp.application_roles r ON r.role_code='CITIZEN'
WHERE u.user_type='1' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
  AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
    AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
  AND EXISTS (SELECT 1 FROM grp.user_addresses a WHERE a.user_id=u.user_id AND a.valid_to IS NULL)
ON CONFLICT (user_id,role_id) WHERE revoked_at IS NULL DO NOTHING;

-- First administrator promotion creates a system_user identity. It never
-- fabricates government employment or an official designation.
CREATE OR REPLACE FUNCTION grp_api.bootstrap_first_application_admin(p_user_id bigint)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE admin_role smallint; citizen_role smallint; correlation uuid;
BEGIN
  correlation := NULLIF(current_setting('grp.correlation_id',true),'')::uuid;
  IF p_user_id IS NULL OR NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_user_id
     OR correlation IS NULL THEN
    RAISE EXCEPTION 'bootstrap context is required' USING ERRCODE='22023';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('grp-first-application-admin',0));
  SELECT role_id INTO admin_role FROM grp.application_roles WHERE role_code='ADMINISTRATOR';
  SELECT role_id INTO citizen_role FROM grp.application_roles WHERE role_code='CITIZEN';
  IF admin_role IS NULL OR EXISTS (SELECT 1 FROM grp.user_application_role_grants
      WHERE role_id=admin_role AND revoked_at IS NULL) THEN
    PERFORM grp_audit.record_auth_failure(correlation,'UNAUTHORIZED');
    RETURN false;
  END IF;
  PERFORM 1 FROM grp.users WHERE user_id=p_user_id AND user_type='1'
    AND account_state='ACTIVE' AND is_active IS TRUE FOR UPDATE;
  IF NOT FOUND OR EXISTS (SELECT 1 FROM grp.staff_profiles WHERE user_id=p_user_id) OR
     NOT EXISTS (SELECT 1 FROM grp.user_contacts WHERE user_id=p_user_id AND channel='SMS'
       AND verified_at IS NOT NULL AND retired_at IS NULL) OR
     NOT EXISTS (SELECT 1 FROM grp.user_contacts WHERE user_id=p_user_id AND channel='EMAIL'
       AND verified_at IS NOT NULL AND retired_at IS NULL) OR
     NOT EXISTS (SELECT 1 FROM grp.user_addresses WHERE user_id=p_user_id AND valid_to IS NULL) OR
     NOT EXISTS (SELECT 1 FROM grp.auth_sessions WHERE user_id=p_user_id AND revoked_at IS NULL
       AND expires_at>now() AND created_at>now()-interval '15 minutes') THEN
    PERFORM grp_audit.record_auth_failure(correlation,'UNAUTHORIZED');
    RETURN false;
  END IF;
  UPDATE grp.users SET user_type='3' WHERE user_id=p_user_id AND user_type='1';
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE grp.user_application_role_grants SET revoked_at=now()
    WHERE user_id=p_user_id AND role_id=citizen_role AND revoked_at IS NULL;
  INSERT INTO grp.user_application_role_grants(user_id,role_id,granted_by)
    VALUES(p_user_id,admin_role,p_user_id);
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.bootstrap_first_application_admin(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.bootstrap_first_application_admin(bigint) TO grp_app;

