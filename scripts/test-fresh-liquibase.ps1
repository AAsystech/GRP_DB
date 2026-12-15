$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
$dbName = 'grp_fresh_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
$verified = $false
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable fresh-initialization database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $dbName TO grp_app; GRANT CREATE ON DATABASE $dbName TO grp_migration; GRANT USAGE ON SCHEMA grp TO grp_app;"
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the disposable fresh database.' }
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Fresh Liquibase initialization failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Fresh Liquibase validation failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Repeated fresh Liquibase update failed.' }
  $state = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM liquibase.databasechangelog)"
  if ($LASTEXITCODE -ne 0 -or $state.Trim() -ne '52,25') { throw "Fresh database verification failed: $state" }
  $reference = docker compose exec -T postgres psql -U grp_admin -d $dbName -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.countries) || ',' || (SELECT count(*) FROM grp.departments) || ',' || (SELECT count(*) FROM grp.emp_roles) || ',' || (SELECT count(*) FROM grp.issue_categories) || ',' || (SELECT count(*) FROM grp.org_units) || ',' || (SELECT count(*) FROM grp.sys_user_roles) || ',' || (SELECT count(*) FROM grp.user_type) || ',' || (SELECT count(*) FROM grp.geo_areas WHERE source_org_unit_id IS NOT NULL) || ',' || (SELECT count(*) FROM grp.geo_areas WHERE source_org_unit_id IS NOT NULL AND btrim(name_en)='')"
  if ($LASTEXITCODE -ne 0 -or $reference.Trim() -ne '2,7,17,19,118133,5,4,118133,148') { throw 'Reference dataset counts or blank-name preservation failed.' }
  $config = @{}
  Get-Content '.env' | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { $config[$matches[1]] = $matches[2] } }
  $dbPort = if ($env:POSTGRES_HOST_PORT) { $env:POSTGRES_HOST_PORT } else { $config['POSTGRES_HOST_PORT'] }
  $previousUrl = $env:DATABASE_URL
  $previousTestAdminUrl = $env:GRP_TEST_ADMIN_DATABASE_URL
  $env:DATABASE_URL = "postgresql+psycopg://grp_app:$([uri]::EscapeDataString($config['APP_DB_PASSWORD']))@127.0.0.1:$dbPort/$dbName"
  $env:GRP_TEST_ADMIN_DATABASE_URL = "postgresql+psycopg://$($config['POSTGRES_ADMIN_USER']):$([uri]::EscapeDataString($config['POSTGRES_ADMIN_PASSWORD']))@127.0.0.1:$dbPort/$dbName"
  Push-Location (Join-Path $root '..\GRP_AIENGINE')
  try {
    & .\.venv\Scripts\python.exe ..\GRP_DB\scripts\test-geography-api.py
    if ($LASTEXITCODE -ne 0) { throw 'Database-backed geographic API verification failed.' }
    & .\.venv\Scripts\python.exe ..\GRP_DB\scripts\test-citizen-flow.py
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic citizen identity flow failed.' }
  } finally { Pop-Location; $env:DATABASE_URL = $previousUrl; $env:GRP_TEST_ADMIN_DATABASE_URL = $previousTestAdminUrl }
  $probe = @'
BEGIN;
SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000001',true);
INSERT INTO grp.users(first_name,last_name) VALUES ('Synthetic','Citizen');
INSERT INTO grp.user_contacts(user_id,channel,normalized_value,verified_at)
  SELECT user_id,'SMS','+12025550123',now() FROM grp.users WHERE first_name='Synthetic' AND last_name='Citizen';
