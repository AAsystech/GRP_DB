-- GRP-025: PostgreSQL requires exact result types for PL/pgSQL RETURN QUERY.
-- The source designation is varchar; the controlled API exposes it as text.
CREATE OR REPLACE FUNCTION grp_api.case_assignment_candidates(p_actor bigint,p_ticket_id bigint)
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
    SELECT e.user_id,e.department_id,e.role_code,e.designation::text,e.designation_role_id,e.open_count
      FROM eligible e ORDER BY CASE e.role_code WHEN 'OFFICER' THEN 0 ELSE 1 END,e.open_count,e.user_id
      LIMIT 100;
END;
$function$;
REVOKE ALL ON FUNCTION grp_api.case_assignment_candidates(bigint,bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.case_assignment_candidates(bigint,bigint) TO grp_app;
