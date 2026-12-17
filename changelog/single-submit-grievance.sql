-- GRP-022: one-submit text/voice intake, geography provenance, and private audio.
-- All changes are additive or replace functions through a new immutable changeset.

ALTER TABLE grp.grievance_submissions
  DROP CONSTRAINT grievance_location_source_check,
  DROP CONSTRAINT grievance_location_confirmation_check,
  ADD CONSTRAINT grievance_location_source_check CHECK (
    location_source IS NULL OR location_source IN
      ('AI_EXTRACTED','REGISTERED_ADDRESS_DEFAULT','STAFF_CORRECTED','UNRESOLVED',
       'CITIZEN_TEXT_CONFIRMATION','CITIZEN_SELECTED','GPS_CONFIRMATION')
  ),
  ADD CONSTRAINT grievance_location_confirmation_check CHECK (
    (incident_area_id IS NULL AND location_source IN ('UNRESOLVED','CITIZEN_TEXT_CONFIRMATION')) OR
    (incident_area_id IS NOT NULL AND location_source IN
      ('AI_EXTRACTED','REGISTERED_ADDRESS_DEFAULT','STAFF_CORRECTED',
       'CITIZEN_TEXT_CONFIRMATION','CITIZEN_SELECTED','GPS_CONFIRMATION')) OR
    (incident_area_id IS NULL AND location_source IS NULL)
  );

ALTER TABLE grp.grievance_ai_assessments
  ADD COLUMN ai_generated_summary text CHECK (ai_generated_summary IS NULL OR length(ai_generated_summary)<=2000),
  ADD COLUMN recommended_designation_id bigint REFERENCES grp.emp_roles(role_id);

ALTER TABLE grp.grievance_routing_state DROP CONSTRAINT grievance_routing_state_reason_code_check;
ALTER TABLE grp.grievance_routing_state ADD CONSTRAINT grievance_routing_state_reason_code_check
  CHECK (reason_code IN ('LOCATION_UNRESOLVED','PENDING_AI_PROCESSING','NO_ELIGIBLE_OFFICER',
    'POLICY_REVIEW_REQUIRED','ASSIGNED','AI_CONSENT_NOT_PROVIDED','NO_CONFIGURED_INTAKE',
    'NO_CONFIGURED_DEPARTMENT_INTAKE','JURISDICTION_UNAVAILABLE','PROVIDER_UNAVAILABLE'));

CREATE TABLE grp.grievance_voice_inputs (
  ticket_id bigint PRIMARY KEY REFERENCES grp.grievance_submissions(ticket_id),
  audio_format varchar(8) NOT NULL CHECK (audio_format IN ('webm','m4a','mp4','wav','mp3')),
  content_type varchar(40) NOT NULL CHECK (content_type IN ('audio/webm','audio/mp4','audio/wav','audio/mpeg')),
  content_bytes bytea NOT NULL CHECK (octet_length(content_bytes) BETWEEN 1 AND 10000000),
  content_sha256 bytea NOT NULL CHECK (octet_length(content_sha256)=32),
  transcript_text text CHECK (transcript_text IS NULL OR length(transcript_text) BETWEEN 1 AND 10000),
  transcript_model varchar(200),
  created_at timestamptz NOT NULL DEFAULT now(),
  transcribed_at timestamptz,
  CHECK ((transcript_text IS NULL AND transcript_model IS NULL AND transcribed_at IS NULL) OR
         (transcript_text IS NOT NULL AND transcript_model IS NOT NULL AND transcribed_at IS NOT NULL))
);
REVOKE ALL ON grp.grievance_voice_inputs FROM PUBLIC,grp_app;

CREATE FUNCTION grp_api.store_citizen_voice_input(p_actor bigint,p_correlation uuid,p_ticket_id bigint,
  p_audio_format varchar,p_content_type varchar,p_content bytea,p_sha256 bytea)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE submission grp.grievance_submissions%ROWTYPE;
