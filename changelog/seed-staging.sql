-- Temporary staging avoids changing or silently overwriting existing records.
CREATE TEMP TABLE seed_countries(country_id text,country_code text,country_name text,phone_code text,currency_code text,is_service_country text,is_active text,created_at text) ON COMMIT DROP;
CREATE TEMP TABLE seed_departments(department_id text,dept_code text,dept_name text,is_active text) ON COMMIT DROP;
CREATE TEMP TABLE seed_emp_roles(role_id text,role_name text) ON COMMIT DROP;
CREATE TEMP TABLE seed_issue_categories(category_id text,dept_id text,category_name text,subcategory_name text,is_active text) ON COMMIT DROP;
CREATE TEMP TABLE seed_org_units(org_unit_id text,org_type text,org_name text,org_code text,parent_org_unit_id text,latitude text,longitude text,is_active text,created_at text) ON COMMIT DROP;
CREATE TEMP TABLE seed_sys_user_roles(id text,role text) ON COMMIT DROP;
CREATE TEMP TABLE seed_user_type(user_type_id text,user_type text) ON COMMIT DROP;
