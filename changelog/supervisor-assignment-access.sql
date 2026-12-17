-- GRP-024: supervisors may use an explicitly granted, active and geographically
-- scoped role without an invented reporting line. Cases assigned to a supervisor
-- are visible to that supervisor; other employees' cases still require a real
-- active reporting relationship.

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
        AND grp_api.staff_application_scope_valid(u.user_id))
     )
$function$;
REVOKE ALL ON FUNCTION grp_api.current_application_access() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_application_access() TO grp_app;

CREATE FUNCTION grp_api.staff_actor_can_access_assignment(
  p_actor bigint,p_assigned_user_id bigint,p_assigned_role varchar
) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT p_actor IS NOT NULL AND p_assigned_user_id IS NOT NULL
    AND p_assigned_role IN ('OFFICER','SUPERVISOR')
    AND (
      (p_assigned_user_id=p_actor AND EXISTS (
        SELECT 1 FROM grp_api.current_application_access() a
         WHERE a.role_code=p_assigned_role
           AND a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')))
      OR
      (p_assigned_role='OFFICER' AND EXISTS (
        SELECT 1 FROM grp_api.current_application_access() a
         WHERE a.role_code='SUPERVISOR' AND a.permission_code='SUPERVISOR_DASHBOARD')
       AND EXISTS (SELECT 1 FROM grp.staff_reporting_lines h
         WHERE h.subordinate_id=p_assigned_user_id AND h.supervisor_id=p_actor AND h.ends_at IS NULL))
    )
$function$;
REVOKE ALL ON FUNCTION grp_api.staff_actor_can_access_assignment(bigint,bigint,varchar) FROM PUBLIC;

CREATE OR REPLACE FUNCTION grp_api.current_staff_work_queue()
RETURNS TABLE(ticket_id bigint,ticket_number varchar,title varchar,current_status varchar,
  priority varchar,created_at timestamp without time zone)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT DISTINCT ON (t.ticket_id) t.ticket_id,t.ticket_number,t.title,t.current_status,t.priority,t.created_at
    FROM grp.tickets t
    JOIN grp.ticket_assignments a ON a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL
   WHERE grp_api.staff_actor_can_access_assignment(
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint,a.assigned_to_user_id,a.assigned_role)
   ORDER BY t.ticket_id,a.assigned_at DESC
$function$;
REVOKE ALL ON FUNCTION grp_api.current_staff_work_queue() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_staff_work_queue() TO grp_app;

CREATE OR REPLACE FUNCTION grp_api.staff_case_detail(p_actor bigint,p_ticket_id bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE result jsonb;
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')) THEN
    RAISE EXCEPTION 'staff case is unavailable' USING ERRCODE='42501';
  END IF;
  SELECT jsonb_build_object(
    'ticket_id',t.ticket_id,'ticket_number',t.ticket_number,'title',t.title,'description',t.description,
    'current_status',t.current_status,'priority',t.priority,'created_at',t.created_at,
    'language_code',s.language_code,'incident_area_id',s.incident_area_id,
    'area_label',COALESCE(NULLIF(btrim(CASE WHEN s.language_code='te' THEN g.name_te ELSE g.name_en END),''),
                          NULLIF(btrim(g.name_en),''),NULLIF(btrim(g.name_te),'')),
    'department_name',d.dept_name,'routing_state',r.state,'routing_reason',r.reason_code,
    'status_history',COALESCE((SELECT jsonb_agg(jsonb_build_object('old_status',h.old_status,
      'new_status',h.new_status,'changed_at',h.changed_at,'change_reason',h.change_reason)
      ORDER BY h.changed_at,h.status_hist_id) FROM grp.ticket_status_history h WHERE h.ticket_id=t.ticket_id),'[]'::jsonb),
    'comments',COALESCE((SELECT jsonb_agg(jsonb_build_object('comment_id',c.comment_id,
      'comment_text',c.comment_text,'visibility',c.visibility,'created_at',c.created_at)
      ORDER BY c.created_at,c.comment_id) FROM grp.ticket_comments c WHERE c.ticket_id=t.ticket_id),'[]'::jsonb),
    'attachments',COALESCE((SELECT jsonb_agg(jsonb_build_object('attachment_id',a.attachment_id,
      'file_name',a.file_name,'file_type',a.file_type,'uploaded_at',a.uploaded_at)
      ORDER BY a.uploaded_at,a.attachment_id) FROM grp.ticket_attachments a WHERE a.ticket_id=t.ticket_id),'[]'::jsonb),
    'recommendation',(SELECT jsonb_build_object('model_name',ai.model_name,'prompt_version',ai.prompt_version,
      'recommendation_state',ai.recommendation_state,'requires_human_review',ai.requires_human_review,
      'recommended_priority',ai.recommended_priority,'recommended_department_id',ai.recommended_department_id)
      FROM grp.grievance_ai_assessments ai WHERE ai.ticket_id=t.ticket_id AND ai.workflow='CASE_PROCESSING'
      ORDER BY ai.created_at DESC,ai.assessment_id DESC LIMIT 1),
    'action_plan',(SELECT jsonb_build_object('plan_id',p.plan_id,'state',p.state,'review_note',p.review_note,
      'reviewed_at',p.reviewed_at,'actions',COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'action_id',a.action_id,'sequence_no',a.sequence_no,'description',a.description,
        'evidence_to_collect',to_jsonb(a.evidence_to_collect),'state',a.state)
        ORDER BY a.sequence_no) FROM grp.ticket_plan_actions a WHERE a.plan_id=p.plan_id),'[]'::jsonb))
      FROM grp.ticket_action_plans p WHERE p.ticket_id=t.ticket_id ORDER BY p.created_at DESC,p.plan_id DESC LIMIT 1)
  ) INTO result
  FROM grp.tickets t
  JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
  LEFT JOIN grp.geo_areas g ON g.area_id=s.incident_area_id
  LEFT JOIN grp.departments d ON d.department_id=t.department_id
  LEFT JOIN grp.grievance_routing_state r ON r.ticket_id=t.ticket_id
  WHERE t.ticket_id=p_ticket_id AND EXISTS (
    SELECT 1 FROM grp.ticket_assignments a
     WHERE a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL
       AND grp_api.staff_actor_can_access_assignment(p_actor,a.assigned_to_user_id,a.assigned_role)
  );
  IF result IS NULL THEN RAISE EXCEPTION 'staff case is unavailable' USING ERRCODE='42501'; END IF;
  RETURN result;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.staff_case_detail(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.staff_case_detail(bigint,bigint) TO grp_app;

CREATE OR REPLACE FUNCTION grp_api.review_staff_action_plan(
  p_actor bigint,p_ticket_id bigint,p_plan_id bigint,p_decision varchar,p_note text,
  p_actions jsonb,p_correlation uuid
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE plan grp.ticket_action_plans%ROWTYPE; item jsonb; action_no integer:=0; next_state varchar(28);
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_plan_id IS NULL OR p_correlation IS NULL OR
     p_decision NOT IN ('APPROVE','REJECT','MODIFY') OR p_note IS NOT NULL AND length(p_note)>2000 OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')) OR
     NOT EXISTS (SELECT 1 FROM grp.ticket_assignments a WHERE a.ticket_id=p_ticket_id AND a.unassigned_at IS NULL
       AND grp_api.staff_actor_can_access_assignment(p_actor,a.assigned_to_user_id,a.assigned_role)) THEN
    RAISE EXCEPTION 'action plan review is not permitted' USING ERRCODE='42501';
  END IF;
  IF p_decision IN ('REJECT','MODIFY') AND NULLIF(btrim(p_note),'') IS NULL THEN
    RAISE EXCEPTION 'a review note is required' USING ERRCODE='22023';
  END IF;
  IF p_decision='MODIFY' AND (jsonb_typeof(p_actions)<>'array' OR jsonb_array_length(p_actions) NOT BETWEEN 1 AND 8) OR
     p_decision<>'MODIFY' AND p_actions IS NOT NULL THEN
    RAISE EXCEPTION 'modified plan actions are invalid' USING ERRCODE='22023';
  END IF;
  SELECT * INTO plan FROM grp.ticket_action_plans p
   WHERE p.plan_id=p_plan_id AND p.ticket_id=p_ticket_id FOR UPDATE;
  IF NOT FOUND OR plan.state<>'PENDING_OFFICER_REVIEW' THEN
    RAISE EXCEPTION 'action plan is no longer awaiting review' USING ERRCODE='40001';
  END IF;
  IF p_decision='MODIFY' THEN
    DELETE FROM grp.ticket_plan_actions WHERE plan_id=p_plan_id;
    FOR item IN SELECT value FROM jsonb_array_elements(p_actions) LOOP
      action_no:=action_no+1;
      IF jsonb_typeof(item)<>'object' OR NOT (item ? 'description') OR
         length(btrim(item->>'description')) NOT BETWEEN 1 AND 500 OR
         item ? 'estimated_cost' OR item ? 'approval' OR item ? 'deadline' OR
         item ? 'commitment' OR item ? 'vendor' OR
         item ? 'evidence_to_collect' AND jsonb_typeof(item->'evidence_to_collect')<>'array' OR
         item ? 'evidence_to_collect' AND jsonb_array_length(item->'evidence_to_collect')>5 OR
         item ? 'evidence_to_collect' AND EXISTS (SELECT 1 FROM jsonb_array_elements(item->'evidence_to_collect') e
            WHERE jsonb_typeof(e)<>'string' OR length(e#>>'{}')>500) THEN
        RAISE EXCEPTION 'modified action plan is invalid' USING ERRCODE='22023';
      END IF;
      INSERT INTO grp.ticket_plan_actions(plan_id,sequence_no,description,evidence_to_collect)
        VALUES(p_plan_id,action_no,item->>'description',CASE WHEN item ? 'evidence_to_collect'
          THEN ARRAY(SELECT jsonb_array_elements_text(item->'evidence_to_collect')) ELSE ARRAY[]::text[] END);
    END LOOP;
  END IF;
  next_state:=CASE p_decision WHEN 'APPROVE' THEN 'APPROVED' WHEN 'MODIFY' THEN 'MODIFIED' ELSE 'REJECTED' END;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  UPDATE grp.ticket_action_plans SET state=next_state,reviewed_by=p_actor,reviewed_at=now(),review_note=NULLIF(btrim(p_note),'')
   WHERE plan_id=p_plan_id AND ticket_id=p_ticket_id;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_ACTION_PLAN_REVIEWED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('decision',p_decision,'plan_id',p_plan_id,'action_count',action_no));
  RETURN jsonb_build_object('plan_id',p_plan_id,'state',next_state);
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.review_staff_action_plan(bigint,bigint,bigint,varchar,text,jsonb,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.review_staff_action_plan(bigint,bigint,bigint,varchar,text,jsonb,uuid) TO grp_app;

CREATE OR REPLACE FUNCTION grp_api.start_staff_work(p_actor bigint,p_ticket_id bigint,p_correlation uuid)
RETURNS varchar LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE prior_status varchar(24); next_status varchar(24):='IN_PROGRESS';
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_correlation IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')) OR
     NOT EXISTS (SELECT 1 FROM grp.ticket_assignments a WHERE a.ticket_id=p_ticket_id
       AND a.unassigned_at IS NULL
       AND grp_api.staff_actor_can_access_assignment(p_actor,a.assigned_to_user_id,a.assigned_role)) THEN
    RAISE EXCEPTION 'starting assigned work is not permitted' USING ERRCODE='42501';
  END IF;
  SELECT t.current_status INTO prior_status FROM grp.tickets t
   WHERE t.ticket_id=p_ticket_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'assigned grievance is unavailable' USING ERRCODE='42501'; END IF;
  IF prior_status<>'ASSIGNED' OR NOT EXISTS (
    SELECT 1 FROM grp.ticket_action_plans p WHERE p.ticket_id=p_ticket_id AND p.state='APPROVED'
  ) THEN
    RAISE EXCEPTION 'an assigned grievance with an approved plan is required' USING ERRCODE='40001';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  UPDATE grp.tickets SET current_status=next_status,updated_at=now()
   WHERE ticket_id=p_ticket_id AND current_status=prior_status;
  IF NOT FOUND THEN RAISE EXCEPTION 'grievance status changed concurrently' USING ERRCODE='40001'; END IF;
  INSERT INTO grp.ticket_status_history(status_hist_id,ticket_id,old_status,new_status,changed_by,change_reason)
    VALUES(nextval('grp.ticket_status_history_status_hist_id_seq'::regclass),p_ticket_id,
      prior_status,next_status,p_actor,'Assigned staff member started work after approving the action plan');
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_WORK_STARTED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('from_status',prior_status,'to_status',next_status));
  RETURN next_status;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.start_staff_work(bigint,bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.start_staff_work(bigint,bigint,uuid) TO grp_app;
