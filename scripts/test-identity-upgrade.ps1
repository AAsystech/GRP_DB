$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$dbName = 'grp_upgrade_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
try {
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not start local PostgreSQL.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  python scripts/verify-seed.py
  if ($LASTEXITCODE -ne 0) { throw 'Consolidated seed verification failed.' }
  python scripts/materialize-legacy-reference-data.py
  if ($LASTEXITCODE -ne 0) { throw 'Immutable Liquibase reference resources could not be derived from seed.sql.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable upgrade database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $dbName TO grp_app; GRANT CREATE ON DATABASE $dbName TO grp_migration; GRANT USAGE ON SCHEMA grp TO grp_app;"
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare disposable upgrade database.' }
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update-count --count=3
  if ($LASTEXITCODE -ne 0) { throw 'Could not install the GRP-004 baseline.' }
  $seed = @'
INSERT INTO grp.countries(country_id,country_code,country_name,is_service_country) OVERRIDING SYSTEM VALUE VALUES (999,'ZZ','Synthetic country',true);
INSERT INTO grp.users(user_id,email,password_hash,first_name,last_name,address_line1,city,state,postal_code,sub_district,district,local_body,country_id,is_verified)
OVERRIDING SYSTEM VALUE
SELECT 900000,'synthetic@example.invalid','synthetic-hash','Synthetic','Existing','Example','City','State','12345','Subdistrict','District','Local body',country_id,true FROM grp.countries WHERE country_code='ZZ';
INSERT INTO grp.tickets(ticket_number,created_by_user_id,title,description,priority,current_status,source_channel)
SELECT 'FZU-POPULATED-UPGRADE',user_id,'Synthetic legacy grievance','Synthetic grievance content preserved across the upgrade',
       'MEDIUM','OPEN','WEB'
  FROM grp.users WHERE email='synthetic@example.invalid';
'@
  $seed | docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1
  if ($LASTEXITCODE -ne 0) { throw 'Could not insert synthetic legacy user.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase populated upgrade failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Populated Liquibase validation failed.' }
  python scripts/apply-consolidated-seed.py --database $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Consolidated seed failed against a populated upgraded database.' }
  python scripts/apply-consolidated-seed.py --database $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Repeated seed application failed against a populated upgraded database.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Repeated populated Liquibase update failed.' }
  $verify = @'
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM grp.users WHERE first_name='Synthetic' AND email='synthetic@example.invalid'
    AND password_hash='synthetic-hash' AND is_verified IS TRUE AND account_state='PENDING') THEN
    RAISE EXCEPTION 'legacy user changed during upgrade';
  END IF;
  IF EXISTS (SELECT 1 FROM grp.user_contacts) OR EXISTS (SELECT 1 FROM grp.user_addresses) THEN
    RAISE EXCEPTION 'legacy contact or address was implicitly trusted or copied';
  END IF;
  IF (SELECT count(*) FROM grp.tickets WHERE ticket_number='FZU-POPULATED-UPGRADE'
       AND title='Synthetic legacy grievance' AND description='Synthetic grievance content preserved across the upgrade'
       AND current_status='OPEN') <> 1 OR EXISTS (
       SELECT 1 FROM grp.grievance_submissions WHERE ticket_id IN
         (SELECT ticket_id FROM grp.tickets WHERE ticket_number='FZU-POPULATED-UPGRADE')) THEN
    RAISE EXCEPTION 'synthetic populated legacy grievance changed or was implicitly claimed';
  END IF;
  IF (SELECT count(*) FROM grp.application_roles) <> 4 OR EXISTS (SELECT 1 FROM grp.user_application_role_grants) THEN
    RAISE EXCEPTION 'application role catalog missing or a privileged account was implicitly granted';
  END IF;
  IF to_regprocedure('grp_api.admin_provision_staff(text,text,text,text,text,bigint,bigint,text,bigint[])') IS NULL OR
     NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='auth_challenges_purpose_check'
       AND pg_get_constraintdef(oid) LIKE '%STAFF_VERIFY%') THEN
    RAISE EXCEPTION 'staff provisioning or independent verification support missing';
  END IF;
  IF to_regprocedure('grp_api.admin_provision_citizen(text,text,text,text,bigint,bigint,bigint,bigint,bigint,bigint,text,text,text,text)') IS NULL OR
     to_regprocedure('grp_api.activate_provisioned_citizen(bigint,uuid)') IS NULL OR
     NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='auth_challenges_purpose_check'
       AND pg_get_constraintdef(oid) LIKE '%CITIZEN_VERIFY%') THEN
    RAISE EXCEPTION 'administrator citizen provisioning or verification support missing';
  END IF;
  IF to_regprocedure('grp_api.create_grievance_v2(bigint,uuid,uuid,bytea,uuid,text,text,character varying,bigint,character varying,character varying,character varying,text,boolean)') IS NULL OR
     to_regprocedure('grp_api.confirm_grievance_location(bigint,bigint,bigint,uuid)') IS NULL OR
     to_regclass('grp.grievance_workflow_outbox') IS NULL OR to_regclass('grp.grievance_ai_assessments') IS NULL THEN
    RAISE EXCEPTION 'AI-first grievance workflow migration missing';
  END IF;
  IF to_regprocedure('grp_api.set_preferred_language(bigint,character varying,uuid)') IS NULL OR
     to_regprocedure('grp_api.current_staff_availability()') IS NULL OR
     to_regprocedure('grp_api.staff_case_detail(bigint,bigint)') IS NULL OR
     to_regprocedure('grp_api.review_staff_action_plan(bigint,bigint,bigint,character varying,text,jsonb,uuid)') IS NULL OR
     to_regprocedure('grp_api.add_staff_comment(bigint,bigint,text,character varying,uuid)') IS NULL OR
     to_regprocedure('grp_api.start_staff_work(bigint,bigint,uuid)') IS NULL OR
     NOT has_function_privilege('grp_app','grp_api.set_preferred_language(bigint,character varying,uuid)','EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.current_staff_availability()','EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.staff_case_detail(bigint,bigint)','EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.review_staff_action_plan(bigint,bigint,bigint,character varying,text,jsonb,uuid)','EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.add_staff_comment(bigint,bigint,text,character varying,uuid)','EXECUTE') OR
     NOT has_function_privilege('grp_app','grp_api.start_staff_work(bigint,bigint,uuid)','EXECUTE') OR
     has_table_privilege('grp_app','grp.ticket_comments','INSERT') OR
     has_table_privilege('grp_app','grp.ticket_action_plans','UPDATE') THEN
    RAISE EXCEPTION 'staff workspace functions or least-privilege checks missing';
  END IF;
