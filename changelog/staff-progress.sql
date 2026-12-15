-- GRP-014: explicitly start assigned work only after the officer approves the plan.
CREATE FUNCTION grp_api.start_staff_work(p_actor bigint,p_ticket_id bigint,p_correlation uuid)
RETURNS varchar LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE prior_status varchar(24); next_status varchar(24):='IN_PROGRESS';
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_correlation IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.role_code='OFFICER' AND a.permission_code='OFFICER_DASHBOARD') OR
     NOT EXISTS (SELECT 1 FROM grp.ticket_assignments a WHERE a.ticket_id=p_ticket_id
       AND a.assigned_to_user_id=p_actor AND a.unassigned_at IS NULL) THEN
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
      prior_status,next_status,p_actor,'Assigned officer started work after approving the action plan');
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_WORK_STARTED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('from_status',prior_status,'to_status',next_status));
  RETURN next_status;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.start_staff_work(bigint,bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.start_staff_work(bigint,bigint,uuid) TO grp_app;
