-- GRP-021: durable outbox polling and bounded worker health.
-- The outbox remains business truth; this adds no broker and grants no table access.

CREATE TABLE grp.grievance_worker_heartbeats (
  worker_name varchar(80) PRIMARY KEY CHECK (worker_name ~ '^[A-Za-z0-9_.:-]{1,80}$'),
  worker_state varchar(12) NOT NULL CHECK (worker_state IN ('RUNNING','IDLE','STOPPING')),
  last_seen_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON grp.grievance_worker_heartbeats FROM PUBLIC,grp_app;

CREATE FUNCTION grp_api.list_due_case_processing_jobs(p_limit integer DEFAULT 10)
RETURNS TABLE(citizen_user_id bigint,ticket_id bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 20 THEN
    RAISE EXCEPTION 'invalid worker batch size' USING ERRCODE='22023';
  END IF;
  RETURN QUERY
    SELECT s.citizen_user_id,o.ticket_id
      FROM grp.grievance_workflow_outbox o
      JOIN grp.grievance_submissions s ON s.ticket_id=o.ticket_id
      JOIN grp.grievance_routing_state r ON r.ticket_id=o.ticket_id
     WHERE o.workflow='CASE_PROCESSING'
       AND s.external_ai_consent IS TRUE
       AND NOT EXISTS (SELECT 1 FROM grp.grievance_ai_assessments a
         WHERE a.ticket_id=o.ticket_id AND a.workflow='CASE_PROCESSING')
       AND r.state IN ('PENDING_LOCATION','PENDING_ROUTING','REVIEW_REQUIRED')
       AND o.attempt_count<5 AND o.available_at<=now()
       AND (o.state IN ('PENDING','RETRY') OR (o.state='RUNNING' AND o.lease_until<now()))
     ORDER BY o.available_at,o.job_id
     LIMIT p_limit;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.list_due_case_processing_jobs(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.list_due_case_processing_jobs(integer) TO grp_app;

CREATE FUNCTION grp_api.record_grievance_worker_heartbeat(p_name varchar,p_state varchar)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_name IS NULL OR p_name !~ '^[A-Za-z0-9_.:-]{1,80}$'
     OR p_state IS NULL OR p_state NOT IN ('RUNNING','IDLE','STOPPING') THEN
    RAISE EXCEPTION 'invalid worker heartbeat' USING ERRCODE='22023';
  END IF;
  INSERT INTO grp.grievance_worker_heartbeats(worker_name,worker_state,last_seen_at)
    VALUES(p_name,p_state,now())
  ON CONFLICT(worker_name) DO UPDATE SET worker_state=EXCLUDED.worker_state,last_seen_at=now();
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.record_grievance_worker_heartbeat(varchar,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.record_grievance_worker_heartbeat(varchar,varchar) TO grp_app;

CREATE FUNCTION grp_api.grievance_worker_health()
RETURNS TABLE(worker_name varchar,worker_state varchar,last_seen_at timestamptz,healthy boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT h.worker_name,h.worker_state,h.last_seen_at,
         h.worker_state IN ('RUNNING','IDLE') AND h.last_seen_at>=now()-interval '60 seconds'
    FROM grp.grievance_worker_heartbeats h
   ORDER BY h.worker_name
$function$;
REVOKE ALL ON FUNCTION grp_api.grievance_worker_health() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.grievance_worker_health() TO grp_app;
