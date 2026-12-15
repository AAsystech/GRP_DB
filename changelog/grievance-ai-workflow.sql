-- GRP-011: additive support for the owner-directed AI-first grievance flow.
-- Model outputs remain recommendations. No raw prompts/audio/reasoning are
-- persisted here; the original grievance remains in the existing protected
-- tickets.description column.

ALTER TABLE grp.grievance_submissions
  ALTER COLUMN incident_area_id DROP NOT NULL,
  ADD COLUMN location_source varchar(32),
  ADD COLUMN location_confirmed_at timestamptz,
  ADD COLUMN external_ai_consent boolean NOT NULL DEFAULT false,
  ADD COLUMN external_ai_consent_at timestamptz,
  ADD CONSTRAINT grievance_location_source_check CHECK (
    location_source IS NULL OR location_source IN
      ('CITIZEN_TEXT_CONFIRMATION','CITIZEN_SELECTED','GPS_CONFIRMATION','UNRESOLVED')
  ),
  ADD CONSTRAINT grievance_location_confirmation_check CHECK (
    (incident_area_id IS NULL AND location_source IN ('UNRESOLVED', 'CITIZEN_TEXT_CONFIRMATION')) OR
    (incident_area_id IS NOT NULL AND location_source IN
      ('CITIZEN_TEXT_CONFIRMATION','CITIZEN_SELECTED','GPS_CONFIRMATION')) OR
    (incident_area_id IS NULL AND location_source IS NULL)
  ),
  ADD CONSTRAINT grievance_external_ai_consent_check CHECK (
    (external_ai_consent IS FALSE AND external_ai_consent_at IS NULL) OR
    (external_ai_consent IS TRUE AND external_ai_consent_at IS NOT NULL)
  );

ALTER TABLE grp.staff_profiles
  ADD COLUMN availability_status varchar(16) NOT NULL DEFAULT 'UNKNOWN',
  ADD COLUMN public_email_visible boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT staff_availability_status_check
    CHECK (availability_status IN ('UNKNOWN','AVAILABLE','UNAVAILABLE'));

ALTER TABLE grp_audit.ai_executions DROP CONSTRAINT ai_executions_workflow_check;
ALTER TABLE grp_audit.ai_executions ADD CONSTRAINT ai_executions_workflow_check
  CHECK (workflow IN ('INTAKE_UNDERSTANDING','VOICE_TRANSCRIPTION','CASE_PROCESSING','SPEECH_SYNTHESIS'));

CREATE OR REPLACE FUNCTION grp_api.finish_ai_intake(p_correlation uuid,p_outcome varchar)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE execution grp_audit.ai_executions%ROWTYPE;
BEGIN
  IF p_correlation IS NULL OR p_outcome NOT IN ('SUCCESS','FAILED') THEN
    RAISE EXCEPTION 'invalid AI completion metadata' USING ERRCODE='22023';
  END IF;
  UPDATE grp_audit.ai_executions SET outcome=p_outcome,completed_at=now()
   WHERE correlation_id=p_correlation AND outcome='STARTED' RETURNING * INTO execution;
  IF NOT FOUND THEN RAISE EXCEPTION 'AI execution not found' USING ERRCODE='22023'; END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
    VALUES(execution.actor_user_id,'AI_'||execution.workflow||'_'||p_outcome,'AI_WORKFLOW',execution.model,
           p_correlation,p_outcome);
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.finish_ai_intake(uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.finish_ai_intake(uuid,varchar) TO grp_app;

CREATE TABLE grp.intake_ai_drafts (
  draft_id uuid PRIMARY KEY,
  citizen_user_id bigint NOT NULL REFERENCES grp.users(user_id),
  model_name varchar(200) NOT NULL,
  prompt_version varchar(80) NOT NULL,
  correlation_id uuid NOT NULL UNIQUE,
  language_code varchar(2) NOT NULL CHECK (language_code IN ('en','te')),
  issue_category_id bigint REFERENCES grp.issue_categories(category_id),
  recommended_priority varchar(16) CHECK (recommended_priority IN ('LOW','MEDIUM','HIGH','CRITICAL')),
  location_candidate_area_ids bigint[] NOT NULL DEFAULT ARRAY[]::bigint[],
  confidence numeric(5,4) CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 1),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT now()+interval '30 minutes',
  consumed_at timestamptz,
  CHECK (cardinality(location_candidate_area_ids)<=5),
  CHECK (expires_at>created_at)
);
CREATE INDEX intake_ai_drafts_expiry_idx ON grp.intake_ai_drafts(expires_at);

