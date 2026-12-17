param(
  [Parameter(Mandatory)][string]$ContainerId,
  [Parameter(Mandatory)][string]$ExpectedPort,
  [Parameter(Mandatory)][string]$Project
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if ($Project -ne 'grp-ready' -or $ExpectedPort -notmatch '^\d+$' -or $ContainerId -notmatch '^[0-9a-f]{12,64}$') {
  throw 'Reset target is outside the approved local GRP database.'
}
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$lock = $null
$originalConnectionLimit = $null
$resetStarted = $false
try {
  $lockPath = Join-Path $root '.tmp/migration.lock'
  try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
  catch { throw 'Another local migration or reset is already running.' }

  $confirmedContainer = & (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $ExpectedPort -ExpectedProject $Project
  if ($confirmedContainer -ne $ContainerId) { throw 'The local PostgreSQL container changed during reset preparation.' }
  $preflight = docker compose exec -T postgres psql -U grp_admin -d postgres -At -v ON_ERROR_STOP=1 -c "SELECT r.rolsuper::text || ',' || d.datconnlimit::text || ',' || pg_get_userbyid(d.datdba) FROM pg_roles r CROSS JOIN pg_database d WHERE r.rolname=current_user AND d.datname='grp_dev'"
  if ($LASTEXITCODE -ne 0 -or $preflight.Trim() -notmatch '^(?:t|true),-?\d+,grp_admin$') {
    throw 'Reset requires the verified local grp_admin owner and provisioning role.'
  }
  $originalConnectionLimit = [int](($preflight.Trim() -split ',')[1])
  $unexpected = docker compose exec -T postgres psql -U grp_admin -d postgres -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname='grp_dev' AND usename NOT IN ('grp_admin','grp_migration','grp_app')"
  if ($LASTEXITCODE -ne 0 -or $unexpected.Trim() -ne '0') { throw 'Unexpected database clients are connected; reset stopped before database replacement.' }

  $quiesce = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'ALTER DATABASE grp_dev CONNECTION LIMIT 0'
  if ($LASTEXITCODE -ne 0) { throw 'Could not stop new connections to the local database.' }
  $terminate = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='grp_dev' AND pid <> pg_backend_pid()"
  if ($LASTEXITCODE -ne 0) { throw 'Could not stop local database sessions.' }

  $confirmedContainer = & (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $ExpectedPort -ExpectedProject $Project
  if ($confirmedContainer -ne $ContainerId) { throw 'The local database target changed before reset.' }
  $drop = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'DROP DATABASE grp_dev WITH (FORCE)'
  if ($LASTEXITCODE -ne 0) { throw 'Could not drop the approved local grp_dev database.' }
  $resetStarted = $true

  $create = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'CREATE DATABASE grp_dev OWNER grp_admin'
  if ($LASTEXITCODE -ne 0) { throw 'Could not recreate the approved local grp_dev database.' }
  $prepare = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'REVOKE ALL PRIVILEGES ON DATABASE grp_dev FROM PUBLIC; GRANT CONNECT ON DATABASE grp_dev TO grp_admin, grp_migration; GRANT CREATE, TEMP ON DATABASE grp_dev TO grp_migration;'
  if ($LASTEXITCODE -ne 0) { throw 'Could not configure the rebuilt local database roles.' }
  $schema = docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT USAGE ON SCHEMA grp TO grp_app;'
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the baseline schemas and extensions.' }

  docker compose --profile tools run --rm liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase initialization failed during local reset.' }
  docker compose --profile tools run --rm liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase validation failed during local reset.' }
  python scripts/apply-consolidated-seed.py --project $Project
  if ($LASTEXITCODE -ne 0) { throw 'The private consolidated seed failed during local reset.' }

  $verifySql = @"
SELECT
 (SELECT count(*) FROM grp.countries)||','||(SELECT count(*) FROM grp.departments)||','||
 (SELECT count(*) FROM grp.emp_roles)||','||(SELECT count(*) FROM grp.issue_categories)||','||
 (SELECT count(*) FROM grp.org_units)||','||(SELECT count(*) FROM grp.geo_areas)||','||
 (SELECT count(*) FROM grp.sys_user_roles)||','||(SELECT count(*) FROM grp.user_type)||','||
 (SELECT count(*) FROM grp.users)||','||(SELECT count(*) FROM grp.users WHERE user_type='1')||','||
 (SELECT count(*) FROM grp.users WHERE user_type='2')||','||(SELECT count(*) FROM grp.users WHERE account_state='PENDING' AND NOT is_active AND NOT is_verified)||','||
 (SELECT count(*) FROM grp.users WHERE phone IS NOT NULL AND email IS NOT NULL AND password_hash IS NOT NULL AND address_line1 IS NOT NULL AND city IS NOT NULL AND state IS NOT NULL AND postal_code IS NOT NULL AND sub_district IS NOT NULL AND district IS NOT NULL AND local_body IS NOT NULL)||','||
 (SELECT count(*) FROM grp.legacy_source_user_map WHERE source_system='neon-dev-legacy')||','||
 (SELECT count(*) FROM grp.staff_profiles)||','||(SELECT count(*) FROM grp.staff_profiles WHERE employee_number IS NULL AND designation_role_id IS NOT NULL AND employment_status='PENDING')||','||
 (SELECT count(*) FROM grp.emp_dept_map)||','||(SELECT count(*) FROM grp.emp_roles_map)||','||
 (SELECT count(*) FROM grp.staff_department_memberships)||','||
 (SELECT count(*) FROM grp.user_addresses)||','||
 (SELECT count(*) FROM grp.users u WHERE NOT EXISTS (SELECT 1 FROM grp.user_addresses a WHERE a.user_id=u.user_id AND a.valid_to IS NULL))||','||
 (SELECT count(*) FROM grp.tickets)||','||(SELECT count(*) FROM grp.ticket_assignments)||','||(SELECT count(*) FROM grp.ticket_status_history)||','||
 (SELECT count(*) FROM grp.ai_requests)||','||(SELECT count(*) FROM grp.ai_extractions)||','||
 (SELECT count(*) FROM grp.user_contacts)||','||(SELECT count(*) FROM grp.user_application_role_grants WHERE revoked_at IS NULL)||','||
 (SELECT count(*) FROM grp.system_role_grants WHERE revoked_at IS NULL)||','||
 (SELECT count(*) FROM grp.staff_jurisdictions WHERE ends_at IS NULL)||','||
 (SELECT count(*) FROM grp.department_jurisdictions WHERE ends_at IS NULL)||','||
 (SELECT count(*) FROM grp.staff_reporting_lines WHERE ends_at IS NULL)||','||
 (SELECT count(*) FROM grp.auth_sessions WHERE revoked_at IS NULL)||','||
 (SELECT count(*) FROM grp.local_seed_runs WHERE seed_version='grp-dev-seed-v2' AND sha256=decode(:'seed_hash','hex'))||','||
 (SELECT count(*) FROM grp.geo_areas WHERE area_kind='LOCAL_BODY' AND name_en='')||','||
 (SELECT count(*) FROM grp.org_units WHERE org_type='STATE')||','||
 (SELECT count(*) FROM grp.org_units WHERE org_type='DISTRICT')||','||
 (SELECT count(*) FROM grp.org_units WHERE org_type='SUB_DISTRICT')||','||
 (SELECT count(*) FROM grp.org_units WHERE org_type='LOCAL_BODY')||','||
 (SELECT count(*) FROM grp.org_units WHERE org_type='VILLAGE')||','||
 (SELECT count(*) FROM grp.countries WHERE country_code='IND' AND is_active AND is_service_country)||','||
 (SELECT count(*) FROM grp.countries WHERE country_name='United States' AND is_active AND NOT is_service_country)
"@
  $digest = (Get-FileHash -Algorithm SHA256 -LiteralPath 'seed/seed.sql').Hash.ToLowerInvariant()
  $verify = $verifySql | docker compose exec -T postgres psql -U grp_admin -d grp_dev -At -v ON_ERROR_STOP=1 -v "seed_hash=$digest"
  if ($LASTEXITCODE -ne 0 -or ($verify | Out-String).Trim() -ne '2,7,17,19,118133,118134,5,4,352,226,126,352,352,352,126,126,126,126,126,171,181,5,5,5,10,5,0,0,0,0,0,0,0,1,148,1,28,682,13476,103946,1,1') {
    throw 'Post-reset seed, source relationships, pending identity controls, or geographic data failed validation.'
  }
  $revokeMigrationPrivileges = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'REVOKE CREATE, TEMP ON DATABASE grp_dev FROM grp_migration'
  if ($LASTEXITCODE -ne 0) { throw 'Could not revoke temporary local migration database privileges.' }
  $grantApp = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'GRANT CONNECT ON DATABASE grp_dev TO grp_app'
  if ($LASTEXITCODE -ne 0) { throw 'Could not safely enable the rebuilt local database for application access.' }
  $enableConnections = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'ALTER DATABASE grp_dev CONNECTION LIMIT -1'
  if ($LASTEXITCODE -ne 0) { throw 'Could not safely enable the rebuilt local database for application access.' }
  Write-Host 'Local grp_dev reset and initialization succeeded. Liquibase and the private consolidated seed were each applied once; no backup or recovery artifact was created.'
}
catch {
  $failure = $_.Exception.Message
  if ($originalConnectionLimit -ne $null -and -not $resetStarted) {
    $restoreLimit = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "ALTER DATABASE grp_dev CONNECTION LIMIT $originalConnectionLimit"
    if ($LASTEXITCODE -ne 0) { throw "Local reset stopped before database replacement, but its connection limit could not be restored. Cause: $failure" }
  }
  throw "Local database reset failed without automatic recovery. The rebuilt database remains unavailable to grp_app until reset succeeds. Cause: $failure"
}
finally {
  if ($lock) { $lock.Dispose() }
  Pop-Location
}
