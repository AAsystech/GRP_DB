-- Compare every supplied field before inserting. A conflicting existing row aborts
-- the entire changeset; no reference row is updated or deleted.
DO $block$
BEGIN
  IF (SELECT count(*) FROM pg_temp.seed_countries) <> 2 OR
     (SELECT count(*) FROM pg_temp.seed_departments) <> 7 OR
     (SELECT count(*) FROM pg_temp.seed_emp_roles) <> 17 OR
     (SELECT count(*) FROM pg_temp.seed_issue_categories) <> 19 OR
     (SELECT count(*) FROM pg_temp.seed_org_units) <> 118133 OR
     (SELECT count(*) FROM pg_temp.seed_sys_user_roles) <> 5 OR
     (SELECT count(*) FROM pg_temp.seed_user_type) <> 4 THEN
    RAISE EXCEPTION 'Unexpected reference dataset counts';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_temp.seed_countries s JOIN grp.countries t ON t.country_id=s.country_id::bigint
      WHERE ROW(t.country_code,t.country_name,t.phone_code,t.currency_code,t.is_service_country,t.is_active,t.created_at)
       IS DISTINCT FROM ROW(s.country_code,s.country_name,s.phone_code,s.currency_code,s.is_service_country::boolean,s.is_active::boolean,s.created_at::timestamp))
    OR EXISTS (SELECT 1 FROM pg_temp.seed_departments s JOIN grp.departments t ON t.department_id=s.department_id::bigint
      WHERE ROW(t.dept_code,t.dept_name,t.is_active) IS DISTINCT FROM ROW(s.dept_code,s.dept_name,s.is_active::boolean))
    OR EXISTS (SELECT 1 FROM pg_temp.seed_emp_roles s JOIN grp.emp_roles t ON t.role_id=s.role_id::bigint
      WHERE t.role_name IS DISTINCT FROM s.role_name)
    OR EXISTS (SELECT 1 FROM pg_temp.seed_issue_categories s JOIN grp.issue_categories t ON t.category_id=s.category_id::bigint
      WHERE ROW(t.dept_id,t.category_name,t.subcategory_name,t.is_active)
       IS DISTINCT FROM ROW(NULLIF(s.dept_id,'')::bigint,s.category_name,s.subcategory_name,s.is_active::boolean))
    OR EXISTS (SELECT 1 FROM pg_temp.seed_org_units s JOIN grp.org_units t ON t.org_unit_id=s.org_unit_id::bigint
      WHERE ROW(t.org_type,coalesce(t.org_name,''),t.org_code,t.parent_org_unit_id,t.latitude,t.longitude,t.is_active,t.created_at)
       IS DISTINCT FROM ROW(s.org_type,coalesce(s.org_name,''),s.org_code,NULLIF(s.parent_org_unit_id,'')::bigint,
         NULLIF(s.latitude,'')::numeric,NULLIF(s.longitude,'')::numeric,s.is_active::boolean,s.created_at::timestamp))
    OR EXISTS (SELECT 1 FROM pg_temp.seed_sys_user_roles s JOIN grp.sys_user_roles t ON t.id=s.id::integer
      WHERE t.role IS DISTINCT FROM s.role)
    OR EXISTS (SELECT 1 FROM pg_temp.seed_user_type s JOIN grp.user_type t ON t.user_type_id=s.user_type_id
      WHERE t.user_type IS DISTINCT FROM s.user_type) THEN
    RAISE EXCEPTION 'Existing reference data conflicts with approved seed';
  END IF;
END;
$block$;

INSERT INTO grp.countries(country_id,country_code,country_name,phone_code,currency_code,is_service_country,is_active,created_at)
OVERRIDING SYSTEM VALUE SELECT s.country_id::bigint,s.country_code,s.country_name,s.phone_code,s.currency_code,s.is_service_country::boolean,s.is_active::boolean,s.created_at::timestamp
FROM pg_temp.seed_countries s WHERE NOT EXISTS (SELECT 1 FROM grp.countries t WHERE t.country_id=s.country_id::bigint);
INSERT INTO grp.departments(department_id,dept_code,dept_name,is_active)
SELECT s.department_id::bigint,s.dept_code,s.dept_name,s.is_active::boolean FROM pg_temp.seed_departments s
WHERE NOT EXISTS (SELECT 1 FROM grp.departments t WHERE t.department_id=s.department_id::bigint);
INSERT INTO grp.emp_roles(role_id,role_name)
SELECT s.role_id::bigint,s.role_name FROM pg_temp.seed_emp_roles s WHERE NOT EXISTS (SELECT 1 FROM grp.emp_roles t WHERE t.role_id=s.role_id::bigint);
INSERT INTO grp.issue_categories(category_id,dept_id,category_name,subcategory_name,is_active)
SELECT s.category_id::bigint,NULLIF(s.dept_id,'')::bigint,s.category_name,s.subcategory_name,s.is_active::boolean FROM pg_temp.seed_issue_categories s
WHERE NOT EXISTS (SELECT 1 FROM grp.issue_categories t WHERE t.category_id=s.category_id::bigint);
INSERT INTO grp.org_units(org_unit_id,org_type,org_name,org_code,parent_org_unit_id,latitude,longitude,is_active,created_at)
SELECT s.org_unit_id::bigint,s.org_type,coalesce(s.org_name,''),s.org_code,NULLIF(s.parent_org_unit_id,'')::bigint,
  NULLIF(s.latitude,'')::numeric,NULLIF(s.longitude,'')::numeric,s.is_active::boolean,s.created_at::timestamp
FROM pg_temp.seed_org_units s WHERE NOT EXISTS (SELECT 1 FROM grp.org_units t WHERE t.org_unit_id=s.org_unit_id::bigint)
ORDER BY s.org_unit_id::bigint;
INSERT INTO grp.sys_user_roles(id,role) OVERRIDING SYSTEM VALUE
SELECT s.id::integer,s.role FROM pg_temp.seed_sys_user_roles s WHERE NOT EXISTS (SELECT 1 FROM grp.sys_user_roles t WHERE t.id=s.id::integer);
INSERT INTO grp.user_type(user_type_id,user_type)
SELECT s.user_type_id,s.user_type FROM pg_temp.seed_user_type s WHERE NOT EXISTS (SELECT 1 FROM grp.user_type t WHERE t.user_type_id=s.user_type_id);

SELECT setval('grp.countries_country_id_seq',GREATEST((SELECT max(country_id) FROM grp.countries),(SELECT last_value FROM grp.countries_country_id_seq)),true);
SELECT setval('grp.departments_department_id_seq',GREATEST((SELECT max(department_id) FROM grp.departments),(SELECT last_value FROM grp.departments_department_id_seq)),true);
SELECT setval('grp.roles_role_id_seq',GREATEST((SELECT max(role_id) FROM grp.emp_roles),(SELECT last_value FROM grp.roles_role_id_seq)),true);
SELECT setval('grp.issue_categories_category_id_seq',GREATEST((SELECT max(category_id) FROM grp.issue_categories),(SELECT last_value FROM grp.issue_categories_category_id_seq)),true);
SELECT setval('grp.org_units_org_unit_id_seq',GREATEST((SELECT max(org_unit_id) FROM grp.org_units),(SELECT last_value FROM grp.org_units_org_unit_id_seq)),true);
SELECT setval('grp.sys_user_roles_id_seq',GREATEST((SELECT max(id) FROM grp.sys_user_roles),(SELECT last_value FROM grp.sys_user_roles_id_seq)),true);
