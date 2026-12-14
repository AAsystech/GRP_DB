-- DEV-05/07 first local, citizen-owned text submission slice.
-- The app receives execute-only access through grp_api.create_grievance;
-- ticket and original submission rows are created in one audited transaction.
ALTER TABLE grp.tickets ALTER COLUMN priority DROP NOT NULL;

CREATE TABLE grp.grievance_submissions (
  submission_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL UNIQUE REFERENCES grp.tickets(ticket_id),
  citizen_user_id bigint NOT NULL REFERENCES grp.users(user_id),
  idempotency_key uuid NOT NULL,
  request_digest bytea NOT NULL CHECK (octet_length(request_digest)=32),
  input_mode varchar(10) NOT NULL CHECK (input_mode IN ('TEXT','VOICE')),
  language_code varchar(2) NOT NULL CHECK (language_code IN ('en','te')),
  incident_area_id bigint NOT NULL REFERENCES grp.geo_areas(area_id),
  submitted_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (citizen_user_id,idempotency_key)
);
CREATE INDEX grievance_submissions_citizen_time_idx
  ON grp.grievance_submissions(citizen_user_id,submitted_at DESC);

CREATE SCHEMA grp_api AUTHORIZATION grp_migration;
REVOKE ALL ON SCHEMA grp_api FROM PUBLIC;

CREATE FUNCTION grp_api.audit_grievance_submission() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  audit_correlation uuid;
  audit_actor bigint;
BEGIN
  audit_correlation := NULLIF(current_setting('grp.correlation_id',true),'')::uuid;
  audit_actor := NULLIF(current_setting('grp.actor_user_id',true),'')::bigint;
  IF audit_correlation IS NULL OR audit_actor IS DISTINCT FROM NEW.citizen_user_id THEN
    RAISE EXCEPTION 'transactional grievance audit context is required' USING ERRCODE='22023';
  END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
    VALUES (audit_actor,'CREATE','GRIEVANCE',NEW.ticket_id::text,audit_correlation,'SUCCESS');
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.audit_grievance_submission() FROM PUBLIC;
CREATE TRIGGER audit_grievance_submission_insert AFTER INSERT ON grp.grievance_submissions
  FOR EACH ROW EXECUTE FUNCTION grp_api.audit_grievance_submission();

CREATE FUNCTION grp_api.create_grievance(
  p_actor bigint,
  p_correlation uuid,
  p_idempotency_key uuid,
  p_request_digest bytea,
  p_title text,
  p_original_text text,
  p_language varchar,
  p_incident_area bigint,
  p_channel varchar
) RETURNS TABLE(ticket_id bigint,ticket_number varchar,created boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  existing record;
  new_ticket_id bigint;
  citizen_country bigint;
BEGIN
  IF p_actor IS NULL OR p_correlation IS NULL OR p_idempotency_key IS NULL
    OR p_request_digest IS NULL OR octet_length(p_request_digest)<>32
    OR p_title IS NULL OR length(btrim(p_title))<1 OR length(p_title)>200
    OR p_original_text IS NULL OR length(btrim(p_original_text))<1 OR length(p_original_text)>10000
    OR p_language NOT IN ('en','te') OR p_channel NOT IN ('WEB','MOBILE') THEN
    RAISE EXCEPTION 'invalid grievance submission' USING ERRCODE='22023';
  END IF;

  SELECT a.country_id INTO citizen_country
    FROM grp.users u
    JOIN grp.user_addresses a ON a.user_id=u.user_id AND a.valid_to IS NULL
   WHERE u.user_id=p_actor AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND u.user_type='1'
     AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id);
  IF citizen_country IS NULL OR NOT EXISTS (
       SELECT 1 FROM grp.geo_areas g WHERE g.area_id=p_incident_area
         AND g.country_id=citizen_country AND g.is_active IS TRUE
     ) THEN
    RAISE EXCEPTION 'citizen or incident location unavailable' USING ERRCODE='23514';
  END IF;

  -- Serialize retries for one actor and key. Hash collisions only serialize unrelated keys.
  PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text||':'||p_idempotency_key::text,0));
  SELECT s.ticket_id,t.ticket_number,s.request_digest INTO existing
    FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
   WHERE s.citizen_user_id=p_actor AND s.idempotency_key=p_idempotency_key;
  IF FOUND THEN
    IF existing.request_digest<>p_request_digest THEN
      RAISE EXCEPTION 'idempotency key reused with different request' USING ERRCODE='22023';
    END IF;
    RETURN QUERY SELECT existing.ticket_id,existing.ticket_number,false;
    RETURN;
  END IF;

  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  new_ticket_id := nextval('grp.tickets_ticket_id_seq'::regclass);
  INSERT INTO grp.tickets(ticket_id,ticket_number,created_by_user_id,priority,title,description,
                          source_channel,current_status,ai_used)
    VALUES (new_ticket_id,'FZU-'||new_ticket_id::text,p_actor,NULL,btrim(p_title),
            btrim(p_original_text),p_channel,'OPEN',false);
  INSERT INTO grp.ticket_status_history(status_hist_id,ticket_id,old_status,new_status,changed_by,change_reason)
    VALUES (nextval('grp.ticket_status_history_status_hist_id_seq'::regclass),new_ticket_id,
            NULL,'OPEN',p_actor,'Citizen submission received');
  INSERT INTO grp.grievance_submissions(ticket_id,citizen_user_id,idempotency_key,request_digest,
                                        input_mode,language_code,incident_area_id)
    VALUES (new_ticket_id,p_actor,p_idempotency_key,p_request_digest,'TEXT',
            p_language,p_incident_area);
  RETURN QUERY SELECT new_ticket_id,('FZU-'||new_ticket_id::text)::varchar,true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.create_grievance(bigint,uuid,uuid,bytea,text,text,varchar,bigint,varchar) FROM PUBLIC;