END $$;
'@
  $verify | docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1
  if ($LASTEXITCODE -ne 0) { throw 'Legacy preservation verification failed.' }
  $seedState = docker compose exec -T postgres psql -U grp_admin -d $dbName -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.users) || ',' || (SELECT count(*) FROM grp.staff_profiles) || ',' || (SELECT count(*) FROM grp.emp_dept_map) || ',' || (SELECT count(*) FROM grp.emp_roles_map) || ',' || (SELECT count(*) FROM grp.tickets) || ',' || (SELECT count(*) FROM grp.local_seed_runs) || ',' || (SELECT count(*) FROM grp.user_application_role_grants)"
  if ($LASTEXITCODE -ne 0 -or $seedState.Trim() -ne '353,126,126,126,6,1,0') { throw 'Populated seed did not preserve runtime data and source relationships.' }
  $challenge = "INSERT INTO grp.auth_challenges(challenge_id,purpose,channel,contact_hmac,binding_hmac,key_id,state,expires_at) VALUES ('00000000-0000-4000-8000-000000000003','LOGIN','SMS',decode(repeat('01',32),'hex'),decode(repeat('02',32),'hex'),'synthetic','PENDING',now()+interval '5 minutes');"
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c $challenge
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare synthetic challenge.' }
  $claim = "BEGIN; WITH claimed AS (UPDATE grp.auth_challenges SET state='VERIFYING' WHERE challenge_id='00000000-0000-4000-8000-000000000003' AND state='PENDING' RETURNING challenge_id) SELECT count(*) FROM claimed; SELECT pg_sleep(1); COMMIT;"
  $jobs = 1..2 | ForEach-Object {
    Start-Job -ArgumentList $root,$dbName,$claim -ScriptBlock {
      param($directory,$database,$sql)
      Set-Location -LiteralPath $directory
      $result = docker compose exec -T postgres psql -U grp_admin -d $database -qAt -v ON_ERROR_STOP=1 -c $sql
      if ($LASTEXITCODE -ne 0) { throw 'Challenge claim query failed.' }
      $result | Where-Object { $_ -match '^[01]$' }
    }
  }
  try {
    $results = @($jobs | Wait-Job | Receive-Job)
    if ($results.Count -ne 2 -or (@($results | Where-Object { $_ -eq '1' }).Count -ne 1) -or (@($results | Where-Object { $_ -eq '0' }).Count -ne 1)) {
      throw 'Concurrent challenge claim did not have exactly one winner.'
    }
  } finally { $jobs | Remove-Job -Force -ErrorAction SilentlyContinue }
  Write-Host 'Concurrent challenge claim yielded exactly one winner.'
  Write-Host 'Populated synthetic upgrade preserved legacy values and installed GRP-013 staff workspace controls.'
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Pop-Location
}
