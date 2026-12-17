param(
  [Parameter(Mandatory)][string]$ContainerId,
  [Parameter(Mandatory)][string]$ExpectedPort,
  [Parameter(Mandatory)][string]$Project
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if ($Project -ne 'grp-ready' -or $ExpectedPort -notmatch '^\d+$' -or $ContainerId -notmatch '^[0-9a-f]{12,64}$') {
  throw 'Finalization target is outside the approved local GRP database.'
}
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$lock = $null
try {
  $lockPath = Join-Path $root '.tmp/migration.lock'
  try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
  catch { throw 'Another local migration, reset, or finalization is running.' }
  $confirmed = & (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $ExpectedPort -ExpectedProject $Project
  if ($confirmed -ne $ContainerId) { throw 'The local PostgreSQL container changed during finalization.' }
  $preflight = docker compose exec -T postgres psql -U grp_admin -d postgres -At -v ON_ERROR_STOP=1 -c "SELECT r.rolsuper::text || ',' || d.datconnlimit::text || ',' || pg_get_userbyid(d.datdba) FROM pg_roles r CROSS JOIN pg_database d WHERE r.rolname=current_user AND d.datname='grp_dev'"
  if ($LASTEXITCODE -ne 0 -or $preflight.Trim() -notmatch '^(?:t|true),-?\d+,grp_admin$') { throw 'Finalization requires the verified local grp_admin owner and provisioning role.' }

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
  $expected = '2,7,17,19,118133,118134,5,4,352,226,126,352,352,352,126,126,126,126,126,171,181,5,5,5,10,5,0,0,0,0,0,0,0,1,148,1,28,682,13476,103946,1,1'
  $actual = ($verify | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or $actual -ne $expected) { throw "Persistent local seed state validation failed (aggregate signature: $actual)." }

  $revoke = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'REVOKE CREATE, TEMP ON DATABASE grp_dev FROM grp_migration'
  if ($LASTEXITCODE -ne 0) { throw 'Could not revoke temporary local migration privileges.' }
  $grant = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'GRANT CONNECT ON DATABASE grp_dev TO grp_app'
  if ($LASTEXITCODE -ne 0) { throw 'Could not enable the verified local database for application access.' }
  $connections = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'ALTER DATABASE grp_dev CONNECTION LIMIT -1'
  if ($LASTEXITCODE -ne 0) { throw 'Could not enable database connections after verification.' }
  Write-Host 'Verified persistent local seed state and enabled grp_app access; no database reset or backup was performed.'
}
finally {
  if ($lock) { $lock.Dispose() }
  Pop-Location
}