CREATE TABLE grp.grievance_ai_assessments (
  assessment_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  workflow varchar(32) NOT NULL CHECK (workflow IN ('INTAKE_UNDERSTANDING','CASE_PROCESSING')),
  model_name varchar(200) NOT NULL,
  prompt_version varchar(80) NOT NULL,
  correlation_id uuid NOT NULL UNIQUE,
  language_code varchar(2) CHECK (language_code IN ('en','te')),
  citizen_confirmed_summary text CHECK (citizen_confirmed_summary IS NULL OR length(citizen_confirmed_summary)<=2000),
  issue_category_id bigint REFERENCES grp.issue_categories(category_id),
  recommended_department_id bigint REFERENCES grp.departments(department_id),
  recommended_officer_user_id bigint REFERENCES grp.users(user_id),
  recommended_priority varchar(16) CHECK (recommended_priority IN ('LOW','MEDIUM','HIGH','CRITICAL')),
  location_candidate_area_id bigint REFERENCES grp.geo_areas(area_id),
  confidence numeric(5,4) CHECK (confidence IS NULL OR confidence BETWEEN 0 AND 1),
  requires_human_review boolean NOT NULL DEFAULT false,
  recommendation_state varchar(24) NOT NULL DEFAULT 'SUGGESTED'
    CHECK (recommendation_state IN ('SUGGESTED','VALIDATED','APPLIED','REVIEW_REQUIRED')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX grievance_ai_assessments_ticket_time_idx
  ON grp.grievance_ai_assessments(ticket_id,created_at DESC);

CREATE TABLE grp.grievance_routing_state (
  ticket_id bigint PRIMARY KEY REFERENCES grp.tickets(ticket_id),
  state varchar(24) NOT NULL CHECK (state IN ('PENDING_LOCATION','PENDING_ROUTING','REVIEW_REQUIRED','ASSIGNED')),
  reason_code varchar(40) NOT NULL CHECK (reason_code IN
    ('LOCATION_UNRESOLVED','PENDING_AI_PROCESSING','NO_ELIGIBLE_OFFICER','POLICY_REVIEW_REQUIRED','ASSIGNED')),
  updated_at timestamptz NOT NULL DEFAULT now(),
  version integer NOT NULL DEFAULT 1 CHECK (version > 0)
);

CREATE TABLE grp.grievance_workflow_outbox (
  job_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  workflow varchar(32) NOT NULL CHECK (workflow IN ('CASE_PROCESSING')),
  state varchar(16) NOT NULL DEFAULT 'PENDING' CHECK (state IN ('PENDING','RUNNING','RETRY','COMPLETE','REVIEW_REQUIRED')),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count>=0),
  available_at timestamptz NOT NULL DEFAULT now(),
  lease_id uuid,
  lease_until timestamptz,
  last_error_category varchar(40),
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  UNIQUE(ticket_id,workflow),
  CHECK (lease_until IS NULL OR lease_id IS NOT NULL),
  CHECK (last_error_category IS NULL OR last_error_category IN
    ('provider_error','invalid_output','privacy_gate','database_error','no_candidates','policy_review','rate_limit'))
);
CREATE INDEX grievance_outbox_due_idx ON grp.grievance_workflow_outbox(available_at,job_id)
  WHERE state IN ('PENDING','RETRY');

CREATE TABLE grp.grievance_related_cases (
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  related_ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  relation_type varchar(24) NOT NULL CHECK (relation_type IN ('POTENTIAL_DUPLICATE','RELATED')),
  recommendation_id bigint NOT NULL REFERENCES grp.grievance_ai_assessments(assessment_id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(ticket_id,related_ticket_id,relation_type),
  CHECK (ticket_id<>related_ticket_id)
);

CREATE TABLE grp.ticket_action_plans (
  plan_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ticket_id bigint NOT NULL REFERENCES grp.tickets(ticket_id),
  recommendation_id bigint NOT NULL REFERENCES grp.grievance_ai_assessments(assessment_id),
  state varchar(28) NOT NULL DEFAULT 'PENDING_OFFICER_REVIEW'
    CHECK (state IN ('PENDING_ASSIGNMENT','PENDING_OFFICER_REVIEW','APPROVED','MODIFIED','REJECTED')),
  created_at timestamptz NOT NULL DEFAULT now(),
  reviewed_by bigint REFERENCES grp.users(user_id),
  reviewed_at timestamptz,
  review_note text CHECK (review_note IS NULL OR length(review_note)<=2000),
  CHECK ((reviewed_by IS NULL AND reviewed_at IS NULL) OR (reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL))
);
CREATE INDEX ticket_action_plans_ticket_idx ON grp.ticket_action_plans(ticket_id,created_at DESC);

CREATE TABLE grp.ticket_plan_actions (
  action_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  plan_id bigint NOT NULL REFERENCES grp.ticket_action_plans(plan_id),
  sequence_no smallint NOT NULL CHECK (sequence_no BETWEEN 1 AND 8),
  description text NOT NULL CHECK (length(btrim(description)) BETWEEN 1 AND 1000),
  evidence_to_collect text[] NOT NULL DEFAULT ARRAY[]::text[],
  state varchar(20) NOT NULL DEFAULT 'PROPOSED'
    CHECK (state IN ('PROPOSED','PENDING_AUTHORITY','READY','IN_PROGRESS','COMPLETE','CANCELLED')),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(plan_id,sequence_no),
  CHECK (cardinality(evidence_to_collect)<=5)
);

CREATE TABLE grp.ticket_attachment_blobs (
  attachment_id bigint PRIMARY KEY REFERENCES grp.ticket_attachments(attachment_id),
  content_bytes bytea NOT NULL CHECK (octet_length(content_bytes) BETWEEN 1 AND 10000000),
  content_sha256 bytea NOT NULL CHECK (octet_length(content_sha256)=32),
  created_at timestamptz NOT NULL DEFAULT now()
);

REVOKE ALL ON grp.grievance_ai_assessments,grp.grievance_routing_state,
  grp.grievance_workflow_outbox,grp.grievance_related_cases,grp.ticket_action_plans,
  grp.ticket_plan_actions,grp.ticket_attachment_blobs,grp.intake_ai_drafts FROM PUBLIC,grp_app;

CREATE FUNCTION grp_api.store_intake_ai_draft(
  p_actor bigint,p_draft_id uuid,p_correlation uuid,p_model varchar,p_prompt_version varchar,
  p_language varchar,p_category_id bigint,p_priority varchar,p_location_ids bigint[],p_confidence numeric
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE citizen_country bigint;
BEGIN
  IF p_actor IS NULL OR p_draft_id IS NULL OR p_correlation IS NULL OR p_model IS NULL OR length(p_model)>200
     OR p_prompt_version IS NULL OR length(p_prompt_version)>80 OR p_language NOT IN ('en','te')
     OR p_priority IS NOT NULL AND p_priority NOT IN ('LOW','MEDIUM','HIGH','CRITICAL')
     OR p_location_ids IS NULL OR cardinality(p_location_ids)>5
     OR (SELECT count(DISTINCT x) FROM unnest(p_location_ids) x)<>cardinality(p_location_ids)
     OR p_confidence IS NOT NULL AND (p_confidence<0 OR p_confidence>1) THEN
    RAISE EXCEPTION 'invalid AI assessment metadata' USING ERRCODE='22023';
  END IF;
  SELECT a.country_id INTO citizen_country FROM grp.users u
    JOIN grp.user_addresses a ON a.user_id=u.user_id AND a.valid_to IS NULL
   WHERE u.user_id=p_actor AND u.user_type='1' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id);
  IF citizen_country IS NULL OR p_category_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM grp.issue_categories c WHERE c.category_id=p_category_id AND c.is_active IS TRUE) OR
    cardinality(p_location_ids)<>(SELECT count(*) FROM grp.geo_areas g JOIN grp.countries c ON c.country_id=g.country_id
      WHERE g.area_id=ANY(p_location_ids) AND g.country_id=citizen_country AND g.is_active IS TRUE
        AND c.is_service_country IS TRUE AND c.is_active IS TRUE) THEN
    RAISE EXCEPTION 'AI reference candidate is unavailable' USING ERRCODE='23514';
  END IF;
  DELETE FROM grp.intake_ai_drafts WHERE citizen_user_id=p_actor AND expires_at<now();
  INSERT INTO grp.intake_ai_drafts(draft_id,citizen_user_id,model_name,prompt_version,correlation_id,
    language_code,issue_category_id,recommended_priority,location_candidate_area_ids,confidence)
  VALUES(p_draft_id,p_actor,p_model,p_prompt_version,p_correlation,p_language,p_category_id,p_priority,p_location_ids,p_confidence)
  ON CONFLICT(draft_id) DO UPDATE SET model_name=EXCLUDED.model_name,prompt_version=EXCLUDED.prompt_version,
    correlation_id=EXCLUDED.correlation_id,language_code=EXCLUDED.language_code,
    issue_category_id=EXCLUDED.issue_category_id,recommended_priority=EXCLUDED.recommended_priority,
    location_candidate_area_ids=EXCLUDED.location_candidate_area_ids,confidence=EXCLUDED.confidence,
    created_at=now(),expires_at=now()+interval '30 minutes'
  WHERE grp.intake_ai_drafts.citizen_user_id=p_actor AND grp.intake_ai_drafts.consumed_at IS NULL
    AND grp.intake_ai_drafts.expires_at>now();
  IF NOT FOUND THEN RAISE EXCEPTION 'AI intake draft is unavailable' USING ERRCODE='22023'; END IF;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.store_intake_ai_draft(bigint,uuid,uuid,varchar,varchar,varchar,bigint,varchar,bigint[],numeric) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.store_intake_ai_draft(bigint,uuid,uuid,varchar,varchar,varchar,bigint,varchar,bigint[],numeric) TO grp_app;

CREATE FUNCTION grp_api.intake_reference_candidates(p_actor bigint,p_narrative text,p_language varchar)
RETURNS TABLE(country_id bigint,categories jsonb,locations jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE citizen_country bigint;
BEGIN
  SELECT a.country_id INTO citizen_country FROM grp.users u
    JOIN grp.user_addresses a ON a.user_id=u.user_id AND a.valid_to IS NULL
   WHERE u.user_id=p_actor AND u.user_type='1' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id);
  IF citizen_country IS NULL OR p_narrative IS NULL OR length(p_narrative)>10000 OR p_language NOT IN ('en','te') THEN
    RAISE EXCEPTION 'AI reference lookup is unavailable' USING ERRCODE='42501';
  END IF;
  RETURN QUERY
  WITH RECURSIVE candidates AS (
    SELECT g.area_id,g.country_id,g.parent_area_id,g.area_kind,g.official_code,
      COALESCE(NULLIF(btrim(CASE WHEN p_language='te' THEN g.name_te ELSE g.name_en END),''),
        NULLIF(btrim(g.name_en),''),NULLIF(btrim(g.name_te),'')) AS label
      FROM grp.geo_areas g JOIN grp.countries c ON c.country_id=g.country_id
     WHERE g.country_id=citizen_country AND g.is_active IS TRUE AND c.is_active IS TRUE AND c.is_service_country IS TRUE
       AND NULLIF(btrim(COALESCE(g.name_en,'')||COALESCE(g.name_te,'')),'') IS NOT NULL
       AND ((length(COALESCE(g.name_en,''))>2 AND position(lower(g.name_en) in lower(p_narrative))>0)
         OR (length(COALESCE(g.name_te,''))>2 AND position(lower(g.name_te) in lower(p_narrative))>0)
         OR (g.official_code IS NOT NULL AND position(upper(g.official_code) in upper(p_narrative))>0))
  ), walk AS (
    SELECT c.area_id AS matched_id,c.country_id,c.parent_area_id,c.area_kind,c.official_code,c.label,
      ARRAY[c.area_id]::bigint[] AS seen,c.label::text AS path,0 AS depth
      FROM candidates c
    UNION ALL
    SELECT w.matched_id,p.country_id,p.parent_area_id,w.area_kind,w.official_code,w.label,
      w.seen||p.area_id,COALESCE(NULLIF(btrim(CASE WHEN p_language='te' THEN p.name_te ELSE p.name_en END),''),
        NULLIF(btrim(p.name_en),''),NULLIF(btrim(p.name_te),''),'')||' › '||w.path,w.depth+1
      FROM walk w JOIN grp.geo_areas p ON p.area_id=w.parent_area_id AND p.country_id=w.country_id
     WHERE w.parent_area_id IS NOT NULL AND w.depth<12 AND NOT p.area_id=ANY(w.seen)
  ), location_rows AS (
    SELECT w.matched_id,w.country_id,w.parent_area_id,w.area_kind,w.official_code,w.label,w.path
      FROM walk w WHERE w.parent_area_id IS NULL
     ORDER BY length(w.label) DESC,w.matched_id LIMIT 60
  )
  SELECT citizen_country,
    COALESCE((SELECT jsonb_agg(jsonb_build_object('id',c.category_id,'label',c.category_name,
      'department_id',c.dept_id) ORDER BY c.category_id)
    FROM grp.issue_categories c JOIN grp.departments d ON d.department_id=c.dept_id
    WHERE c.is_active IS TRUE AND d.is_active IS TRUE),'[]'::jsonb),
    COALESCE((SELECT jsonb_agg(jsonb_build_object('id',l.matched_id,'country_id',l.country_id,
      'parent_id',l.parent_area_id,'kind',l.area_kind,'label',l.label,'parent_path',l.path,
      'official_code',l.official_code) ORDER BY l.label,l.matched_id) FROM location_rows l),'[]'::jsonb);
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.intake_reference_candidates(bigint,text,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.intake_reference_candidates(bigint,text,varchar) TO grp_app;

CREATE FUNCTION grp_api.begin_ai_auxiliary(p_actor bigint,p_correlation uuid,p_model varchar,p_workflow varchar)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE inserted integer;
BEGIN
  IF p_actor IS NULL OR p_correlation IS NULL OR p_model IS NULL OR length(p_model)>200 OR
     p_workflow NOT IN ('VOICE_TRANSCRIPTION','SPEECH_SYNTHESIS') OR
     NOT EXISTS (SELECT 1 FROM grp.users u WHERE u.user_id=p_actor AND u.account_state='ACTIVE'
       AND u.is_active IS TRUE AND u.user_type='1'
       AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id)) THEN
    RAISE EXCEPTION 'AI assistance is unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO grp.ai_user_rate_limits(user_id,window_start,attempts)
    VALUES (p_actor,date_bin(interval '15 minutes',now(),timestamptz '2000-01-01 00:00:00+00'),1)
    ON CONFLICT(user_id,window_start) DO UPDATE SET attempts=grp.ai_user_rate_limits.attempts+1
      WHERE grp.ai_user_rate_limits.attempts<20
    RETURNING attempts INTO inserted;
  IF inserted IS NULL THEN
    INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
      VALUES(p_actor,'AI_AUXILIARY_RATE_LIMIT','AI_WORKFLOW',p_workflow,p_correlation,'RATE_LIMITED');
    RETURN false;
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  INSERT INTO grp_audit.ai_executions(execution_id,actor_user_id,workflow,model,outcome,correlation_id)
    VALUES(p_correlation,p_actor,p_workflow,p_model,'STARTED',p_correlation);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
    VALUES(p_actor,'AI_AUXILIARY_STARTED','AI_WORKFLOW',p_workflow,p_correlation,'STARTED');
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.begin_ai_auxiliary(bigint,uuid,varchar,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.begin_ai_auxiliary(bigint,uuid,varchar,varchar) TO grp_app;

CREATE FUNCTION grp_api.create_grievance_v2(
  p_actor bigint,p_correlation uuid,p_idempotency_key uuid,p_request_digest bytea,p_draft_id uuid,
  p_title text,p_original_text text,p_language varchar,p_incident_area bigint,
  p_location_source varchar,p_input_mode varchar,p_channel varchar,p_summary text,p_ai_consent boolean
) RETURNS TABLE(ticket_id bigint,ticket_number varchar,created boolean,routing_state varchar)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE
  existing record;
  draft grp.intake_ai_drafts%ROWTYPE;
  new_ticket_id bigint;
  citizen_country bigint;
  resulting_state varchar(24);
  normalized_title text;
BEGIN
  IF p_actor IS NULL OR p_correlation IS NULL OR p_idempotency_key IS NULL
    OR p_request_digest IS NULL OR octet_length(p_request_digest)<>32
    OR p_original_text IS NULL OR length(btrim(p_original_text))<1 OR length(p_original_text)>10000
    OR p_language NOT IN ('en','te') OR p_input_mode NOT IN ('TEXT','VOICE')
    OR p_channel NOT IN ('WEB','MOBILE')
    OR p_location_source NOT IN ('CITIZEN_TEXT_CONFIRMATION','CITIZEN_SELECTED','GPS_CONFIRMATION','UNRESOLVED')
    OR (p_incident_area IS NULL AND p_location_source NOT IN ('UNRESOLVED','CITIZEN_TEXT_CONFIRMATION'))
    OR (p_incident_area IS NOT NULL AND p_location_source='UNRESOLVED')
    OR p_title IS NOT NULL AND (length(btrim(p_title))<1 OR length(p_title)>200)
    OR p_summary IS NOT NULL AND length(p_summary)>2000
    OR p_ai_consent IS NULL
    OR p_draft_id IS NOT NULL AND p_ai_consent IS FALSE
  THEN
    RAISE EXCEPTION 'invalid grievance submission' USING ERRCODE='22023';
  END IF;

  SELECT a.country_id INTO citizen_country
    FROM grp.users u
    JOIN grp.user_addresses a ON a.user_id=u.user_id AND a.valid_to IS NULL
   WHERE u.user_id=p_actor AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND u.user_type='1'
     AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id);
  IF citizen_country IS NULL THEN
    RAISE EXCEPTION 'citizen account unavailable' USING ERRCODE='42501';
  END IF;
  IF p_draft_id IS NOT NULL THEN
    SELECT * INTO draft FROM grp.intake_ai_drafts d WHERE d.draft_id=p_draft_id
      AND d.citizen_user_id=p_actor AND d.consumed_at IS NULL AND d.expires_at>now() FOR UPDATE;
    IF NOT FOUND OR draft.language_code<>p_language OR
       p_incident_area IS NOT NULL AND p_location_source='CITIZEN_TEXT_CONFIRMATION'
         AND NOT p_incident_area=ANY(draft.location_candidate_area_ids) THEN
      RAISE EXCEPTION 'AI assessment is unavailable for this confirmed submission' USING ERRCODE='23514';
    END IF;
  ELSIF p_summary IS NOT NULL THEN
    RAISE EXCEPTION 'AI summary has no validated assessment provenance' USING ERRCODE='23514';
  END IF;
  IF p_incident_area IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM grp.geo_areas g JOIN grp.countries c ON c.country_id=g.country_id
       WHERE g.area_id=p_incident_area AND g.country_id=citizen_country AND g.is_active IS TRUE
         AND c.is_active IS TRUE AND c.is_service_country IS TRUE
     ) THEN
    RAISE EXCEPTION 'citizen or incident location unavailable' USING ERRCODE='23514';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_actor::text||':'||p_idempotency_key::text,0));
  SELECT s.ticket_id,t.ticket_number,s.request_digest,r.state INTO existing
    FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
    JOIN grp.grievance_routing_state r ON r.ticket_id=t.ticket_id
   WHERE s.citizen_user_id=p_actor AND s.idempotency_key=p_idempotency_key;
  IF FOUND THEN
    IF existing.request_digest<>p_request_digest THEN
      RAISE EXCEPTION 'idempotency key reused with different request' USING ERRCODE='22023';
    END IF;
    RETURN QUERY SELECT existing.ticket_id,existing.ticket_number,false,existing.state;
    RETURN;
  END IF;

  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  new_ticket_id := nextval('grp.tickets_ticket_id_seq'::regclass);
  normalized_title := COALESCE(NULLIF(btrim(p_title),''),'Citizen grievance');
  INSERT INTO grp.tickets(ticket_id,ticket_number,created_by_user_id,category_id,priority,title,description,
                          source_channel,current_status,ai_used)
    VALUES (new_ticket_id,'FZU-'||new_ticket_id::text,p_actor,
            CASE WHEN p_draft_id IS NULL THEN NULL ELSE draft.issue_category_id END,NULL,
            normalized_title,btrim(p_original_text),p_channel,'OPEN',p_draft_id IS NOT NULL);
  INSERT INTO grp.ticket_status_history(status_hist_id,ticket_id,old_status,new_status,changed_by,change_reason)
    VALUES (nextval('grp.ticket_status_history_status_hist_id_seq'::regclass),new_ticket_id,
            NULL,'OPEN',p_actor,'Citizen submission received');
  INSERT INTO grp.grievance_submissions(ticket_id,citizen_user_id,idempotency_key,request_digest,
                                        input_mode,language_code,incident_area_id,location_source,location_confirmed_at,
                                        external_ai_consent,external_ai_consent_at)
    VALUES (new_ticket_id,p_actor,p_idempotency_key,p_request_digest,p_input_mode,p_language,p_incident_area,
            p_location_source,CASE WHEN p_incident_area IS NULL THEN NULL ELSE now() END,
            p_ai_consent,CASE WHEN p_ai_consent THEN now() ELSE NULL END);
  resulting_state := CASE WHEN p_incident_area IS NULL THEN 'PENDING_LOCATION' ELSE 'PENDING_ROUTING' END;
  INSERT INTO grp.grievance_routing_state(ticket_id,state,reason_code)
    VALUES (new_ticket_id,resulting_state,
            CASE WHEN p_incident_area IS NULL THEN 'LOCATION_UNRESOLVED' ELSE 'PENDING_AI_PROCESSING' END);
  INSERT INTO grp.grievance_workflow_outbox(ticket_id,workflow)
    VALUES (new_ticket_id,'CASE_PROCESSING');
  IF p_draft_id IS NOT NULL THEN
    INSERT INTO grp.grievance_ai_assessments(ticket_id,workflow,model_name,prompt_version,correlation_id,
      language_code,citizen_confirmed_summary,issue_category_id,recommended_priority,location_candidate_area_id,
      confidence,requires_human_review,recommendation_state)
    VALUES (new_ticket_id,'INTAKE_UNDERSTANDING',draft.model_name,draft.prompt_version,draft.correlation_id,p_language,
      p_summary,draft.issue_category_id,draft.recommended_priority,p_incident_area,draft.confidence,true,'VALIDATED');
    UPDATE grp.intake_ai_drafts SET consumed_at=now() WHERE draft_id=p_draft_id AND citizen_user_id=p_actor;
  END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES (p_actor,'GRIEVANCE_INTAKE_CONFIRMED','GRIEVANCE',new_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('input_mode',p_input_mode,'location_confirmed',p_incident_area IS NOT NULL,
                         'ai_assessment_stored',p_draft_id IS NOT NULL));
  RETURN QUERY SELECT new_ticket_id,('FZU-'||new_ticket_id::text)::varchar,true,resulting_state;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.create_grievance_v2(bigint,uuid,uuid,bytea,uuid,text,text,varchar,bigint,varchar,varchar,varchar,text,boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.create_grievance_v2(bigint,uuid,uuid,bytea,uuid,text,text,varchar,bigint,varchar,varchar,varchar,text,boolean) TO grp_app;

CREATE FUNCTION grp_api.search_incident_locations(p_actor bigint,p_country_id bigint,p_query text,p_language varchar)
RETURNS TABLE(area_id bigint,country_id bigint,parent_area_id bigint,area_kind varchar,label text,parent_path text,official_code varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  WITH RECURSIVE matches AS (
    SELECT g.area_id,g.country_id,g.parent_area_id,g.area_kind,g.name_en,g.name_te,g.official_code,
      COALESCE(NULLIF(btrim(CASE WHEN p_language='te' THEN g.name_te ELSE g.name_en END),''),
               NULLIF(btrim(g.name_en),''),NULLIF(btrim(g.name_te),'')) AS own_label
    FROM grp.geo_areas g JOIN grp.countries c ON c.country_id=g.country_id
    WHERE g.country_id=p_country_id AND g.is_active IS TRUE AND c.is_active IS TRUE AND c.is_service_country IS TRUE
      AND NULLIF(btrim(COALESCE(g.name_en,'')||COALESCE(g.name_te,'')),'') IS NOT NULL
      AND (lower(COALESCE(g.name_en,'')) LIKE '%'||lower(btrim(p_query))||'%'
           OR lower(COALESCE(g.name_te,'')) LIKE '%'||lower(btrim(p_query))||'%'
           OR g.official_code=upper(btrim(p_query)))
      AND EXISTS (SELECT 1 FROM grp.users u WHERE u.user_id=p_actor AND u.user_type='1'
        AND u.account_state='ACTIVE' AND u.is_active IS TRUE
        AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id))
  ), walk AS (
    SELECT m.area_id AS matched_id,m.country_id,m.parent_area_id,m.area_kind,m.official_code AS matched_code,
           m.own_label AS label,ARRAY[m.area_id]::bigint[] AS seen,
           COALESCE(m.own_label,'')::text AS path,0 AS depth
      FROM matches m
    UNION ALL
    SELECT w.matched_id,p.country_id,p.parent_area_id,p.area_kind,w.matched_code,
           w.label, w.seen||p.area_id,
           COALESCE(NULLIF(btrim(CASE WHEN p_language='te' THEN p.name_te ELSE p.name_en END),''),
                    NULLIF(btrim(p.name_en),''),NULLIF(btrim(p.name_te),''),'')||' › '||w.path,
           w.depth+1
      FROM walk w JOIN grp.geo_areas p ON p.area_id=w.parent_area_id AND p.country_id=w.country_id
     WHERE w.parent_area_id IS NOT NULL AND w.depth<12 AND NOT p.area_id=ANY(w.seen)
  )
  SELECT w.matched_id,w.country_id,
         (SELECT g.parent_area_id FROM grp.geo_areas g WHERE g.area_id=w.matched_id),
         (SELECT g.area_kind FROM grp.geo_areas g WHERE g.area_id=w.matched_id),w.label,
         w.path,w.matched_code
    FROM walk w WHERE w.parent_area_id IS NULL
   ORDER BY w.label,w.matched_id
   LIMIT 50
$function$;
REVOKE ALL ON FUNCTION grp_api.search_incident_locations(bigint,bigint,text,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.search_incident_locations(bigint,bigint,text,varchar) TO grp_app;

CREATE FUNCTION grp_api.search_my_incident_locations(p_actor bigint,p_query text,p_language varchar)
RETURNS TABLE(area_id bigint,country_id bigint,parent_area_id bigint,area_kind varchar,label text,parent_path text,official_code varchar)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT result.* FROM grp.user_addresses address
  CROSS JOIN LATERAL grp_api.search_incident_locations(p_actor,address.country_id,p_query,p_language) result
  WHERE address.user_id=p_actor AND address.valid_to IS NULL
    AND NULLIF(btrim(p_query),'') IS NOT NULL AND length(btrim(p_query)) BETWEEN 2 AND 160
  ORDER BY result.label,result.area_id
$function$;
REVOKE ALL ON FUNCTION grp_api.search_my_incident_locations(bigint,text,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.search_my_incident_locations(bigint,text,varchar) TO grp_app;

CREATE FUNCTION grp_api.confirm_grievance_location(p_actor bigint,p_ticket_id bigint,p_area_id bigint,p_correlation uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE citizen_country bigint;
BEGIN
  SELECT a.country_id INTO citizen_country FROM grp.users u
    JOIN grp.user_addresses a ON a.user_id=u.user_id AND a.valid_to IS NULL
   WHERE u.user_id=p_actor AND u.user_type='1' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id);
  IF citizen_country IS NULL OR p_ticket_id IS NULL OR p_area_id IS NULL OR p_correlation IS NULL OR
     NOT EXISTS (SELECT 1 FROM grp.geo_areas g JOIN grp.countries c ON c.country_id=g.country_id
       WHERE g.area_id=p_area_id AND g.country_id=citizen_country AND g.is_active IS TRUE
         AND c.is_active IS TRUE AND c.is_service_country IS TRUE) OR
     NOT EXISTS (SELECT 1 FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
       WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor AND s.incident_area_id IS NULL
         AND t.current_status='OPEN') THEN
    RAISE EXCEPTION 'incident location confirmation is unavailable' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  UPDATE grp.grievance_submissions SET incident_area_id=p_area_id,
    location_source='CITIZEN_SELECTED',location_confirmed_at=now()
   WHERE ticket_id=p_ticket_id AND citizen_user_id=p_actor AND incident_area_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'incident location was already confirmed' USING ERRCODE='22023'; END IF;
  UPDATE grp.grievance_routing_state SET state='PENDING_ROUTING',reason_code='PENDING_AI_PROCESSING',
    updated_at=now(),version=version+1 WHERE ticket_id=p_ticket_id AND state='PENDING_LOCATION';
  IF NOT FOUND THEN RAISE EXCEPTION 'grievance is not awaiting location confirmation' USING ERRCODE='22023'; END IF;
  UPDATE grp.grievance_workflow_outbox SET state='PENDING',available_at=now(),attempt_count=0,
    lease_id=NULL,lease_until=NULL,last_error_category=NULL,completed_at=NULL
   WHERE ticket_id=p_ticket_id AND workflow='CASE_PROCESSING';
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
   VALUES(p_actor,'GRIEVANCE_LOCATION_CONFIRMED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
     jsonb_build_object('source','CITIZEN_SELECTED'));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.confirm_grievance_location(bigint,bigint,bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.confirm_grievance_location(bigint,bigint,bigint,uuid) TO grp_app;

CREATE FUNCTION grp_api.list_citizen_grievances_v2(p_actor bigint,p_language varchar)
RETURNS TABLE(ticket_id bigint,ticket_number varchar,title varchar,current_status varchar,priority varchar,
  created_at timestamp without time zone,description text,language_code varchar,incident_area_id bigint,
  area_label text,summary text,department_name text,officer_name text,officer_designation text,
  officer_public_email text,routing_state varchar,routing_reason varchar,status_history jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT t.ticket_id,t.ticket_number,t.title,t.current_status,t.priority,t.created_at,t.description,
         s.language_code,s.incident_area_id,
         CASE WHEN g.area_id IS NULL THEN
           CASE WHEN p_language='te' THEN 'ప్రాంత నిర్ధారణ పెండింగ్‌లో ఉంది' ELSE 'Location confirmation pending' END
           ELSE CASE WHEN p_language='te' THEN COALESCE(NULLIF(btrim(g.name_te),''),NULLIF(btrim(g.name_en),''),
             'పేరు లేని ప్రాంతం (ID '||g.area_id::text||')')
             ELSE COALESCE(NULLIF(btrim(g.name_en),''),'Unnamed area (ID '||g.area_id::text||')') END END,
         assessment.citizen_confirmed_summary,d.dept_name::text,
         CASE WHEN officer.user_id IS NULL THEN NULL ELSE trim(officer.first_name||' '||officer.last_name) END,
         sp.designation,
         CASE WHEN sp.public_email_visible IS TRUE THEN public_contact.normalized_value ELSE NULL END,
         routing.state,routing.reason_code,
         COALESCE(history.events,'[]'::jsonb)
    FROM grp.grievance_submissions s
    JOIN grp.tickets t ON t.ticket_id=s.ticket_id
    LEFT JOIN grp.geo_areas g ON g.area_id=s.incident_area_id
    LEFT JOIN grp.grievance_routing_state routing ON routing.ticket_id=t.ticket_id
    LEFT JOIN LATERAL (SELECT a.citizen_confirmed_summary FROM grp.grievance_ai_assessments a
      WHERE a.ticket_id=t.ticket_id AND a.workflow='INTAKE_UNDERSTANDING'
      ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1) assessment ON true
    LEFT JOIN LATERAL (SELECT x.assigned_to_user_id,x.assigned_dept_id FROM grp.ticket_assignments x
      WHERE x.ticket_id=t.ticket_id AND x.unassigned_at IS NULL
      ORDER BY x.assigned_at DESC,x.assignment_id DESC LIMIT 1) assignment ON true
    LEFT JOIN grp.departments d ON d.department_id=assignment.assigned_dept_id
    LEFT JOIN grp.users officer ON officer.user_id=assignment.assigned_to_user_id
      AND officer.account_state='ACTIVE' AND officer.is_active IS TRUE
    LEFT JOIN grp.staff_profiles sp ON sp.user_id=officer.user_id AND sp.employment_status='ACTIVE'
    LEFT JOIN LATERAL (SELECT c.normalized_value FROM grp.user_contacts c
      WHERE c.user_id=officer.user_id AND c.channel='EMAIL' AND c.verified_at IS NOT NULL
        AND c.retired_at IS NULL LIMIT 1) public_contact ON true
    LEFT JOIN LATERAL (SELECT jsonb_agg(jsonb_build_object('status',h.new_status,'changed_at',h.changed_at)
      ORDER BY h.changed_at,h.status_hist_id) AS events
      FROM grp.ticket_status_history h WHERE h.ticket_id=t.ticket_id) history ON true
   WHERE s.citizen_user_id=p_actor
   ORDER BY t.created_at DESC,t.ticket_id DESC
$function$;
REVOKE ALL ON FUNCTION grp_api.list_citizen_grievances_v2(bigint,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.list_citizen_grievances_v2(bigint,varchar) TO grp_app;

CREATE FUNCTION grp_api.list_citizen_messages(p_actor bigint)
RETURNS TABLE(ticket_id bigint,ticket_number varchar,comment_text text,created_at timestamp without time zone)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT t.ticket_id,t.ticket_number,c.comment_text,c.created_at
    FROM grp.ticket_comments c JOIN grp.tickets t ON t.ticket_id=c.ticket_id
    JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
   WHERE s.citizen_user_id=p_actor AND c.visibility='PUBLIC'
   ORDER BY c.created_at DESC,c.comment_id DESC
$function$;
REVOKE ALL ON FUNCTION grp_api.list_citizen_messages(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.list_citizen_messages(bigint) TO grp_app;

CREATE FUNCTION grp_api.add_citizen_attachment(p_actor bigint,p_correlation uuid,p_ticket_id bigint,
  p_file_name text,p_content_type varchar,p_content bytea,p_content_sha256 bytea)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE attachment_key bigint; clean_name text;
BEGIN
  IF p_actor IS NULL OR p_correlation IS NULL OR p_ticket_id IS NULL OR p_content IS NULL
     OR octet_length(p_content) NOT BETWEEN 1 AND 10000000 OR octet_length(p_content_sha256)<>32
     OR p_content_type NOT IN ('image/jpeg','image/png','application/pdf')
     OR p_file_name IS NULL OR length(p_file_name)>255 THEN
    RAISE EXCEPTION 'invalid grievance attachment' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM grp.tickets t WHERE t.ticket_id=p_ticket_id AND t.created_by_user_id=p_actor
      AND EXISTS (SELECT 1 FROM grp.grievance_submissions s WHERE s.ticket_id=t.ticket_id AND s.citizen_user_id=p_actor)) THEN
    RAISE EXCEPTION 'grievance attachment access denied' USING ERRCODE='42501';
  END IF;
  clean_name := regexp_replace(regexp_replace(p_file_name,'[\\/]','_','g'),'[^[:alnum:]._-]','_','g');
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  INSERT INTO grp.ticket_attachments(ticket_id,file_name,file_type,file_url,uploaded_by)
    VALUES(p_ticket_id,clean_name,p_content_type,NULL,p_actor) RETURNING attachment_id INTO attachment_key;
  INSERT INTO grp.ticket_attachment_blobs(attachment_id,content_bytes,content_sha256)
    VALUES(attachment_key,p_content,p_content_sha256);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_ATTACHMENT_ADDED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('content_type',p_content_type,'size_bytes',octet_length(p_content)));
  RETURN attachment_key;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.add_citizen_attachment(bigint,uuid,bigint,text,varchar,bytea,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.add_citizen_attachment(bigint,uuid,bigint,text,varchar,bytea,bytea) TO grp_app;

CREATE FUNCTION grp_api.list_citizen_attachments(p_actor bigint,p_ticket_id bigint)
RETURNS TABLE(attachment_id bigint,file_name varchar,file_type varchar,uploaded_at timestamp without time zone)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT a.attachment_id,a.file_name,a.file_type,a.uploaded_at
    FROM grp.ticket_attachments a JOIN grp.grievance_submissions s ON s.ticket_id=a.ticket_id
   WHERE s.citizen_user_id=p_actor AND a.ticket_id=p_ticket_id
   ORDER BY a.uploaded_at,a.attachment_id
$function$;
REVOKE ALL ON FUNCTION grp_api.list_citizen_attachments(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.list_citizen_attachments(bigint,bigint) TO grp_app;

CREATE FUNCTION grp_api.get_citizen_attachment(p_actor bigint,p_attachment_id bigint)
RETURNS TABLE(ticket_id bigint,file_name varchar,file_type varchar,content_bytes bytea)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT a.ticket_id,a.file_name,a.file_type,b.content_bytes
    FROM grp.ticket_attachments a JOIN grp.ticket_attachment_blobs b ON b.attachment_id=a.attachment_id
    JOIN grp.grievance_submissions s ON s.ticket_id=a.ticket_id
   WHERE a.attachment_id=p_attachment_id AND s.citizen_user_id=p_actor
$function$;
REVOKE ALL ON FUNCTION grp_api.get_citizen_attachment(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.get_citizen_attachment(bigint,bigint) TO grp_app;

CREATE FUNCTION grp_api.case_route_context(p_actor bigint,p_ticket_id bigint)
RETURNS TABLE(ticket_id bigint,title varchar,narrative text,language_code varchar,category_id bigint,
  incident_area_id bigint,confirmed_summary text,departments jsonb,categories jsonb,officers jsonb,related_cases jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  WITH RECURSIVE area_chain(area_id,parent_area_id,seen,depth) AS (
    SELECT g.area_id,g.parent_area_id,ARRAY[g.area_id]::bigint[],0
      FROM grp.grievance_submissions s JOIN grp.geo_areas g ON g.area_id=s.incident_area_id
     WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor
    UNION ALL
    SELECT p.area_id,p.parent_area_id,c.seen||p.area_id,c.depth+1
      FROM area_chain c JOIN grp.geo_areas p ON p.area_id=c.parent_area_id
     WHERE c.parent_area_id IS NOT NULL AND c.depth<12 AND NOT p.area_id=ANY(c.seen)
  ), owner_case AS (
    SELECT t.ticket_id,t.title,t.description,s.language_code,t.category_id,s.incident_area_id,
      assessment.citizen_confirmed_summary
    FROM grp.tickets t JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
    LEFT JOIN LATERAL (SELECT a.citizen_confirmed_summary FROM grp.grievance_ai_assessments a
      WHERE a.ticket_id=t.ticket_id AND a.workflow='INTAKE_UNDERSTANDING'
      ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1) assessment ON true
    WHERE t.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor
      AND EXISTS (SELECT 1 FROM grp.users u WHERE u.user_id=p_actor AND u.user_type='1'
        AND u.account_state='ACTIVE' AND u.is_active IS TRUE
        AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id))
  )
  SELECT c.ticket_id,c.title,c.description,c.language_code,c.category_id,c.incident_area_id,c.citizen_confirmed_summary,
    COALESCE((SELECT jsonb_agg(jsonb_build_object('id',d.department_id,'label',d.dept_name) ORDER BY d.department_id)
      FROM grp.departments d WHERE d.is_active IS TRUE),'[]'::jsonb),
    COALESCE((SELECT jsonb_agg(jsonb_build_object('id',ic.category_id,'label',ic.category_name,
          'department_id',ic.dept_id) ORDER BY ic.category_id)
      FROM grp.issue_categories ic JOIN grp.departments d ON d.department_id=ic.dept_id
      WHERE ic.is_active IS TRUE AND d.is_active IS TRUE),'[]'::jsonb),
    COALESCE((SELECT jsonb_agg(jsonb_build_object('user_id',u.user_id,'department_id',m.department_id,
          'designation',sp.designation,'workload',workload.count) ORDER BY workload.count,u.user_id)
      FROM grp.staff_profiles sp JOIN grp.users u ON u.user_id=sp.user_id
      JOIN grp.staff_department_memberships m ON m.user_id=u.user_id AND m.ends_at IS NULL
      JOIN grp.departments d ON d.department_id=m.department_id AND d.is_active IS TRUE
      JOIN grp.user_application_role_grants ag ON ag.user_id=u.user_id AND ag.revoked_at IS NULL
      JOIN grp.application_roles ar ON ar.role_id=ag.role_id AND ar.role_code='OFFICER'
      CROSS JOIN LATERAL (SELECT count(*)::integer AS count FROM grp.ticket_assignments ta
        JOIN grp.tickets open_ticket ON open_ticket.ticket_id=ta.ticket_id
        WHERE ta.assigned_to_user_id=u.user_id AND ta.unassigned_at IS NULL
          AND open_ticket.current_status NOT IN ('RESOLVED','CLOSED','REJECTED')) workload
      WHERE u.user_type='2' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
        AND sp.employment_status='ACTIVE' AND sp.availability_status='AVAILABLE'
        AND EXISTS (SELECT 1 FROM grp.user_contacts co WHERE co.user_id=u.user_id AND co.channel='SMS'
          AND co.verified_at IS NOT NULL AND co.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.user_contacts co WHERE co.user_id=u.user_id AND co.channel='EMAIL'
          AND co.verified_at IS NOT NULL AND co.retired_at IS NULL)
        AND c.incident_area_id IS NOT NULL
        AND EXISTS (SELECT 1 FROM grp.staff_jurisdictions sj JOIN area_chain ac ON ac.area_id=sj.area_id
          WHERE sj.membership_id=m.membership_id AND sj.ends_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.department_jurisdictions dj JOIN area_chain ac ON ac.area_id=dj.area_id
          WHERE dj.department_id=m.department_id AND dj.ends_at IS NULL)),'[]'::jsonb),
    COALESCE((SELECT jsonb_agg(jsonb_build_object('ticket_id',other.ticket_id,'title',other.title,
          'summary',other.citizen_confirmed_summary,'category_id',other.category_id,'area_id',other.incident_area_id)
          ORDER BY other.created_at DESC,other.ticket_id DESC)
      FROM (SELECT t.ticket_id,t.title,a.citizen_confirmed_summary,t.category_id,s.incident_area_id,t.created_at
        FROM grp.tickets t JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
        LEFT JOIN LATERAL (SELECT ai.citizen_confirmed_summary FROM grp.grievance_ai_assessments ai
          WHERE ai.ticket_id=t.ticket_id ORDER BY ai.created_at DESC,ai.assessment_id DESC LIMIT 1) a ON true
        WHERE t.ticket_id<>p_ticket_id AND t.current_status NOT IN ('CLOSED','REJECTED')
          AND ((c.incident_area_id IS NOT NULL AND s.incident_area_id=c.incident_area_id)
            OR (c.category_id IS NOT NULL AND t.category_id=c.category_id))
        ORDER BY t.created_at DESC,t.ticket_id DESC LIMIT 10) other),'[]'::jsonb)
    FROM owner_case c
$function$;
REVOKE ALL ON FUNCTION grp_api.case_route_context(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.case_route_context(bigint,bigint) TO grp_app;

CREATE FUNCTION grp_api.claim_case_processing_job(p_actor bigint,p_ticket_id bigint,p_lease_id uuid)
RETURNS TABLE(job_id bigint,ticket_id bigint,title varchar,narrative text,language_code varchar,
  category_id bigint,incident_area_id bigint,summary text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_lease_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
     WHERE s.citizen_user_id=p_actor AND s.ticket_id=p_ticket_id) THEN
    RAISE EXCEPTION 'case processing access denied' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  PERFORM set_config('grp.correlation_id',p_lease_id::text,true);
  RETURN QUERY
  WITH claimed AS (
    UPDATE grp.grievance_workflow_outbox o SET state='RUNNING',attempt_count=o.attempt_count+1,
      lease_id=p_lease_id,lease_until=now()+interval '3 minutes',last_error_category=NULL
     WHERE o.ticket_id=p_ticket_id AND o.workflow='CASE_PROCESSING' AND o.available_at<=now()
       AND EXISTS (SELECT 1 FROM grp.grievance_submissions consent
         WHERE consent.ticket_id=o.ticket_id AND consent.external_ai_consent IS TRUE)
       AND (o.state IN ('PENDING','RETRY') OR o.state='RUNNING' AND o.lease_until<now())
       AND EXISTS (SELECT 1 FROM grp.grievance_routing_state r WHERE r.ticket_id=o.ticket_id
         AND r.state IN ('PENDING_ROUTING','REVIEW_REQUIRED'))
     RETURNING o.job_id,o.ticket_id
  )
  SELECT q.job_id,t.ticket_id,t.title,t.description,s.language_code,t.category_id,s.incident_area_id,
    assessment.citizen_confirmed_summary
    FROM claimed q JOIN grp.tickets t ON t.ticket_id=q.ticket_id
    JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
    LEFT JOIN LATERAL (SELECT a.citizen_confirmed_summary FROM grp.grievance_ai_assessments a
      WHERE a.ticket_id=t.ticket_id ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1) assessment ON true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.claim_case_processing_job(bigint,bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.claim_case_processing_job(bigint,bigint,uuid) TO grp_app;

CREATE FUNCTION grp_api.begin_ai_case_processing(p_actor bigint,p_ticket_id bigint,p_correlation uuid,p_model varchar)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE inserted integer;
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_correlation IS NULL OR p_model IS NULL OR length(p_model)>200 OR
     NOT EXISTS (SELECT 1 FROM grp.grievance_submissions s WHERE s.ticket_id=p_ticket_id
       AND s.citizen_user_id=p_actor AND s.external_ai_consent IS TRUE) THEN
    RAISE EXCEPTION 'AI case processing is not authorized' USING ERRCODE='42501';
  END IF;
  INSERT INTO grp.ai_user_rate_limits(user_id,window_start,attempts)
    VALUES (p_actor,date_bin(interval '15 minutes',now(),timestamptz '2000-01-01 00:00:00+00'),1)
    ON CONFLICT(user_id,window_start) DO UPDATE SET attempts=grp.ai_user_rate_limits.attempts+1
      WHERE grp.ai_user_rate_limits.attempts<20
    RETURNING attempts INTO inserted;
  IF inserted IS NULL THEN
    INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
      VALUES(p_actor,'AI_CASE_PROCESSING_RATE_LIMIT','AI_WORKFLOW',p_ticket_id::text,p_correlation,'RATE_LIMITED');
    RETURN false;
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  INSERT INTO grp_audit.ai_executions(execution_id,actor_user_id,workflow,model,outcome,correlation_id)
    VALUES(p_correlation,p_actor,'CASE_PROCESSING',p_model,'STARTED',p_correlation);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
    VALUES(p_actor,'AI_CASE_PROCESSING_STARTED','AI_WORKFLOW',p_ticket_id::text,p_correlation,'STARTED');
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.begin_ai_case_processing(bigint,bigint,uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.begin_ai_case_processing(bigint,bigint,uuid,varchar) TO grp_app;

CREATE FUNCTION grp_api.complete_case_processing(
  p_actor bigint,p_ticket_id bigint,p_lease_id uuid,p_correlation uuid,p_model varchar,p_prompt_version varchar,
  p_department_id bigint,p_officer_user_id bigint,p_priority varchar,p_related_ticket_ids bigint[],
  p_proposed_actions jsonb,p_citizen_message text,p_officer_message text,p_requires_review boolean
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
  IF p_officer_user_id IS NOT NULL AND p_department_id IS NOT NULL AND submission.incident_area_id IS NOT NULL THEN
    WITH RECURSIVE area_chain(area_id,parent_area_id,seen,depth) AS (
      SELECT g.area_id,g.parent_area_id,ARRAY[g.area_id]::bigint[],0 FROM grp.geo_areas g WHERE g.area_id=submission.incident_area_id
      UNION ALL
      SELECT p.area_id,p.parent_area_id,c.seen||p.area_id,c.depth+1 FROM area_chain c
        JOIN grp.geo_areas p ON p.area_id=c.parent_area_id
       WHERE c.parent_area_id IS NOT NULL AND c.depth<12 AND NOT p.area_id=ANY(c.seen)
    )
    SELECT EXISTS (
      SELECT 1 FROM grp.staff_profiles sp JOIN grp.users u ON u.user_id=sp.user_id
      JOIN grp.staff_department_memberships m ON m.user_id=u.user_id AND m.ends_at IS NULL
      JOIN grp.user_application_role_grants ag ON ag.user_id=u.user_id AND ag.revoked_at IS NULL
      JOIN grp.application_roles ar ON ar.role_id=ag.role_id AND ar.role_code='OFFICER'
      WHERE u.user_id=p_officer_user_id AND u.user_type='2' AND u.account_state='ACTIVE' AND u.is_active IS TRUE
        AND sp.employment_status='ACTIVE' AND sp.availability_status='AVAILABLE'
        AND m.department_id=p_department_id
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='SMS'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.channel='EMAIL'
          AND c.verified_at IS NOT NULL AND c.retired_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.staff_jurisdictions sj JOIN area_chain ac ON ac.area_id=sj.area_id
          WHERE sj.membership_id=m.membership_id AND sj.ends_at IS NULL)
        AND EXISTS (SELECT 1 FROM grp.department_jurisdictions dj JOIN area_chain ac ON ac.area_id=dj.area_id
          WHERE dj.department_id=m.department_id AND dj.ends_at IS NULL)
    ) INTO eligible;
  END IF;
  IF p_requires_review IS TRUE THEN eligible := false; END IF;

  INSERT INTO grp.grievance_ai_assessments(ticket_id,workflow,model_name,prompt_version,correlation_id,
    language_code,issue_category_id,recommended_department_id,recommended_officer_user_id,
    recommended_priority,location_candidate_area_id,requires_human_review,recommendation_state)
  VALUES(p_ticket_id,'CASE_PROCESSING',p_model,p_prompt_version,p_correlation,submission.language_code,
    ticket.category_id,p_department_id,p_officer_user_id,p_priority,submission.incident_area_id,
    NOT eligible,CASE WHEN eligible THEN 'VALIDATED' ELSE 'REVIEW_REQUIRED' END)
  RETURNING assessment_id INTO new_assessment;

  new_state := CASE WHEN eligible THEN 'ASSIGNED' ELSE 'REVIEW_REQUIRED' END;
  route_reason := CASE WHEN eligible THEN 'ASSIGNED'
    WHEN submission.incident_area_id IS NULL THEN 'LOCATION_UNRESOLVED'
    WHEN p_requires_review THEN 'POLICY_REVIEW_REQUIRED'
    ELSE 'NO_ELIGIBLE_OFFICER' END;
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
    VALUES(p_ticket_id,p_officer_user_id,p_department_id,'OFFICER',NULL,'AUTO');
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
                         'model',p_model,'prompt_version',p_prompt_version));
  RETURN QUERY SELECT eligible,new_state,route_reason;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.complete_case_processing(bigint,bigint,uuid,uuid,varchar,varchar,bigint,bigint,varchar,bigint[],jsonb,text,text,boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.complete_case_processing(bigint,bigint,uuid,uuid,varchar,varchar,bigint,bigint,varchar,bigint[],jsonb,text,text,boolean) TO grp_app;

CREATE FUNCTION grp_api.release_case_processing_job(p_actor bigint,p_ticket_id bigint,p_lease_id uuid,p_error_category varchar)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE attempts integer;
BEGIN
  IF p_actor IS NULL OR p_error_category NOT IN ('provider_error','invalid_output','privacy_gate','database_error','no_candidates','policy_review','rate_limit')
    OR NOT EXISTS (SELECT 1 FROM grp.grievance_submissions s WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor) THEN
    RAISE EXCEPTION 'case processing access denied' USING ERRCODE='42501';
  END IF;
  SELECT attempt_count INTO attempts FROM grp.grievance_workflow_outbox
    WHERE ticket_id=p_ticket_id AND workflow='CASE_PROCESSING' AND state='RUNNING' AND lease_id=p_lease_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'case processing lease unavailable' USING ERRCODE='22023'; END IF;
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  PERFORM set_config('grp.correlation_id',p_lease_id::text,true);
  IF attempts>=5 THEN
    UPDATE grp.grievance_workflow_outbox SET state='REVIEW_REQUIRED',last_error_category=p_error_category,
      completed_at=now(),lease_id=NULL,lease_until=NULL
     WHERE ticket_id=p_ticket_id AND workflow='CASE_PROCESSING' AND lease_id=p_lease_id;
    UPDATE grp.grievance_routing_state SET state='REVIEW_REQUIRED',reason_code='POLICY_REVIEW_REQUIRED',
      updated_at=now(),version=version+1 WHERE ticket_id=p_ticket_id;
  ELSE
    UPDATE grp.grievance_workflow_outbox SET state='RETRY',last_error_category=p_error_category,
      available_at=now()+CASE attempts WHEN 1 THEN interval '1 minute' WHEN 2 THEN interval '5 minutes'
        WHEN 3 THEN interval '15 minutes' ELSE interval '60 minutes' END,lease_id=NULL,lease_until=NULL
     WHERE ticket_id=p_ticket_id AND workflow='CASE_PROCESSING' AND lease_id=p_lease_id;
  END IF;
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  PERFORM set_config('grp.correlation_id',p_lease_id::text,true);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_AI_PROCESSING_RELEASED','GRIEVANCE',p_ticket_id::text,p_lease_id,'FAILED',
      jsonb_build_object('error_category',p_error_category,'attempt',attempts));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.release_case_processing_job(bigint,bigint,uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.release_case_processing_job(bigint,bigint,uuid,varchar) TO grp_app;

CREATE FUNCTION grp_api.set_staff_public_contact(p_actor bigint,p_target_user_id bigint,p_visible boolean,p_correlation uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_target_user_id IS NULL OR p_visible IS NULL OR p_correlation IS NULL OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a WHERE a.permission_code='STAFF_PROVISION') OR
     NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp JOIN grp.users u ON u.user_id=sp.user_id
       JOIN grp.user_contacts c ON c.user_id=u.user_id AND c.channel='EMAIL'
       WHERE sp.user_id=p_target_user_id AND sp.employment_status='ACTIVE'
         AND u.account_state='ACTIVE' AND u.is_active IS TRUE
         AND c.verified_at IS NOT NULL AND c.retired_at IS NULL) THEN
    RAISE EXCEPTION 'public staff contact update is not permitted' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  UPDATE grp.staff_profiles SET public_email_visible=p_visible WHERE user_id=p_target_user_id AND employment_status='ACTIVE';
  IF NOT FOUND THEN RAISE EXCEPTION 'active staff profile is unavailable' USING ERRCODE='42501'; END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'STAFF_PUBLIC_CONTACT_CHANGED','STAFF',p_target_user_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('public_email_visible',p_visible));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.set_staff_public_contact(bigint,bigint,boolean,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.set_staff_public_contact(bigint,bigint,boolean,uuid) TO grp_app;

CREATE FUNCTION grp_api.set_staff_availability(p_actor bigint,p_status varchar,p_correlation uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_status NOT IN ('AVAILABLE','UNAVAILABLE') OR p_correlation IS NULL OR
     NULLIF(current_setting('grp.actor_user_id',true),'')::bigint IS DISTINCT FROM p_actor OR
     NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.permission_code IN ('OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD')) THEN
    RAISE EXCEPTION 'staff availability update is not permitted' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  UPDATE grp.staff_profiles SET availability_status=p_status
   WHERE user_id=p_actor AND employment_status='ACTIVE';
  IF NOT FOUND THEN RAISE EXCEPTION 'active staff profile is unavailable' USING ERRCODE='42501'; END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'STAFF_AVAILABILITY_CHANGED','STAFF',p_actor::text,p_correlation,'SUCCESS',
      jsonb_build_object('availability_status',p_status));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.set_staff_availability(bigint,varchar,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.set_staff_availability(bigint,varchar,uuid) TO grp_app;
