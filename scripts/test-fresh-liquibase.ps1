param([string]$ExistingDatabase)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
$dbName = if ($ExistingDatabase) { $ExistingDatabase } else { 'grp_seed_test_' + [guid]::NewGuid().ToString('N').Substring(0, 12) }
$created = $false
$verified = $false
$seedAlreadyApplied = $false
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  python scripts/verify-seed.py
  if ($LASTEXITCODE -ne 0) { throw 'Consolidated seed verification failed.' }
  if ($ExistingDatabase) {
    if ($dbName -notmatch '^grp_seed_test_[0-9a-f]{12}$') { throw 'Existing database option accepts only the verified disposable test name.' }
    $existing = docker compose exec -T postgres psql -U grp_admin -d postgres -Atc "SELECT count(*) FROM pg_database WHERE datname='$dbName'"
    if ($LASTEXITCODE -ne 0 -or $existing.Trim() -ne '1') { throw 'The requested disposable test database does not exist.' }
    $preState = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM liquibase.databasechangelog) || ',' || (SELECT count(*) FROM grp.users) || ',' || (SELECT count(*) FROM grp.local_seed_runs)"
    $preFields = $preState.Trim().Split(',')
    if ($LASTEXITCODE -ne 0 -or $preFields.Count -ne 4 -or [int]$preFields[0] -lt 54 -or $preFields[1] -ne '36') { throw 'Existing disposable database is not a full fresh migration.' }
    if ([int]$preFields[2] -ge 352 -and $preFields[3] -eq '1') { $seedAlreadyApplied = $true }
    elseif ($preFields[2] -ne '0' -or $preFields[3] -ne '0') { throw 'Existing disposable database has an incomplete seed state.' }
    $created = $true
  } else {
    docker compose exec -T postgres createdb -U grp_admin $dbName
    if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable fresh-initialization database.' }
    $created = $true
    docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $dbName TO grp_app; GRANT CREATE ON DATABASE $dbName TO grp_migration; GRANT USAGE ON SCHEMA grp TO grp_app;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the disposable fresh database.' }
  }
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  if (-not $ExistingDatabase) {
    docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
    if ($LASTEXITCODE -ne 0) { throw 'Fresh Liquibase initialization failed.' }
  }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Fresh Liquibase validation failed.' }
  if (-not $seedAlreadyApplied) {
  $seedConflictUserId = python -c "import re; from pathlib import Path; text=Path('seed/seed.sql').read_text(encoding='utf-8'); match=re.search(r'^COPY stg_users \(.*?\) FROM STDIN;\r?\n(\d+)\t',text,re.M); print(match.group(1) if match else '')"
  if ($LASTEXITCODE -ne 0 -or $seedConflictUserId.Trim() -notmatch '^\d+$') { throw 'Could not derive a seed conflict fixture.' }
  $conflictSql = "BEGIN; SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000017',true); INSERT INTO grp.users(user_id,first_name,last_name,user_type) OVERRIDING SYSTEM VALUE VALUES ($($seedConflictUserId.Trim()),'Conflict','Probe','1'); COMMIT;"
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c $conflictSql
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the disposable seed conflict probe.' }
  $diagnosticTag = [guid]::NewGuid().ToString('N')
  $diagnosticPath = Join-Path (Get-Location).Path (Join-Path '.tmp' ("seed-conflict-$diagnosticTag.stderr"))
  $outputPath = Join-Path (Get-Location).Path (Join-Path '.tmp' ("seed-conflict-$diagnosticTag.stdout"))
  $conflictProcess = Start-Process -FilePath (Get-Command python).Source -ArgumentList @('scripts/apply-consolidated-seed.py','--database',$dbName) -NoNewWindow -Wait -PassThru -RedirectStandardError $diagnosticPath -RedirectStandardOutput $outputPath
  $conflictExit = $conflictProcess.ExitCode
  $conflictResult = if (Test-Path -LiteralPath $diagnosticPath) { Get-Content -LiteralPath $diagnosticPath -Raw } else { '' }
  Remove-Item -LiteralPath $diagnosticPath,$outputPath -Force -ErrorAction SilentlyContinue
  if ($conflictExit -eq 0) { throw 'Seed conflict detection did not reject the synthetic mismatch safely.' }
  if (($conflictResult -join ' ') -notmatch 'existing_record_conflict_users') { throw 'Seed conflict diagnostics did not identify the conflicting user table.' }
  $rolledBack = docker compose exec -T postgres psql -U grp_admin -d $dbName -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.users) || ',' || (SELECT count(*) FROM grp.emp_dept_map) || ',' || (SELECT count(*) FROM grp.tickets) || ',' || (SELECT count(*) FROM grp.local_seed_runs)"
  if ($LASTEXITCODE -ne 0 -or $rolledBack.Trim() -ne '1,0,0,0') { throw 'Rejected seed conflict left partial data behind.' }
  $deleteConflict = "BEGIN; SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000018',true); DELETE FROM grp.users WHERE user_id=$($seedConflictUserId.Trim()); COMMIT;"
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c $deleteConflict
  if ($LASTEXITCODE -ne 0) { throw 'Could not remove the disposable seed conflict probe.' }
  }
  python scripts/apply-consolidated-seed.py --database $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Fresh consolidated seed application failed.' }
  $state = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM liquibase.databasechangelog)"
  $stateFields = $state.Trim().Split(',')
  if ($LASTEXITCODE -ne 0 -or $stateFields.Count -ne 2 -or [int]$stateFields[0] -lt 54 -or $stateFields[1] -ne '36') { throw "Fresh database verification failed: $state" }
  $reference = docker compose exec -T postgres psql -U grp_admin -d $dbName -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.countries) || ',' || (SELECT count(*) FROM grp.departments) || ',' || (SELECT count(*) FROM grp.emp_roles) || ',' || (SELECT count(*) FROM grp.issue_categories) || ',' || (SELECT count(*) FROM grp.org_units) || ',' || (SELECT count(*) FROM grp.sys_user_roles) || ',' || (SELECT count(*) FROM grp.user_type) || ',' || (SELECT count(*) FROM grp.geo_areas WHERE source_org_unit_id IS NOT NULL) || ',' || (SELECT count(*) FROM grp.geo_areas WHERE source_org_unit_id IS NOT NULL AND btrim(name_en)='')"
  if ($LASTEXITCODE -ne 0 -or $reference.Trim() -ne '2,7,17,19,118133,5,4,118133,148') { throw 'Reference dataset counts or blank-name preservation failed.' }
  $geography = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM grp.org_units WHERE org_type='STATE') || ',' || (SELECT count(*) FROM grp.org_units WHERE org_type='DISTRICT') || ',' || (SELECT count(*) FROM grp.org_units WHERE org_type='SUB_DISTRICT') || ',' || (SELECT count(*) FROM grp.org_units WHERE org_type='LOCAL_BODY') || ',' || (SELECT count(*) FROM grp.org_units WHERE org_type='VILLAGE') || ',' || (SELECT count(*) FROM grp.countries WHERE country_code='IND' AND is_active AND is_service_country) || ',' || (SELECT count(*) FROM grp.countries WHERE country_name='United States' AND is_active AND NOT is_service_country)"
  if ($LASTEXITCODE -ne 0 -or $geography.Trim() -ne '1,28,682,13476,103946,1,1') { throw 'Geographic record counts or service-country flags changed.' }
  $seedCounts = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM grp.users WHERE phone IS NOT NULL AND email IS NOT NULL AND password_hash IS NOT NULL AND account_state='PENDING' AND NOT is_active AND NOT is_verified) || ',' || (SELECT count(*) FROM grp.users WHERE user_type='2' AND nullif(btrim(state),'') IS NOT NULL AND nullif(btrim(district),'') IS NOT NULL AND nullif(btrim(sub_district),'') IS NOT NULL AND nullif(btrim(local_body),'') IS NOT NULL AND nullif(btrim(city),'') IS NOT NULL) || ',' || (SELECT count(*) FROM grp.users u WHERE NOT EXISTS (SELECT 1 FROM grp.user_addresses a WHERE a.user_id=u.user_id AND a.valid_to IS NULL)) || ',' || (SELECT count(*) FROM grp.emp_dept_map) || ',' || (SELECT count(*) FROM grp.emp_roles_map) || ',' || (SELECT count(*) FROM grp.ai_requests) || ',' || (SELECT count(*) FROM grp.ai_extractions) || ',' || (SELECT count(*) FROM grp.tickets) || ',' || (SELECT count(*) FROM grp.ticket_assignments) || ',' || (SELECT count(*) FROM grp.ticket_status_history) || ',' || (SELECT count(*) FROM grp.staff_profiles WHERE employee_number IS NULL AND employment_status='PENDING') || ',' || (SELECT count(*) FROM grp.staff_department_memberships) || ',' || (SELECT count(*) FROM grp.staff_jurisdictions WHERE ends_at IS NULL) || ',' || (SELECT count(*) FROM grp.department_jurisdictions WHERE ends_at IS NULL) || ',' || (SELECT count(*) FROM grp.local_seed_runs WHERE seed_version='grp-dev-seed-v2') || ',' || (SELECT count(*) FROM grp.legacy_source_user_map WHERE source_system='neon-dev-legacy') || ',' || (SELECT count(*) FROM grp.user_addresses) || ',' || (SELECT count(*) FROM grp.user_contacts) || ',' || (SELECT count(*) FROM grp.user_application_role_grants WHERE revoked_at IS NULL) || ',' || (SELECT count(*) FROM grp.system_role_grants WHERE revoked_at IS NULL)"
  if ($LASTEXITCODE -ne 0 -or $seedCounts.Trim() -ne '352,126,181,126,126,10,5,5,5,5,126,126,0,0,1,352,171,0,0,0') { throw 'Consolidated seed row counts, account restrictions, or relationships are invalid.' }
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
INSERT INTO grp.users(first_name,last_name,user_type) VALUES ('Synthetic','Citizen','1');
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
     has_table_privilege('grp_app','grp.legacy_source_user_map','SELECT') OR
     has_table_privilege('grp_app','grp.legacy_source_user_map','INSERT') OR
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
  IF (SELECT count(*) FROM grp.application_roles) <> 4 OR
     (SELECT count(*) FROM grp.application_role_permissions) <> 10 THEN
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
  PERFORM set_config('grp.actor_user_id',citizen::text,true);
  IF NOT EXISTS (SELECT 1 FROM grp_api.current_application_access() WHERE role_code='CITIZEN'
       AND permission_code='CITIZEN_DASHBOARD') OR
     (SELECT count(*) FROM grp.user_application_role_grants g JOIN grp.application_roles r ON r.role_id=g.role_id
       WHERE g.user_id=citizen AND g.revoked_at IS NULL AND r.role_code='CITIZEN')<>1 THEN
    RAISE EXCEPTION 'verified active citizen did not receive explicit citizen access';
  END IF;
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