BEGIN
  SELECT * INTO submission FROM grp.grievance_submissions s
   WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor FOR UPDATE;
  IF NOT FOUND OR submission.input_mode<>'VOICE' OR p_actor IS NULL OR p_correlation IS NULL
     OR p_content IS NULL OR octet_length(p_content) NOT BETWEEN 1 AND 10000000
     OR octet_length(p_sha256)<>32 OR p_audio_format NOT IN ('webm','m4a','mp4','wav','mp3')
     OR p_content_type NOT IN ('audio/webm','audio/mp4','audio/wav','audio/mpeg') THEN
    RAISE EXCEPTION 'invalid grievance voice input' USING ERRCODE='22023';
  END IF;
  IF NOT ((p_audio_format='webm' AND p_content_type='audio/webm') OR
          (p_audio_format IN ('m4a','mp4') AND p_content_type='audio/mp4') OR
          (p_audio_format='wav' AND p_content_type='audio/wav') OR
          (p_audio_format='mp3' AND p_content_type='audio/mpeg')) THEN
    RAISE EXCEPTION 'voice input format mismatch' USING ERRCODE='22023';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  INSERT INTO grp.grievance_voice_inputs(ticket_id,audio_format,content_type,content_bytes,content_sha256)
    VALUES(p_ticket_id,p_audio_format,p_content_type,p_content,p_sha256);
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_VOICE_INPUT_STORED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('format',p_audio_format,'size_bytes',octet_length(p_content)));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.store_citizen_voice_input(bigint,uuid,bigint,varchar,varchar,bytea,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.store_citizen_voice_input(bigint,uuid,bigint,varchar,varchar,bytea,bytea) TO grp_app;

CREATE FUNCTION grp_api.get_worker_grievance_input(p_actor bigint,p_ticket_id bigint,p_lease_id uuid)
RETURNS TABLE(input_mode varchar,narrative text,audio_format varchar,content_type varchar,content_bytes bytea,
  transcript_text text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_lease_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM grp.grievance_workflow_outbox o JOIN grp.grievance_submissions s ON s.ticket_id=o.ticket_id
     WHERE o.ticket_id=p_ticket_id AND o.workflow='CASE_PROCESSING' AND o.state='RUNNING'
       AND o.lease_id=p_lease_id AND o.lease_until>now() AND s.citizen_user_id=p_actor
       AND s.external_ai_consent IS TRUE) THEN
    RAISE EXCEPTION 'worker grievance input unavailable' USING ERRCODE='42501';
  END IF;
  RETURN QUERY
    SELECT s.input_mode,t.description,v.audio_format,v.content_type,
           CASE WHEN v.transcript_text IS NULL THEN v.content_bytes ELSE NULL END,v.transcript_text
      FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
      LEFT JOIN grp.grievance_voice_inputs v ON v.ticket_id=s.ticket_id
     WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.get_worker_grievance_input(bigint,bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.get_worker_grievance_input(bigint,bigint,uuid) TO grp_app;

CREATE FUNCTION grp_api.store_worker_transcript(p_actor bigint,p_ticket_id bigint,p_lease_id uuid,
  p_correlation uuid,p_model varchar,p_transcript text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE current_text text;
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_lease_id IS NULL OR p_correlation IS NULL
     OR p_model IS NULL OR length(p_model)>200 OR p_transcript IS NULL
     OR length(btrim(p_transcript)) NOT BETWEEN 1 AND 10000 OR NOT EXISTS (
       SELECT 1 FROM grp.grievance_workflow_outbox o JOIN grp.grievance_submissions s ON s.ticket_id=o.ticket_id
        WHERE o.ticket_id=p_ticket_id AND o.state='RUNNING' AND o.lease_id=p_lease_id
          AND o.lease_until>now() AND s.citizen_user_id=p_actor AND s.input_mode='VOICE'
          AND s.external_ai_consent IS TRUE) THEN
    RAISE EXCEPTION 'worker transcript unavailable' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  SELECT transcript_text INTO current_text FROM grp.grievance_voice_inputs WHERE ticket_id=p_ticket_id FOR UPDATE;
  IF current_text IS NULL THEN
    UPDATE grp.grievance_voice_inputs SET transcript_text=btrim(p_transcript),transcript_model=p_model,
      transcribed_at=now() WHERE ticket_id=p_ticket_id;
    UPDATE grp.tickets SET description=btrim(p_transcript),updated_at=now()
      WHERE ticket_id=p_ticket_id AND created_by_user_id=p_actor AND current_status='OPEN';
    current_text := btrim(p_transcript);
    INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
      VALUES(p_actor,'GRIEVANCE_VOICE_TRANSCRIBED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
        jsonb_build_object('model',p_model,'transcript_length',length(current_text)));
  END IF;
  RETURN current_text;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.store_worker_transcript(bigint,bigint,uuid,uuid,varchar,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.store_worker_transcript(bigint,bigint,uuid,uuid,varchar,text) TO grp_app;

CREATE FUNCTION grp_api.get_my_registered_routing_area(p_actor bigint,p_language varchar)
RETURNS TABLE(area_id bigint,area_kind varchar,label text,country_id bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT g.area_id,g.area_kind,
    COALESCE(NULLIF(btrim(CASE WHEN p_language='te' THEN g.name_te ELSE g.name_en END),''),
             NULLIF(btrim(g.name_en),''),NULLIF(btrim(g.name_te),'')),g.country_id
    FROM grp.user_addresses a JOIN grp.users u ON u.user_id=a.user_id
    JOIN grp.geo_areas g ON g.area_id=a.city_area_id AND g.country_id=a.country_id AND g.is_active IS TRUE
    JOIN grp.countries c ON c.country_id=a.country_id AND c.is_active IS TRUE AND c.is_service_country IS TRUE
   WHERE a.user_id=p_actor AND a.valid_to IS NULL AND u.user_type='1'
     AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND NOT EXISTS (SELECT 1 FROM grp.staff_profiles sp WHERE sp.user_id=u.user_id)
     AND NULLIF(btrim(COALESCE(g.name_en,'')||COALESCE(g.name_te,'')),'') IS NOT NULL
$function$;
REVOKE ALL ON FUNCTION grp_api.get_my_registered_routing_area(bigint,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.get_my_registered_routing_area(bigint,varchar) TO grp_app;

CREATE FUNCTION grp_api.persist_case_routing_location(p_actor bigint,p_ticket_id bigint,p_lease_id uuid,
  p_correlation uuid,p_area_id bigint,p_source varchar)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE citizen_country bigint;
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_lease_id IS NULL OR p_correlation IS NULL
     OR p_area_id IS NULL OR p_source IS NULL OR
     p_source NOT IN ('AI_EXTRACTED','REGISTERED_ADDRESS_DEFAULT') THEN
    RAISE EXCEPTION 'invalid routing location' USING ERRCODE='22023';
  END IF;
  SELECT a.country_id INTO citizen_country FROM grp.user_addresses a
   WHERE a.user_id=p_actor AND a.valid_to IS NULL;
  IF citizen_country IS NULL OR NOT EXISTS (
      SELECT 1 FROM grp.geo_areas g JOIN grp.countries c ON c.country_id=g.country_id
       WHERE g.area_id=p_area_id AND g.country_id=citizen_country AND g.is_active IS TRUE
         AND c.is_active IS TRUE AND c.is_service_country IS TRUE) OR
     (p_source='REGISTERED_ADDRESS_DEFAULT' AND NOT EXISTS (
      SELECT 1 FROM grp.user_addresses a WHERE a.user_id=p_actor AND a.valid_to IS NULL AND a.city_area_id=p_area_id)) OR
     NOT EXISTS (SELECT 1 FROM grp.grievance_submissions s JOIN grp.grievance_workflow_outbox o ON o.ticket_id=s.ticket_id
       JOIN grp.tickets t ON t.ticket_id=s.ticket_id WHERE s.citizen_user_id=p_actor AND s.ticket_id=p_ticket_id
         AND s.incident_area_id IS NULL AND t.current_status='OPEN' AND o.workflow='CASE_PROCESSING'
         AND o.state='RUNNING' AND o.lease_id=p_lease_id AND o.lease_until>now()
         AND (p_source<>'AI_EXTRACTED' OR s.external_ai_consent IS TRUE)) THEN
    RAISE EXCEPTION 'routing location is not authorized' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  UPDATE grp.grievance_submissions SET incident_area_id=p_area_id,location_source=p_source,
      location_confirmed_at=NULL WHERE ticket_id=p_ticket_id AND citizen_user_id=p_actor AND incident_area_id IS NULL;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE grp.grievance_routing_state SET state='PENDING_ROUTING',reason_code='PENDING_AI_PROCESSING',
      updated_at=now(),version=version+1 WHERE ticket_id=p_ticket_id AND state='PENDING_LOCATION';
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_ROUTING_LOCATION_RESOLVED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('area_id',p_area_id,'source',p_source));
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.persist_case_routing_location(bigint,bigint,uuid,uuid,bigint,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.persist_case_routing_location(bigint,bigint,uuid,uuid,bigint,varchar) TO grp_app;

CREATE OR REPLACE FUNCTION grp_api.claim_case_processing_job(p_actor bigint,p_ticket_id bigint,p_lease_id uuid)
RETURNS TABLE(job_id bigint,ticket_id bigint,title varchar,narrative text,language_code varchar,
  category_id bigint,incident_area_id bigint,summary text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_lease_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM grp.grievance_submissions s WHERE s.citizen_user_id=p_actor AND s.ticket_id=p_ticket_id) THEN
    RAISE EXCEPTION 'case processing access denied' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  PERFORM set_config('grp.correlation_id',p_lease_id::text,true);
  RETURN QUERY
    WITH claimed AS (
      UPDATE grp.grievance_workflow_outbox o SET state='RUNNING',attempt_count=o.attempt_count+1,
        lease_id=p_lease_id,lease_until=now()+interval '15 minutes',last_error_category=NULL
       WHERE o.ticket_id=p_ticket_id AND o.workflow='CASE_PROCESSING' AND o.available_at<=now()
         AND o.attempt_count<5
         AND EXISTS (SELECT 1 FROM grp.grievance_submissions s WHERE s.ticket_id=o.ticket_id
           AND s.citizen_user_id=p_actor AND s.external_ai_consent IS TRUE)
         AND NOT EXISTS (SELECT 1 FROM grp.grievance_ai_assessments a
           WHERE a.ticket_id=o.ticket_id AND a.workflow='CASE_PROCESSING')
         AND (o.state IN ('PENDING','RETRY') OR o.state='RUNNING' AND o.lease_until<now())
         AND EXISTS (SELECT 1 FROM grp.grievance_routing_state r WHERE r.ticket_id=o.ticket_id
           AND r.state IN ('PENDING_LOCATION','PENDING_ROUTING','REVIEW_REQUIRED'))
       RETURNING o.job_id,o.ticket_id
    )
    SELECT q.job_id,t.ticket_id,t.title,t.description,s.language_code,t.category_id,s.incident_area_id,
      COALESCE(assessment.ai_generated_summary,assessment.citizen_confirmed_summary)
      FROM claimed q JOIN grp.tickets t ON t.ticket_id=q.ticket_id
      JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
    LEFT JOIN LATERAL (SELECT a.ai_generated_summary,a.citizen_confirmed_summary FROM grp.grievance_ai_assessments a
        WHERE a.ticket_id=t.ticket_id AND a.workflow='INTAKE_UNDERSTANDING'
        ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1) assessment ON true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.claim_case_processing_job(bigint,bigint,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.claim_case_processing_job(bigint,bigint,uuid) TO grp_app;

CREATE FUNCTION grp_api.complete_case_intake(p_actor bigint,p_ticket_id bigint,p_lease_id uuid,
  p_correlation uuid,p_model varchar,p_prompt_version varchar,p_title text,p_summary text,
  p_category_id bigint,p_confidence numeric)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
DECLARE existing_summary text;
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_lease_id IS NULL OR p_correlation IS NULL
     OR p_model IS NULL OR length(p_model)>200 OR p_prompt_version IS NULL OR length(p_prompt_version)>80
     OR p_title IS NULL OR length(btrim(p_title)) NOT BETWEEN 1 AND 200 OR p_summary IS NULL
     OR length(btrim(p_summary)) NOT BETWEEN 1 AND 2000 OR p_confidence IS NOT NULL AND p_confidence NOT BETWEEN 0 AND 1
     OR NOT EXISTS (SELECT 1 FROM grp.tickets t JOIN grp.grievance_submissions s ON s.ticket_id=t.ticket_id
       JOIN grp.grievance_workflow_outbox o ON o.ticket_id=t.ticket_id WHERE t.ticket_id=p_ticket_id
         AND s.citizen_user_id=p_actor AND t.current_status='OPEN' AND o.state='RUNNING'
         AND o.lease_id=p_lease_id AND o.lease_until>now()) THEN
    RAISE EXCEPTION 'invalid grievance intake result' USING ERRCODE='22023';
  END IF;
  IF p_category_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM grp.issue_categories ic
      WHERE ic.category_id=p_category_id AND ic.is_active IS TRUE) THEN
    RAISE EXCEPTION 'intake category is invalid' USING ERRCODE='23514';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  SELECT a.ai_generated_summary INTO existing_summary FROM grp.grievance_ai_assessments a
   WHERE a.ticket_id=p_ticket_id AND a.workflow='INTAKE_UNDERSTANDING'
   ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1 FOR UPDATE;
  IF existing_summary IS NOT NULL THEN RETURN false; END IF;
  UPDATE grp.tickets SET title=btrim(p_title),category_id=p_category_id,ai_used=TRUE,updated_at=now()
   WHERE ticket_id=p_ticket_id AND created_by_user_id=p_actor AND current_status='OPEN';
  INSERT INTO grp.grievance_ai_assessments(ticket_id,workflow,model_name,prompt_version,correlation_id,
    language_code,ai_generated_summary,issue_category_id,confidence,requires_human_review,recommendation_state)
   SELECT p_ticket_id,'INTAKE_UNDERSTANDING',p_model,p_prompt_version,p_correlation,s.language_code,
     btrim(p_summary),p_category_id,p_confidence,false,'SUGGESTED'
    FROM grp.grievance_submissions s WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
   VALUES(p_actor,'GRIEVANCE_AI_INTAKE_STORED','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
     jsonb_build_object('model',p_model,'prompt_version',p_prompt_version,
                        'summary_length',length(btrim(p_summary)),'category_recommended',p_category_id IS NOT NULL));
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.complete_case_intake(bigint,bigint,uuid,uuid,varchar,varchar,text,text,bigint,numeric) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.complete_case_intake(bigint,bigint,uuid,uuid,varchar,varchar,text,text,bigint,numeric) TO grp_app;

CREATE FUNCTION grp_api.flag_case_internal_review(p_actor bigint,p_ticket_id bigint,p_correlation uuid,p_reason varchar)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $function$
BEGIN
  IF p_actor IS NULL OR p_ticket_id IS NULL OR p_correlation IS NULL OR
     p_reason NOT IN ('AI_CONSENT_NOT_PROVIDED','PROVIDER_UNAVAILABLE') OR NOT EXISTS (
       SELECT 1 FROM grp.grievance_submissions s JOIN grp.tickets t ON t.ticket_id=s.ticket_id
        WHERE s.ticket_id=p_ticket_id AND s.citizen_user_id=p_actor AND t.current_status='OPEN'
          AND (p_reason<>'AI_CONSENT_NOT_PROVIDED' OR s.external_ai_consent IS FALSE)) THEN
    RAISE EXCEPTION 'internal grievance review unavailable' USING ERRCODE='42501';
  END IF;
  PERFORM set_config('grp.correlation_id',p_correlation::text,true);
  PERFORM set_config('grp.actor_user_id',p_actor::text,true);
  UPDATE grp.grievance_routing_state SET state='REVIEW_REQUIRED',reason_code=p_reason,
      updated_at=now(),version=version+1 WHERE ticket_id=p_ticket_id;
  UPDATE grp.grievance_workflow_outbox SET state='REVIEW_REQUIRED',last_error_category='privacy_gate',
      lease_id=NULL,lease_until=NULL,completed_at=NULL
    WHERE ticket_id=p_ticket_id AND workflow='CASE_PROCESSING' AND state<>'COMPLETE';
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
    VALUES(p_actor,'GRIEVANCE_ROUTED_TO_INTERNAL_REVIEW','GRIEVANCE',p_ticket_id::text,p_correlation,'SUCCESS',
      jsonb_build_object('reason',p_reason));
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.flag_case_internal_review(bigint,bigint,uuid,varchar) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.flag_case_internal_review(bigint,bigint,uuid,varchar) TO grp_app;

CREATE OR REPLACE FUNCTION grp_api.list_citizen_grievances_v2(p_actor bigint,p_language varchar)
RETURNS TABLE(ticket_id bigint,ticket_number varchar,title varchar,current_status varchar,priority varchar,
  created_at timestamp without time zone,description text,language_code varchar,incident_area_id bigint,
  area_label text,summary text,department_name text,officer_name text,officer_designation text,
  officer_public_email text,routing_state varchar,routing_reason varchar,status_history jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT t.ticket_id,t.ticket_number,t.title,t.current_status,t.priority,t.created_at,t.description,
         s.language_code,s.incident_area_id,
         CASE WHEN g.area_id IS NULL THEN
           CASE WHEN p_language='te' THEN 'ఫిర్యాదు ప్రదేశాన్ని పరిశీలిస్తున్నాం' ELSE 'Finding the incident location' END
           ELSE CASE WHEN p_language='te' THEN COALESCE(NULLIF(btrim(g.name_te),''),NULLIF(btrim(g.name_en),''),
             'పేరు లేని ప్రాంతం (ID '||g.area_id::text||')')
             ELSE COALESCE(NULLIF(btrim(g.name_en),''),'Unnamed area (ID '||g.area_id::text||')') END END,
         intake.ai_summary,d.dept_name::text,
         CASE WHEN officer.user_id IS NULL THEN NULL ELSE trim(officer.first_name||' '||officer.last_name) END,
         sp.designation,
         CASE WHEN sp.public_email_visible IS TRUE THEN public_contact.normalized_value ELSE NULL END,
         routing.state,routing.reason_code,COALESCE(history.events,'[]'::jsonb)
    FROM grp.grievance_submissions s
    JOIN grp.tickets t ON t.ticket_id=s.ticket_id
    LEFT JOIN grp.geo_areas g ON g.area_id=s.incident_area_id
    LEFT JOIN grp.grievance_routing_state routing ON routing.ticket_id=t.ticket_id
    LEFT JOIN LATERAL (SELECT COALESCE(a.ai_generated_summary,a.citizen_confirmed_summary) AS ai_summary
      FROM grp.grievance_ai_assessments a WHERE a.ticket_id=t.ticket_id AND a.workflow='INTAKE_UNDERSTANDING'
      ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1) intake ON true
    LEFT JOIN LATERAL (SELECT a.recommended_department_id FROM grp.grievance_ai_assessments a
      WHERE a.ticket_id=t.ticket_id AND a.workflow='CASE_PROCESSING'
      ORDER BY a.created_at DESC,a.assessment_id DESC LIMIT 1) recommendation ON true
    LEFT JOIN LATERAL (SELECT x.assigned_to_user_id,x.assigned_dept_id FROM grp.ticket_assignments x
      WHERE x.ticket_id=t.ticket_id AND x.unassigned_at IS NULL
      ORDER BY x.assigned_at DESC,x.assignment_id DESC LIMIT 1) assignment ON true
    LEFT JOIN grp.departments d ON d.department_id=COALESCE(assignment.assigned_dept_id,recommendation.recommended_department_id)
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
