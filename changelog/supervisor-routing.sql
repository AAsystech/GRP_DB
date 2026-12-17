-- GRP-023: persist source designations and permit only validated supervisor fallback.
ALTER TABLE grp.staff_profiles
  ADD COLUMN designation_role_id bigint REFERENCES grp.emp_roles(role_id);

SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000023',true);
WITH mapped AS (
  SELECT m.user_id,min(m.role_id) AS role_id
    FROM grp.emp_roles_map m JOIN grp.emp_roles r ON r.role_id=m.role_id
   GROUP BY m.user_id HAVING count(DISTINCT m.role_id)=1
)
UPDATE grp.staff_profiles sp SET designation_role_id=m.role_id
  FROM mapped m JOIN grp.emp_roles r ON r.role_id=m.role_id
 WHERE sp.user_id=m.user_id AND sp.designation_role_id IS NULL AND sp.designation=r.role_name;

CREATE OR REPLACE FUNCTION grp_api.admin_provision_staff(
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
  INSERT INTO grp.staff_profiles(user_id,employee_number,designation,employment_status,designation_role_id)
    VALUES (provisioned_id,btrim(p_employee_number),designation_text,'PENDING',p_designation_role_id);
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

ALTER TABLE grp.grievance_routing_state DROP CONSTRAINT grievance_routing_state_reason_code_check;
ALTER TABLE grp.grievance_routing_state ADD CONSTRAINT grievance_routing_state_reason_code_check
  CHECK (reason_code IN ('LOCATION_UNRESOLVED','PENDING_AI_PROCESSING','NO_ELIGIBLE_OFFICER',
    'NO_ELIGIBLE_RECIPIENT','POLICY_REVIEW_REQUIRED','ASSIGNED','AI_CONSENT_NOT_PROVIDED',
    'NO_CONFIGURED_INTAKE','NO_CONFIGURED_DEPARTMENT_INTAKE','JURISDICTION_UNAVAILABLE','PROVIDER_UNAVAILABLE'));

CREATE FUNCTION grp_api.case_assignment_candidates(p_actor bigint,p_ticket_id bigint)
RETURNS TABLE(user_id bigint,department_id bigint,application_role varchar,designation text,
  designation_role_id bigint,workload integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
    JOIN grp.users u ON u.user_id=s.citizen_user_id
    WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor AND s.external_ai_consent IS TRUE
      AND u.user_type='1' AND u.account_state='ACTIVE' AND u.is_active IS TRUE AND t.current_status='OPEN'
      AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id)) THEN
    RAISE EXCEPTION 'case assignment candidates unavailable' USING ERRCODE='42501';
  END IF;
  RETURN QUERY
    WITH RECURSIVE case_area AS (
      SELECT s.incident_area_id AS area_id FROM grp.grievance_submissions s
       WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor AND s.incident_area_id IS NOT NULL
    ), area_chain(area_id,parent_area_id,seen,depth) AS (
      SELECT g.area_id,g.parent_area_id,ARRAY[g.area_id]::bigint[],0
        FROM case_area c JOIN grp.geo_areas g ON g.area_id=c.area_id
      UNION ALL
      SELECT p.area_id,p.parent_area_id,c.seen||p.area_id,c.depth+1 FROM area_chain c
        JOIN grp.geo_areas p ON p.area_id=c.parent_area_id
       WHERE c.parent_area_id IS NOT NULL AND c.depth<12 AND NOT p.area_id=ANY(c.seen)
    ), eligible AS (
      SELECT DISTINCT u.user_id,m.department_id,ar.role_code,sp.designation,sp.designation_role_id,
        workload.open_count
      FROM case_area ca
      JOIN grp.staff_profiles sp ON sp.designation_role_id IS NOT NULL
      JOIN grp.users u ON u.user_id=sp.user_id
      JOIN grp.staff_department_memberships m ON m.user_id=u.user_id AND m.ends_at IS NULL
      JOIN grp.departments d ON d.department_id=m.department_id AND d.is_active IS TRUE
      JOIN grp.user_application_role_grants ag ON ag.user_id=u.user_id AND ag.revoked_at IS NULL
      JOIN grp.application_roles ar ON ar.role_id=ag.role_id AND ar.role_code IN ('OFFICER','SUPERVISOR')
      CROSS JOIN LATERAL (SELECT count(*)::integer AS open_count FROM grp.ticket_assignments ta
        JOIN grp.tickets ot ON ot.ticket_id=ta.ticket_id
        WHERE ta.assigned_to_user_id=u.user_id AND ta.unassigned_at IS NULL
          AND ot.current_status NOT IN ('RESOLVED','CLOSED','REJECTED')) workload
      WHERE u.user_type='2' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
        AND sp.employment_status='ACTIVE' AND sp.availability_status='AVAILABLE'
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.staff_jurisdictions sj JOIN area_chain ac ON ac.area_id=sj.area_id
          WHERE sj.membership_id=m.membership_id AND sj.ends_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.department_jurisdictions dj JOIN area_chain ac ON ac.area_id=dj.area_id
          WHERE dj.department_id=m.department_id AND dj.ends_at IS NULL)
    )
    SELECT e.user_id,e.department_id,e.role_code,e.designation,e.designation_role_id,e.open_count
      FROM eligible e ORDER BY CASE e.role_code WHEN 'OFFICER' THEN 0 ELSE 1 END,e.open_count,e.user_id
      LIMIT 100;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.case_assignment_candidates(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.case_assignment_candidates(bigint,bigint) TO grp_app;

CREATE FUNCTION grp_api.complete_case_processing_v2(
  p_actor bigint,p_ticket_id bigint,p_lease_id uuid,p_correlation uuid,p_model varchar,p_prompt_version varchar,
  p_department_id bigint,p_officer_user_id bigint,p_priority varchar,p_related_ticket_ids bigint[],
  p_proposed_actions jsonb,p_citizen_message text,p_officer_message text,p_requires_review boolean,
  p_target_role_code varchar,p_designation_role_id bigint
) RETURNS TABLE(assigned boolean,routing_state varchar,reason_code varchar)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  submission grp.grievance_submissions%ROWTYPE;
  ticket grp.tickets%ROWTYPE;
  new_assessment bigint;
  new_plan bigint;
  eligible boolean := false;
  route_reason varchar(40);
  new_state varchar(24);
  action_row jsonb;
  action_no integer := 0;
  related_id bigint;
BEGIN
  SELECT * INTO submission FROM grp.grievance_submissions
   WHERE ticket_id=p_ticket_id AND citizen_user_id=p_actor FOR UPDATE;
  SELECT * INTO ticket FROM grp.tickets WHERE ticket_id=p_ticket_id FOR UPDATE;
  IF NOT FOUND OR submission.ticket_id IS NULL OR p_lease_id IS NULL OR p_correlation IS NULL
     OR p_model IS NULL OR length(p_model)>200 OR p_prompt_version IS NULL OR length(p_prompt_version)>80
     OR p_priority IS NOT NULL AND p_priority NOT IN ('LOW','MEDIUM','HIGH','CRITICAL')
     OR p_proposed_actions IS NULL OR jsonb_typeof(p_proposed_actions)<>'array'
     OR jsonb_array_length(p_proposed_actions)>8
     OR p_citizen_message IS NULL OR length(btrim(p_citizen_message))<1 OR length(p_citizen_message)>1000
     OR p_officer_message IS NULL OR length(btrim(p_officer_message))<1 OR length(p_officer_message)>1000
     OR p_related_ticket_ids IS NULL OR cardinality(p_related_ticket_ids)>5
     OR p_target_role_code IS NOT NULL AND p_target_role_code NOT IN ('OFFICER','SUPERVISOR')
     OR (p_officer_user_id IS NULL AND (p_target_role_code IS NOT NULL OR p_designation_role_id IS NOT NULL))
     OR (p_officer_user_id IS NOT NULL AND (p_target_role_code IS NULL OR p_designation_role_id IS NULL))
     OR (SELECT count(DISTINCT x) FROM unnest(p_related_ticket_ids) x)<>cardinality(p_related_ticket_ids)
     OR NOT EXISTS (SELECT 1 FROM grp.grievance_workflow_outbox o WHERE o.ticket_id=p_ticket_id
       AND o.workflow='CASE_PROCESSING' AND o.state='RUNNING' AND o.lease_id=p_lease_id AND o.lease_until>now()) THEN
    RAISE EXCEPTION 'invalid case processing completion' USING ERRCODE='22023';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  IF p_department_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM grp.departments d WHERE d.department_id=p_department_id AND d.is_active IS TRUE) THEN
    RAISE EXCEPTION 'department recommendation is invalid' USING ERRCODE='23514';
  END IF;
  IF p_officer_user_id IS NOT NULL AND p_department_id IS NOT NULL AND submission.incident_area_id IS NOT NULL
     AND p_target_role_code IN ('OFFICER','SUPERVISOR') AND p_designation_role_id IS NOT NULL THEN
    WITH RECURSIVE area_chain(area_id,parent_area_id,seen,depth) AS (
      SELECT g.area_id,g.parent_area_id,ARRAY[g.area_id]::bigint[],0 FROM grp.geo_areas g WHERE g.area_id=submission.incident_area_id
      UNION ALL
      SELECT p.area_id,p.parent_area_id,c.seen||p.area_id,c.depth+1 FROM area_chain c
        JOIN grp.geo_areas p ON p.area_id=c.parent_area_id
       WHERE c.parent_area_id IS NOT NULL AND c.depth<12 AND NOT p.area_id=ANY(c.seen)
    ), eligible_staff AS (
      SELECT DISTINCT u.user_id,ar.role_code,sp.designation_role_id
      FROM grp.staff_profiles sp JOIN grp.users u ON u.user_id=sp.user_id
      JOIN grp.staff_department_memberships m ON m.user_id=u.user_id AND m.ends_at IS NULL
      JOIN grp.user_application_role_grants ag ON ag.user_id=u.user_id AND ag.revoked_at IS NULL
      JOIN grp.application_roles ar ON ar.role_id=ag.role_id AND ar.role_code IN ('OFFICER','SUPERVISOR')
      WHERE u.user_type='2' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
        AND sp.employment_status='ACTIVE' AND sp.availability_status='AVAILABLE'
        AND sp.designation_role_id IS NOT NULL AND m.department_id=p_department_id
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.staff_jurisdictions sj JOIN area_chain ac ON ac.area_id=sj.area_id
          WHERE sj.membership_id=m.membership_id AND sj.ends_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.department_jurisdictions dj JOIN area_chain ac ON ac.area_id=dj.area_id
          WHERE dj.department_id=m.department_id AND dj.ends_at IS NULL)
    )
    SELECT EXISTS (SELECT 1 FROM eligible_staff s WHERE s.user_id=p_officer_user_id
                    AND s.role_code=p_target_role_code AND s.designation_role_id=p_designation_role_id)
       AND (p_target_role_code='OFFICER' OR NOT EXISTS
         (SELECT 1 FROM eligible_staff s WHERE s.role_code='OFFICER'))
      INTO eligible;
  END IF;
  IF p_requires_review IS TRUE THEN eligible := false; END IF;

  INSERT INTO grp.grievance_ai_assessments(ticket_id,workflow,model_name,prompt_version,correlation_id,
    language_code,issue_category_id,recommended_department_id,recommended_officer_user_id,recommended_designation_id,
    recommended_priority,location_candidate_area_id,requires_human_review,recommendation_state)
  VALUES(p_ticket_id,'CASE_PROCESSING',p_model,p_prompt_version,p_correlation,submission.language_code,
    ticket.category_id,p_department_id,p_officer_user_id,p_designation_role_id,p_priority,submission.incident_area_id,
    NOT eligible,CASE WHEN eligible THEN 'VALIDATED' ELSE 'REVIEW_REQUIRED' END)
  RETURNING assessment_id INTO new_assessment;

  new_state := CASE WHEN eligible THEN 'ASSIGNED' ELSE 'REVIEW_REQUIRED' END;
  route_reason := CASE WHEN eligible THEN 'ASSIGNED'
    WHEN submission.incident_area_id IS NULL THEN 'LOCATION_UNRESOLVED'
    WHEN p_requires_review THEN 'POLICY_REVIEW_REQUIRED'
    ELSE 'NO_ELIGIBLE_RECIPIENT' END;
  UPDATE grp.grievance_routing_state SET state=new_state,reason_code=route_reason,
    updated_at=now(),version=version+1 WHERE ticket_id=p_ticket_id;

  IF p_related_ticket_ids IS NOT NULL THEN
    FOREACH related_id IN ARRAY p_related_ticket_ids LOOP
      IF related_id=p_ticket_id OR NOT EXISTS (
        SELECT 1 FROM grp.tickets rt JOIN grp.grievance_submissions rs ON rs.ticket_id=rt.ticket_id
        WHERE rt.ticket_id=related_id AND rt.current_status NOT IN ('CLOSED','REJECTED')
          AND ((submission.incident_area_id IS NOT NULL AND rs.incident_area_id=submission.incident_area_id)
            OR (ticket.category_id IS NOT NULL AND rt.category_id=ticket.category_id))) THEN
        RAISE EXCEPTION 'related grievance candidate is invalid' USING ERRCODE='23514';
      END IF;
      INSERT INTO grp.grievance_related_cases(ticket_id,related_ticket_id,relation_type,recommendation_id)
        VALUES(p_ticket_id,related_id,'POTENTIAL_DUPLICATE',new_assessment)
        ON CONFLICT DO NOTHING;
    END LOOP;
  END IF;

  INSERT INTO grp.ticket_action_plans(ticket_id,recommendation_id,state)
    VALUES(p_ticket_id,new_assessment,CASE WHEN eligible THEN 'PENDING_OFFICER_REVIEW' ELSE 'PENDING_ASSIGNMENT' END)
    RETURNING plan_id INTO new_plan;
  FOR action_row IN SELECT value FROM jsonb_array_elements(p_proposed_actions) LOOP
    action_no := action_no+1;
    IF action_row ? 'evidence_to_collect' AND jsonb_typeof(action_row->'evidence_to_collect')<>'array' THEN
      RAISE EXCEPTION 'invalid proposed evidence' USING ERRCODE='22023';
    END IF;
    IF action_row ? 'evidence_to_collect' AND jsonb_array_length(action_row->'evidence_to_collect')>5 THEN
      RAISE EXCEPTION 'invalid proposed evidence' USING ERRCODE='22023';
    END IF;
    IF action_no>8 OR jsonb_typeof(action_row)<>'object'
       OR NOT (action_row ? 'description')
       OR length(btrim(action_row->>'description')) NOT BETWEEN 1 AND 500
       OR action_row ? 'estimated_cost' OR action_row ? 'approval' THEN
      RAISE EXCEPTION 'invalid proposed action' USING ERRCODE='22023';
    END IF;
    IF action_row ? 'evidence_to_collect' AND EXISTS (
      SELECT 1 FROM jsonb_array_elements(action_row->'evidence_to_collect') evidence
       WHERE jsonb_typeof(evidence)<>'string' OR length(evidence#>>'{}')>500
    ) THEN RAISE EXCEPTION 'invalid proposed evidence' USING ERRCODE='22023'; END IF;
    INSERT INTO grp.ticket_plan_actions(plan_id,sequence_no,description,evidence_to_collect)
    VALUES(new_plan,action_no,action_row->>'description',
      CASE WHEN jsonb_typeof(action_row->'evidence_to_collect')='array' THEN
        ARRAY(SELECT jsonb_array_elements_text(action_row->'evidence_to_collect')) ELSE ARRAY[]::text[] END);
  END LOOP;

  IF eligible THEN
    INSERT INTO grp.ticket_assignments(ticket_id,assigned_to_user_id,assigned_dept_id,assigned_role,
      assigned_by_user_id,assignment_type)
    VALUES(p_ticket_id,p_officer_user_id,p_department_id,p_target_role_code,NULL,'AUTO');
    UPDATE grp.tickets SET department_id=p_department_id,current_status='ASSIGNED',updated_at=now()
      WHERE ticket_id=p_ticket_id AND current_status='OPEN';
    IF NOT FOUND THEN RAISE EXCEPTION 'grievance is not available for assignment' USING ERRCODE='23514'; END IF;
    INSERT INTO grp.ticket_status_history(ticket_id,old_status,new_status,changed_by,change_reason)
      VALUES(p_ticket_id,'OPEN','ASSIGNED',NULL,'Database eligibility checks passed for a model recommendation');
  END IF;
  INSERT INTO grp.ticket_comments(ticket_id,commented_by,comment_text,visibility)
    VALUES(p_ticket_id,NULL,btrim(p_citizen_message),'PUBLIC'),
          (p_ticket_id,NULL,btrim(p_officer_message),'INTERNAL');
  UPDATE grp.grievance_workflow_outbox SET state='COMPLETE',completed_at=now(),lease_id=NULL,lease_until=NULL
    WHERE ticket_id=p_ticket_id AND workflow='CASE_PROCESSING' AND state='RUNNING' AND lease_id=p_lease_id;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_AI_RECOMMENDATION_VALIDATED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('assigned',eligible,'routing_state',new_state,'reason_code',route_reason,
                         'recipient_role',p_target_role_code,'designation_role_id',p_designation_role_id,
                         'model',p_model,'prompt_version',p_prompt_version));
  RETURN QUERY SELECT eligible,new_state,route_reason;