DO $$
DECLARE country bigint; root bigint; state bigint; district bigint; subdistrict bigint; localbody bigint; city bigint; village bigint; citizen bigint;
BEGIN
  BEGIN
    INSERT INTO grp.user_contacts(user_id,channel,normalized_value)
      SELECT user_id,'SMS','+12025550123' FROM grp.users WHERE first_name='Synthetic' AND last_name='Citizen';
    RAISE EXCEPTION 'duplicate contact unexpectedly accepted';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM grp.users WHERE first_name='Synthetic' AND last_name='Citizen' AND account_state <> 'PENDING') THEN
    RAISE EXCEPTION 'new synthetic account unexpectedly active';
  END IF;
  IF has_table_privilege('grp_app','grp.user_contacts','UPDATE') OR
     has_table_privilege('grp_app','grp.user_role_grants','INSERT') OR
     has_table_privilege('grp_app','grp_audit.events','SELECT') OR
     has_table_privilege('grp_app','grp.grievance_submissions','SELECT') OR
     has_table_privilege('grp_app','grp.grievance_submissions','INSERT') OR
     has_table_privilege('grp_app','grp.application_roles','SELECT') OR
     has_table_privilege('grp_app','grp.application_role_permissions','SELECT') OR
     has_table_privilege('grp_app','grp.user_application_role_grants','INSERT') OR
     has_table_privilege('grp_app','grp.users','INSERT') OR
     has_column_privilege('grp_app','grp.staff_profiles','designation','SELECT') OR
     NOT has_column_privilege('grp_app','grp.staff_profiles','employment_status','SELECT') OR
     has_column_privilege('grp_app','grp.staff_profiles','employment_status','UPDATE') OR
     has_column_privilege('grp_app','grp.tickets','description','SELECT') OR
     has_table_privilege('grp_app','grp.tickets','INSERT') OR
     NOT has_function_privilege('grp_app','grp_api.create_grievance(bigint,uuid,uuid,bytea,text,text,character varying,bigint,character varying)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.create_grievance_v2(bigint,uuid,uuid,bytea,uuid,text,text,character varying,bigint,character varying,character varying,character varying,text,boolean)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.confirm_grievance_location(bigint,bigint,bigint,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.search_my_incident_locations(bigint,text,character varying)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.intake_reference_candidates(bigint,text,character varying)'::regprocedure,'EXECUTE') OR
     has_table_privilege('grp_app','grp.intake_ai_drafts','SELECT') OR
     has_table_privilege('grp_app','grp.grievance_ai_assessments','INSERT') OR
     has_table_privilege('grp_app','grp.grievance_workflow_outbox','UPDATE') OR
     NOT has_function_privilege('grp_app','grp_api.current_application_access()'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.admin_staff_options()'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.admin_provision_staff(text,text,text,text,text,bigint,bigint,text,bigint[])'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.activate_verified_staff(bigint,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.admin_provision_citizen(text,text,text,text,bigint,bigint,bigint,bigint,bigint,bigint,text,text,text,text)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.activate_provisioned_citizen(bigint,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.set_preferred_language(bigint,character varying,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.current_staff_availability()'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.staff_case_detail(bigint,bigint)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.review_staff_action_plan(bigint,bigint,bigint,character varying,text,jsonb,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.add_staff_comment(bigint,bigint,text,character varying,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.set_staff_availability(bigint,character varying,uuid)'::regprocedure,'EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.start_staff_work(bigint,bigint,uuid)'::regprocedure,'EXECUTE') OR
     has_table_privilege('grp_app','grp.ticket_comments','INSERT') OR
     has_table_privilege('grp_app','grp.ticket_comments','UPDATE') OR
     has_table_privilege('grp_app','grp.ticket_action_plans','UPDATE') OR
     has_table_privilege('grp_app','grp.ticket_assignments','UPDATE') THEN
    RAISE EXCEPTION 'unexpected application privilege';
  END IF;
  IF (SELECT count(*) FROM grp.application_roles) <> 3 OR
     (SELECT count(*) FROM grp.application_role_permissions) <> 5 THEN
    RAISE EXCEPTION 'application roles or permission mappings are incomplete';
  END IF;
  IF (SELECT count(*) FROM grp_audit.events WHERE correlation_id='00000000-0000-4000-8000-000000000001') <> 2 THEN
    RAISE EXCEPTION 'missing transactional audit events';
  END IF;
  PERFORM set_config('grp.correlation_id','',true);
  BEGIN
    UPDATE grp.users SET first_name='Changed' WHERE first_name='Synthetic' AND last_name='Citizen';
    RAISE EXCEPTION 'write without audit context unexpectedly accepted';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM grp.users WHERE first_name='Synthetic' AND last_name='Citizen') THEN
    RAISE EXCEPTION 'failed audit did not roll back business write';
  END IF;
  PERFORM set_config('grp.correlation_id','00000000-0000-4000-8000-000000000001',true);
  BEGIN
    UPDATE grp.users SET account_state='ACTIVE' WHERE first_name='Synthetic' AND last_name='Citizen';
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION 'activation without an address unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  INSERT INTO grp.countries(country_code,country_name,is_service_country) VALUES ('ZZ','Synthetic country',true) RETURNING country_id INTO country;
  INSERT INTO grp.geo_areas(country_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,'COUNTRY','root','Synthetic','test','1') RETURNING area_id INTO root;
  INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,root,'STATE','state','Synthetic','test','1') RETURNING area_id INTO state;
  INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,state,'DISTRICT','district','Synthetic','test','1') RETURNING area_id INTO district;
  INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,district,'SUB_DISTRICT','subdistrict','Synthetic','test','1') RETURNING area_id INTO subdistrict;
  INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,subdistrict,'LOCAL_BODY','local','Synthetic','test','1') RETURNING area_id INTO localbody;
  INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,subdistrict,'CITY','city','Synthetic','test','1') RETURNING area_id INTO city;
  INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version) VALUES (country,localbody,'VILLAGE','village','Synthetic','test','1') RETURNING area_id INTO village;
  BEGIN
    UPDATE grp.geo_areas SET parent_area_id=city WHERE area_id=state;
    RAISE EXCEPTION 'geographic cycle unexpectedly accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  SELECT user_id INTO citizen FROM grp.users WHERE first_name='Synthetic' AND last_name='Citizen';
  BEGIN
    INSERT INTO grp.user_addresses(user_id,country_id,state_area_id,district_area_id,sub_district_area_id,local_body_area_id,city_area_id,address_line1,postal_code)
    VALUES (citizen,country,district,state,subdistrict,localbody,city,'Synthetic','12345');
    RAISE EXCEPTION 'invalid geographic types unexpectedly accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  INSERT INTO grp.user_addresses(user_id,country_id,state_area_id,district_area_id,sub_district_area_id,local_body_area_id,city_area_id,address_line1,postal_code)
  VALUES (citizen,country,state,district,subdistrict,localbody,city,'Synthetic','12345');
  UPDATE grp.user_addresses SET city_area_id=village WHERE user_id=citizen;
  UPDATE grp.users SET account_state='ACTIVE' WHERE user_id=citizen;
  SET CONSTRAINTS ALL IMMEDIATE;
  INSERT INTO grp.auth_sessions(session_id,user_id,token_digest,expires_at)
    SELECT '00000000-0000-4000-8000-000000000002',user_id,decode(repeat('01',32),'hex'),now() + interval '1 hour'
    FROM grp.users WHERE first_name='Synthetic' AND last_name='Citizen';
  UPDATE grp.users SET account_state='DEACTIVATED' WHERE first_name='Synthetic' AND last_name='Citizen';
  IF NOT EXISTS (SELECT 1 FROM grp.auth_sessions WHERE session_id='00000000-0000-4000-8000-000000000002' AND revoked_at IS NOT NULL) THEN
    RAISE EXCEPTION 'deactivation did not revoke session';
  END IF;
