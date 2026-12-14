-- Administrator-assisted citizen creation remains pending until the citizen
-- proves control of the provisioned mobile number through OTP.
ALTER TABLE grp.auth_challenges DROP CONSTRAINT auth_challenges_purpose_check;
ALTER TABLE grp.auth_challenges ADD CONSTRAINT auth_challenges_purpose_check
  CHECK (purpose IN ('REGISTER','LOGIN','LINK','CHANGE','STEP_UP','STAFF_VERIFY','CITIZEN_VERIFY'));

CREATE FUNCTION grp_api.admin_provision_citizen(
  p_first_name text,p_last_name text,p_mobile text,p_email text,
  p_country_id bigint,p_state_area_id bigint,p_district_area_id bigint,
  p_sub_district_area_id bigint,p_local_body_area_id bigint,p_city_area_id bigint,
  p_address_line1 text,p_address_line2 text,p_postal_code text,p_language text
) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  actor_id bigint;
  provisioned_id bigint;
BEGIN
  actor_id := NULLIF(current_setting('grp.actor_user_id',true),'')::bigint;
  IF actor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM grp_api.current_application_access() a WHERE a.permission_code='CITIZEN_PROVISION'
  ) THEN
    RAISE EXCEPTION 'citizen provisioning is not permitted' USING ERRCODE='42501';
  END IF;
  IF p_first_name IS NULL OR btrim(p_first_name)='' OR length(p_first_name)>100 OR
     p_last_name IS NULL OR btrim(p_last_name)='' OR length(p_last_name)>100 OR
     p_mobile IS NULL OR p_country_id IS NULL OR p_state_area_id IS NULL OR p_district_area_id IS NULL OR
     p_sub_district_area_id IS NULL OR p_local_body_area_id IS NULL OR p_city_area_id IS NULL OR
     p_address_line1 IS NULL OR btrim(p_address_line1)='' OR length(p_address_line1)>255 OR
     length(COALESCE(p_address_line2,''))>255 OR p_postal_code IS NULL OR btrim(p_postal_code)='' OR length(p_postal_code)>20 OR
     p_language IS NULL OR p_language NOT IN ('en','te') THEN
    RAISE EXCEPTION 'invalid citizen provisioning request' USING ERRCODE='22023';
  END IF;
  IF EXISTS (SELECT 1 FROM grp.users u WHERE
     (u.phone IS NOT NULL AND (regexp_replace(u.phone,'[^0-9]','','g')=regexp_replace(p_mobile,'[^0-9]','','g') OR
       (length(regexp_replace(u.phone,'[^0-9]','','g'))>=10 AND
        right(regexp_replace(u.phone,'[^0-9]','','g'),10)=right(regexp_replace(p_mobile,'[^0-9]','','g'),10)))) OR
     (p_email IS NOT NULL AND u.email IS NOT NULL AND lower(u.email)=lower(p_email))) THEN
    RAISE EXCEPTION 'citizen contact conflicts with an existing account' USING ERRCODE='23505';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM grp.countries c WHERE c.country_id=p_country_id
      AND c.is_active IS TRUE AND c.is_service_country IS TRUE) THEN
    RAISE EXCEPTION 'invalid service country' USING ERRCODE='22023';
  END IF;
  INSERT INTO grp.users(first_name,last_name,is_active,account_state,preferred_language,user_type)
    VALUES (btrim(p_first_name),btrim(p_last_name),true,'PENDING',p_language,'1') RETURNING user_id INTO provisioned_id;
  INSERT INTO grp.user_contacts(user_id,channel,normalized_value)
    VALUES (provisioned_id,'SMS',p_mobile);
  IF p_email IS NOT NULL THEN
    INSERT INTO grp.user_contacts(user_id,channel,normalized_value)
      VALUES (provisioned_id,'EMAIL',p_email);
  END IF;
  INSERT INTO grp.user_addresses(user_id,country_id,state_area_id,district_area_id,sub_district_area_id,
      local_body_area_id,city_area_id,address_line1,address_line2,postal_code)
    VALUES (provisioned_id,p_country_id,p_state_area_id,p_district_area_id,p_sub_district_area_id,
      p_local_body_area_id,p_city_area_id,btrim(p_address_line1),NULLIF(btrim(COALESCE(p_address_line2,'')),''),btrim(p_postal_code));
  RETURN provisioned_id;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.admin_provision_citizen(text,text,text,text,bigint,bigint,bigint,bigint,bigint,bigint,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.admin_provision_citizen(text,text,text,text,bigint,bigint,bigint,bigint,bigint,bigint,text,text,text,text) TO grp_app;

CREATE FUNCTION grp_api.activate_provisioned_citizen(p_user_id bigint,p_challenge_id uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  correlation uuid;
BEGIN
  correlation := NULLIF(current_setting('grp.correlation_id',true),'')::uuid;
  IF p_user_id IS NULL OR p_challenge_id IS NULL OR correlation IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_user_id OR
     NOT EXISTS (SELECT 1 FROM grp.auth_challenges h JOIN grp.user_contacts c
       ON c.user_id=h.user_id AND c.channel='SMS' AND c.verified_at IS NOT NULL AND c.retired_at IS NULL
       WHERE h.challenge_id=p_challenge_id AND h.user_id=p_user_id
         AND h.purpose='CITIZEN_VERIFY' AND h.channel='SMS' AND h.state='VERIFYING') THEN
    RAISE EXCEPTION 'verified citizen challenge context is required' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM grp.users u JOIN grp.user_addresses a ON a.user_id=u.user_id AND a.valid_to IS NULL
      WHERE u.user_id=p_user_id AND u.user_type='1' AND u.account_state='PENDING') THEN
    RAISE EXCEPTION 'pending citizen account is unavailable' USING ERRCODE='22023';
  END IF;
  UPDATE grp.auth_challenges SET state='CONSUMED',consumed_at=now()
    WHERE challenge_id=p_challenge_id AND user_id=p_user_id AND state='VERIFYING';
  UPDATE grp.users SET account_state='ACTIVE' WHERE user_id=p_user_id AND account_state='PENDING';
  IF NOT FOUND THEN RAISE EXCEPTION 'pending citizen account is unavailable' USING ERRCODE='22023'; END IF;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.activate_provisioned_citizen(bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.activate_provisioned_citizen(bigint,uuid) TO grp_app;
