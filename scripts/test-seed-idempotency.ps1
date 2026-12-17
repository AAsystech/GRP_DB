param([string]$Database = 'grp_dev')
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if ($Database -notmatch '^grp_dev$') { throw 'Idempotency check is restricted to the approved persistent local database.' }
  python scripts/verify-seed.py
  if ($LASTEXITCODE -ne 0) { throw 'Private consolidated seed verification failed.' }
  $before = docker compose exec -T postgres psql -U grp_admin -d $Database -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.users)||','||(SELECT count(*) FROM grp.staff_department_memberships)||','||(SELECT count(*) FROM grp.user_addresses)||','||(SELECT count(*) FROM grp.local_seed_runs WHERE seed_version='grp-dev-seed-v2')||','||(SELECT count(*) FROM grp_audit.events WHERE action='LOCAL_SEED_APPLIED')"
  if ($LASTEXITCODE -ne 0 -or $before.Trim() -ne '352,126,171,1,1') { throw 'Persistent local database does not have the expected initialized seed state.' }
  python scripts/apply-consolidated-seed.py --database $Database
  if ($LASTEXITCODE -ne 0) { throw 'The matching checksum was not accepted as a no-op.' }
  $after = docker compose exec -T postgres psql -U grp_admin -d $Database -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.users)||','||(SELECT count(*) FROM grp.staff_department_memberships)||','||(SELECT count(*) FROM grp.user_addresses)||','||(SELECT count(*) FROM grp.local_seed_runs WHERE seed_version='grp-dev-seed-v2')||','||(SELECT count(*) FROM grp_audit.events WHERE action='LOCAL_SEED_APPLIED')"
  if ($LASTEXITCODE -ne 0 -or $after.Trim() -ne $before.Trim()) { throw 'Seed no-op changed persisted data or audit state.' }
  Write-Host 'Seed checksum idempotency passed on the approved persistent local database: no duplicates or additional audit event.'
} finally { Pop-Location }
