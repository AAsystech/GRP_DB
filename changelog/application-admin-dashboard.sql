-- GRP-019: system_user administrators may load the shared shell dashboard
-- without being represented as government staff or assigned a designation.
CREATE OR REPLACE FUNCTION grp_api.current_staff_dashboard()
RETURNS TABLE(first_name varchar,last_name varchar,designation varchar,department_names text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $function$
  SELECT u.first_name,u.last_name,COALESCE(s.designation,'Administrator')::varchar,
    COALESCE(array_agg(DISTINCT d.dept_name) FILTER (WHERE d.dept_name IS NOT NULL),ARRAY[]::text[])
    FROM grp.users u
    LEFT JOIN grp.staff_profiles s ON s.user_id=u.user_id AND s.employment_status='ACTIVE'
    LEFT JOIN grp.staff_department_memberships m ON m.user_id=u.user_id AND m.ends_at IS NULL
    LEFT JOIN grp.departments d ON d.department_id=m.department_id
   WHERE u.user_id=NULLIF(current_setting('grp.actor_user_id',true),'')::bigint
     AND u.account_state='ACTIVE' AND u.is_active IS TRUE
     AND EXISTS (SELECT 1 FROM grp_api.current_application_access() a
       WHERE a.permission_code IN ('ADMIN_DASHBOARD','OFFICER_DASHBOARD','SUPERVISOR_DASHBOARD'))
     AND ((u.user_type='2' AND s.user_id IS NOT NULL) OR
       (u.user_type='3' AND EXISTS (SELECT 1 FROM grp_api.current_application_access() a
          WHERE a.role_code='ADMINISTRATOR')))
   GROUP BY u.user_id,s.designation
$function$;
REVOKE ALL ON FUNCTION grp_api.current_staff_dashboard() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION grp_api.current_staff_dashboard() TO grp_app;

