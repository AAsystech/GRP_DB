-- GRP-013: authenticated staff workspace operations.
-- These interfaces expose only assigned work or the directly managed queue.

CREATE FUNCTION grp_api.set_preferred_language(p_actor bigint,p_language varchar,p_correlation uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_language NOT IN ('en','te') OR p_correlation IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp.users u WHERE u.user_id=p_actor
       AND u.account_state='ACTIVE' AND u.is_active IS TRUE) THEN
    RAISE EXCEPTION 'language preference update is not permitted' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  UPDATE grp.users SET preferred_language=p_language WHERE user_id=p_actor
    AND preferred_language IS DISTINCT FROM p_language;
  IF FOUND THEN
    INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
      VALUES(p_actor,'PREFERRED_LANGUAGE_CHANGED','USER',p_actor::text,p_correlation,'SUCCESS',
        jsonb_build_object('language',p_language));
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.set_preferred_language(bigint,varchar,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.set_preferred_language(bigint,varchar,uuid) TO grp_app;

CREATE FUNCTION grp_api.current_staff_availability()
RETURNS varchar LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE actor bigint; availability varchar;
BEGIN
  actor := NULLIF(current_setting('grp.actor_user_id',true),'')::bigint;
  IF actor IS NULL OR NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
      WHERE a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')) THEN
    RAISE EXCEPTION 'staff availability is not available' USING ERRCODE='42501';
  END IF;
  SELECT s.availability_status INTO availability FROM grp.staff_profiles s
    JOIN grp.users u ON u.user_id=s.user_id
   WHERE s.user_id=actor AND s.employment_status='ACTIVE' AND u.account_state='ACTIVE' AND u.is_active IS TRUE;
  IF NOT FOUND THEN RAISE EXCEPTION 'active staff profile is unavailable' USING ERRCODE='42501'; END IF;
  RETURN availability;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.current_staff_availability() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_staff_availability() TO grp_app;

CREATE FUNCTION grp_api.staff_case_detail(p_actor bigint,p_ticket_id bigint)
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
    WHERE a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL AND (
      (a.assigned_to_user_id=p_actor AND EXISTS (SELECT 1 FROM grp_api.current_application_access() x
        WHERE x.role_code='OFFICER')) OR
      (EXISTS (SELECT 1 FROM grp_api.current_application_access() x WHERE x.role_code='SUPERVISOR') AND
       EXISTS (SELECT 1 FROM grp.staff_reporting_lines h WHERE h.subordinate_id=a.assigned_to_user_id
         AND h.supervisor_id=p_actor AND h.ends_at IS NULL))
    )
  );
  IF result IS NULL THEN RAISE EXCEPTION 'staff case is unavailable' USING ERRCODE='42501'; END IF;
  RETURN result;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.staff_case_detail(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.staff_case_detail(bigint,bigint) TO grp_app;

CREATE FUNCTION grp_api.review_staff_action_plan(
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
     NOT EXISTS (SELECT 1 FROM grp.ticket_assignments a WHERE a.ticket_id=p_ticket_id AND a.unassigned_at IS NULL AND (
       (a.assigned_to_user_id=p_actor AND EXISTS (SELECT 1 FROM grp_api.current_application_access() x WHERE x.role_code='OFFICER')) OR
       (EXISTS (SELECT 1 FROM grp_api.current_application_access() x WHERE x.role_code='SUPERVISOR') AND
        EXISTS (SELECT 1 FROM grp.staff_reporting_lines h WHERE h.subordinate_id=a.assigned_to_user_id
          AND h.supervisor_id=p_actor AND h.ends_at IS NULL)))) THEN
    RAISE EXCEPTION 'action plan review is not permitted' USING ERRCODE='42501';
  END IF;
  IF p_decision IN ('REJECT','MODIFY') AND NULLIF(btrim(p_note),'') IS NULL THEN
    RAISE EXCEPTION 'a review note is required' USING ERRCODE='22023';
  END IF;
  IF p_decision='MODIFY' AND (jsonb_typeof(p_actions)<>'array' OR jsonb_array_length(p_actions) NOT BETWEEN 1 AND 8) OR
     p_decision<>'MODIFY' AND p_actions IS NOT NULL THEN
    RAISE EXCEPTION 'review actions are invalid' USING ERRCODE='22023';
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

CREATE FUNCTION grp_api.add_staff_comment(p_actor bigint,p_ticket_id bigint,p_text text,p_visibility varchar,p_correlation uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_correlation IS NULL OR p_text IS NULL OR
     length(btrim(p_text)) NOT BETWEEN 1 AND 2000 OR p_visibility NOT IN ('PUBLIC','INTERNAL') OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')) OR
     NOT EXISTS (SELECT 1 FROM grp.ticket_assignments a WHERE a.ticket_id=p_ticket_id AND a.unassigned_at IS NULL AND (
       a.assigned_to_user_id=p_actor OR EXISTS (SELECT 1 FROM grp.staff_reporting_lines h
         WHERE h.subordinate_id=a.assigned_to_user_id AND h.supervisor_id=p_actor AND h.ends_at IS NULL))) THEN
    RAISE EXCEPTION 'staff update is not permitted' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  INSERT INTO grp.ticket_comments(ticket_id,commented_by,comment_text,visibility)
    VALUES(p_ticket_id,p_actor,btrim(p_text),p_visibility);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_STAFF_UPDATE_ADDED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('visibility',p_visibility));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.add_staff_comment(bigint,bigint,text,varchar,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.add_staff_comment(bigint,bigint,text,varchar,uuid) TO grp_app;