END $$;
ROLLBACK;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM grp_audit.events WHERE correlation_id='00000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'audit event survived transaction rollback';
  END IF;
END $$;
BEGIN;
SET LOCAL ROLE grp_app;
SELECT grp_audit.record_auth_failure('00000000-0000-4000-8000-000000000006','INVALID');
DO $$ BEGIN
  BEGIN
    PERFORM grp_audit.record_auth_failure('00000000-0000-4000-8000-000000000006','unexpected');
    RAISE EXCEPTION 'invalid authentication audit reason unexpectedly accepted';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
END $$;
RESET ROLE;
DO $$ BEGIN
  IF (SELECT count(*) FROM grp_audit.events WHERE correlation_id='00000000-0000-4000-8000-000000000006' AND action='AUTH_FAILURE') <> 1 THEN
    RAISE EXCEPTION 'authentication failure audit missing or duplicated';
  END IF;
END $$;
ROLLBACK;
'@
  $probe | docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1
  if ($LASTEXITCODE -ne 0) { throw 'Identity integrity or application privilege probe failed.' }
  Write-Host "Fresh transactional Liquibase initialization verified in disposable database $dbName."
  $verified = $true
} finally {
  $keepFailedDatabase = $created -and -not $verified -and $env:GRP_KEEP_FAILED_FRESH_DB -eq '1'
  if ($created -and -not $keepFailedDatabase) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  elseif ($keepFailedDatabase) { Write-Host "Retained failed disposable database for debugging: $dbName" }
  Pop-Location
}
