-- Administrator-controlled staff provisioning. Accounts cannot authenticate
-- until both contacts have independently passed provider OTP verification.
ALTER TABLE grp.auth_challenges DROP CONSTRAINT auth_challenges_purpose_check;
ALTER TABLE grp.auth_challenges ADD CONSTRAINT auth_challenges_purpose_check
  CHECK (purpose IN ('REGISTER','LOGIN','LINK','CHANGE','STEP_UP','STAFF_VERIFY'));

CREATE FUNCTION grp_api.admin_staff_options()
RETURNS TABLE(option_type text,option_id bigint,label text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT 'DEPARTMENT'::text,d.department_id,d.dept_name::text
  FROM grp.departments d
  WHERE d.is_active IS TRUE
    AND EXISTS (SELECT 1 FROM grp_api.current_application_access() a WHERE a.permission_code='STAFF_PROVISION')
  UNION ALL
  SELECT 'DESIGNATION'::text,r.role_id,r.role_name::text
  FROM grp.emp_roles r
  WHERE EXISTS (SELECT 1 FROM grp_api.current_application_access() a WHERE a.permission_code='STAFF_PROVISION')
$function$;
REVOKE ALL ON FUNCTION grp_api.admin_staff_options() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.admin_staff_options() TO grp_app;

CREATE FUNCTION grp_api.admin_provision_staff(
  p_first_name text,p_last_name text,p_mobile text,p_email text,
  p_employee_number text,p_designation_role_id bigint,p_department_id bigint,
  p_application_role text,p_jurisdiction_area_ids bigint[]
) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  actor_id bigint;
  provisioned_id bigint;
  designation_text text;
  application_role_id smallint;
  created_membership_id bigint;
BEGIN
  actor_id := NULLIF(current_setting('grp.actor_user_id',true),'')::bigint;
  IF actor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM grp_api.current_application_access() a WHERE a.permission_code='STAFF_PROVISION'
  ) THEN
    RAISE EXCEPTION 'staff provisioning is not permitted' USING ERRCODE='42501';
  END IF;
  IF p_first_name IS NULL OR btrim(p_first_name)='' OR length(p_first_name)>100 OR
     p_last_name IS NULL OR btrim(p_last_name)='' OR length(p_last_name)>100 OR
     p_mobile IS NULL OR p_email IS NULL OR p_employee_number IS NULL OR btrim(p_employee_number)='' OR
     length(p_employee_number)>100 OR p_application_role NOT IN ('OFFICER','SUPERVISOR') OR
     p_jurisdiction_area_ids IS NULL OR cardinality(p_jurisdiction_area_ids)<1 OR cardinality(p_jurisdiction_area_ids)>20 THEN
    RAISE EXCEPTION 'invalid staff provisioning request' USING ERRCODE='22023';
  END IF;
  IF cardinality(p_jurisdiction_area_ids) <> (SELECT count(DISTINCT area_id) FROM unnest(p_jurisdiction_area_ids) AS areas(area_id)) OR
     (SELECT count(*) FROM grp.geo_areas a WHERE a.area_id=ANY(p_jurisdiction_area_ids) AND a.is_active IS TRUE)
       <> cardinality(p_jurisdiction_area_ids) THEN
    RAISE EXCEPTION 'invalid staff jurisdiction' USING ERRCODE='22023';
  END IF;
  SELECT role_name INTO designation_text FROM grp.emp_roles WHERE role_id=p_designation_role_id;
  IF designation_text IS NULL OR NOT EXISTS (
      SELECT 1 FROM grp.departments WHERE department_id=p_department_id AND is_active IS TRUE
  ) THEN
    RAISE EXCEPTION 'invalid staff reference data' USING ERRCODE='22023';
  END IF;
  SELECT role_id INTO application_role_id FROM grp.application_roles WHERE role_code=p_application_role;
  IF application_role_id IS NULL THEN RAISE EXCEPTION 'invalid application role' USING ERRCODE='22023'; END IF;

  INSERT INTO grp.users(first_name,last_name,is_active,account_state,preferred_language,user_type)
    VALUES (btrim(p_first_name),btrim(p_last_name),true,'PENDING','en','2') RETURNING user_id INTO provisioned_id;
  INSERT INTO grp.user_contacts(user_id,channel,normalized_value)
    VALUES (provisioned_id,'SMS',p_mobile),(provisioned_id,'EMAIL',p_email);
  INSERT INTO grp.staff_profiles(user_id,employee_number,designation,employment_status)
    VALUES (provisioned_id,btrim(p_employee_number),designation_text,'PENDING');
  INSERT INTO grp.staff_department_memberships(user_id,department_id,is_primary)
    VALUES (provisioned_id,p_department_id,true) RETURNING membership_id INTO created_membership_id;
  INSERT INTO grp.staff_jurisdictions(membership_id,area_id)
    SELECT created_membership_id,area_id FROM unnest(p_jurisdiction_area_ids) AS areas(area_id);
  INSERT INTO grp.user_application_role_grants(user_id,role_id,granted_by)
    VALUES (provisioned_id,application_role_id,actor_id);
  RETURN provisioned_id;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.admin_provision_staff(text,text,text,text,text,bigint,bigint,text,bigint[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.admin_provision_staff(text,text,text,text,text,bigint,bigint,text,bigint[]) TO grp_app;

CREATE FUNCTION grp_api.activate_verified_staff(p_user_id bigint,p_challenge_id uuid)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  correlation uuid;
  both_verified boolean;
BEGIN
  correlation := NULLIF(current_setting('grp.correlation_id',true),'')::uuid;
  IF p_user_id IS NULL OR p_challenge_id IS NULL OR correlation IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_user_id OR
     NOT EXISTS (SELECT 1 FROM grp.auth_challenges h WHERE h.challenge_id=p_challenge_id
       AND h.user_id=p_user_id AND h.purpose='STAFF_VERIFY' AND h.state='VERIFYING') OR
     NOT EXISTS (SELECT 1 FROM grp.user_contacts c JOIN grp.auth_challenges h
       ON h.user_id=c.user_id AND h.channel=c.channel
       WHERE h.challenge_id=p_challenge_id AND c.user_id=p_user_id
         AND c.verified_at IS NOT NULL AND c.retired_at IS NULL) THEN
    RAISE EXCEPTION 'verified staff challenge context is required' USING ERRCODE='22023';
  END IF;
  UPDATE grp.auth_challenges SET state='CONSUMED',consumed_at=now()
    WHERE challenge_id=p_challenge_id AND user_id=p_user_id AND state='VERIFYING';
  SELECT count(*) FILTER (WHERE channel='SMS' AND verified_at IS NOT NULL) > 0 AND
         count(*) FILTER (WHERE channel='EMAIL' AND verified_at IS NOT NULL) > 0
    INTO both_verified FROM grp.user_contacts WHERE user_id=p_user_id AND retired_at IS NULL;
  IF both_verified THEN
    UPDATE grp.staff_profiles SET employment_status='ACTIVE' WHERE user_id=p_user_id AND employment_status='PENDING';
    IF NOT FOUND THEN RAISE EXCEPTION 'pending staff profile is unavailable' USING ERRCODE='22023'; END IF;
    UPDATE grp.users SET account_state='ACTIVE' WHERE user_id=p_user_id AND user_type='2' AND account_state='PENDING';
    IF NOT FOUND THEN RAISE EXCEPTION 'pending staff account is unavailable' USING ERRCODE='22023'; END IF;
  END IF;
  RETURN COALESCE(both_verified,false);
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.activate_verified_staff(bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.activate_verified_staff(bigint,uuid) TO grp_app;