GRANT USAGE ON SCHEMA grp_api TO grp_app;
GRANT EXECUTE ON FUNCTION grp_api.create_grievance(bigint,uuid,uuid,bytea,text,text,varchar,bigint,varchar) TO grp_app;

CREATE FUNCTION grp_api.list_citizen_grievances(p_actor bigint,p_language varchar)
RETURNS TABLE(ticket_id bigint,ticket_number varchar,title varchar,current_status varchar,
              created_at timestamp without time zone,description text,language_code varchar,
              incident_area_id bigint,area_label text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT t.ticket_id,t.ticket_number,t.title,t.current_status,t.created_at,t.description,
         s.language_code,s.incident_area_id,
         CASE WHEN p_language='te' THEN COALESCE(NULLIF(btrim(g.name_te),''),NULLIF(btrim(g.name_en),''),
           'పేరు లేని ప్రాంతం (ID '||g.area_id::text||')')
           ELSE COALESCE(NULLIF(btrim(g.name_en),''),'Unnamed area (ID '||g.area_id::text||')') END
    FROM grp.tickets t JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
    JOIN grp.geo_areas g ON g.area_id=s.incident_area_id
   WHERE s.citizen_user_id=p_actor
   ORDER BY t.created_at DESC,t.ticket_id DESC
$function$;
REVOKE ALL ON FUNCTION grp_api.list_citizen_grievances(bigint,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.list_citizen_grievances(bigint,varchar) TO grp_app;

-- AI request accounting stores workflow metadata only, never citizen text or output.
CREATE TABLE grp.ai_user_rate_limits (
  user_id bigint NOT NULL REFERENCES grp.users(user_id),
  window_start timestamptz NOT NULL,
  attempts integer NOT NULL CHECK (attempts>=0),
  PRIMARY KEY(user_id,window_start)
);
CREATE TABLE grp_audit.ai_executions (
  execution_id uuid PRIMARY KEY,
  actor_user_id bigint NOT NULL REFERENCES grp.users(user_id),
  workflow varchar(40) NOT NULL CHECK (workflow IN ('INTAKE_UNDERSTANDING')),
  model varchar(200) NOT NULL,
  outcome varchar(16) NOT NULL CHECK (outcome IN ('STARTED','SUCCESS','FAILED','RATE_LIMITED')),
  correlation_id uuid NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz
);

CREATE FUNCTION grp_api.begin_ai_intake(p_actor bigint,p_correlation uuid,p_model varchar)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  inserted integer;
BEGIN
  IF p_actor IS NULL OR p_correlation IS NULL OR p_model IS NULL OR length(p_model)>200 THEN
    RAISE EXCEPTION 'invalid AI request metadata' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM grp.users u WHERE u.user_id=p_actor AND u.account_state='ACTIVE'
      AND u.is_active IS TRUE AND u.user_type='1'
      AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id)) THEN
    RAISE EXCEPTION 'citizen account unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO grp.ai_user_rate_limits(user_id,window_start,attempts)
    VALUES (p_actor,date_bin(interval '15 minutes',now(),timestamptz '2000-01-01 00:00:00+00'),1)
    ON CONFLICT(user_id,window_start) DO UPDATE SET attempts=grp.ai_user_rate_limits.attempts+1
      WHERE grp.ai_user_rate_limits.attempts<20
    RETURNING attempts INTO inserted;
  IF inserted IS NULL THEN
    INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
      VALUES(p_actor,'AI_INTAKE_RATE_LIMIT','AI_WORKFLOW',NULL,p_correlation,'RATE_LIMITED');
    RETURN false;
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  INSERT INTO grp_audit.ai_executions(execution_id,actor_user_id,workflow,model,outcome,correlation_id)
    VALUES(p_correlation,p_actor,'INTAKE_UNDERSTANDING',p_model,'STARTED',p_correlation);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
    VALUES(p_actor,'AI_INTAKE_STARTED','AI_WORKFLOW',p_model,p_correlation,'STARTED');
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.begin_ai_intake(bigint,uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.begin_ai_intake(bigint,uuid,varchar) TO grp_app;

CREATE FUNCTION grp_api.finish_ai_intake(p_correlation uuid,p_outcome varchar)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  execution grp_audit.ai_executions%ROWTYPE;
BEGIN
  IF p_correlation IS NULL OR p_outcome NOT IN ('SUCCESS','FAILED') THEN
    RAISE EXCEPTION 'invalid AI completion metadata' USING ERRCODE='22023';
  END IF;
  UPDATE grp_audit.ai_executions SET outcome=p_outcome,completed_at=now()
   WHERE correlation_id=p_correlation AND outcome='STARTED' RETURNING * INTO execution;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'AI execution not found' USING ERRCODE='22023';
  END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
    VALUES(execution.actor_user_id,'AI_INTAKE_'||p_outcome,'AI_WORKFLOW',execution.model,
           p_correlation,p_outcome);
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.finish_ai_intake(uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.finish_ai_intake(uuid,varchar) TO grp_app;
