-- Align first-administrator bootstrap with the identity/application-role
-- separation: system_user is not a government employee and has no staff profile.
CREATE OR REPLACE FUNCTION grp_api.bootstrap_first_application_admin(p_user_id bigint)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  admin_role smallint;
  citizen_role smallint;
  correlation uuid;
BEGIN
  correlation := NULLIF(current_setting('grp.correlation_id',true),'')::uuid;
  IF p_user_id IS NULL OR NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_user_id
     OR correlation IS NULL THEN
    RAISE EXCEPTION 'bootstrap context is required' USING ERRCODE='22023';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('grp-first-application-admin',0));
  SELECT role_id INTO admin_role FROM grp.application_roles WHERE role_code='ADMINISTRATOR';
  IF admin_role IS NULL OR EXISTS (
    SELECT 1 FROM grp.user_application_role_grants WHERE role_id=admin_role AND revoked_at IS NULL
  ) THEN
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
     NOT EXISTS (SELECT 1 FROM grp.auth_sessions WHERE user_id=p_user_id AND revoked_at IS NULL
       AND expires_at>now() AND created_at>now()-interval '15 minutes') THEN
    PERFORM grp_audit.record_auth_failure(correlation,'UNAUTHORIZED');
    RETURN false;
  END IF;
  UPDATE grp.users SET user_type='3' WHERE user_id=p_user_id AND user_type='1';
  IF NOT FOUND THEN RETURN false; END IF;

  -- The prior active citizen grant is no longer valid for this system identity.
  SELECT role_id INTO citizen_role FROM grp.application_roles WHERE role_code='CITIZEN';
  IF citizen_role IS NOT NULL THEN
    UPDATE grp.user_application_role_grants SET revoked_at=now()
      WHERE user_id=p_user_id AND role_id=citizen_role AND revoked_at IS NULL;
  END IF;
  INSERT INTO grp.user_application_role_grants(user_id,role_id,granted_by)
    VALUES(p_user_id,admin_role,p_user_id);
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.bootstrap_first_application_admin(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.bootstrap_first_application_admin(bigint) TO grp_app;