END;
$function$;

REVOKE ALL ON FUNCTION grp_api.complete_case_processing_v2(bigint,bigint,uuid,uuid,varchar,varchar,bigint,bigint,varchar,bigint[],jsonb,text,text,boolean,varchar,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.complete_case_processing_v2(bigint,bigint,uuid,uuid,varchar,varchar,bigint,bigint,varchar,bigint[],jsonb,text,text,boolean,varchar,bigint) TO grp_app;

-- Preserve the old function signature for any local callers while routing all
-- writes through the same current eligibility checks.
CREATE OR REPLACE FUNCTION grp_api.complete_case_processing(
  p_actor bigint,p_ticket_id bigint,p_lease_id uuid,p_correlation uuid,p_model varchar,p_prompt_version varchar,
  p_department_id bigint,p_officer_user_id bigint,p_priority varchar,p_related_ticket_ids bigint[],
  p_proposed_actions jsonb,p_citizen_message text,p_officer_message text,p_requires_review boolean
) RETURNS TABLE(assigned boolean,routing_state varchar,reason_code varchar)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  target_user_id bigint := p_officer_user_id;
  target_role varchar;
  target_designation_role_id bigint;
BEGIN
  IF target_user_id IS NOT NULL THEN
    SELECT ar.role_code,sp.designation_role_id INTO target_role,target_designation_role_id
      FROM grp.staff_profiles sp
      JOIN grp.staff_department_memberships m ON m.user_id=sp.user_id AND m.department_id=p_department_id AND m.ends_at IS NULL
      JOIN grp.user_application_role_grants ag ON ag.user_id=sp.user_id AND ag.revoked_at IS NULL
      JOIN grp.application_roles ar ON ar.role_id=ag.role_id AND ar.role_code IN ('OFFICER','SUPERVISOR')
     WHERE sp.user_id=target_user_id AND sp.designation_role_id IS NOT NULL
     ORDER BY CASE ar.role_code WHEN 'OFFICER' THEN 0 ELSE 1 END
     LIMIT 1;
    IF target_role IS NULL OR target_designation_role_id IS NULL THEN
      target_user_id := NULL;
      target_role := NULL;
      target_designation_role_id := NULL;
    END IF;
  END IF;
  RETURN QUERY SELECT * FROM grp_api.complete_case_processing_v2(
    p_actor,p_ticket_id,p_lease_id,p_correlation,p_model,p_prompt_version,p_department_id,
    target_user_id,p_priority,p_related_ticket_ids,p_proposed_actions,p_citizen_message,
    p_officer_message,p_requires_review,target_role,target_designation_role_id);
END;
$function$;
