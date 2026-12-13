$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
$dbName = 'grp_seed_conflict_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
Push-Location $root
try {
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not start the local database.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Baseline derivation failed.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the isolated database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $dbName TO grp_app; GRANT CREATE ON DATABASE $dbName TO grp_migration; GRANT USAGE ON SCHEMA grp TO grp_app;"
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the isolated database.' }
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update-count --count=8
  if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the schema before seeding.' }
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "INSERT INTO grp.departments(department_id,dept_code,dept_name,is_active) VALUES (1,'SYNTHETIC_CONFLICT','Synthetic conflict',true)"
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the synthetic conflicting row.' }
  $priorPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    $output = docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update 2>&1
    $updateExit = $LASTEXITCODE
  } finally { $ErrorActionPreference = $priorPreference }
  if ($updateExit -eq 0) { throw 'Conflicting reference data was unexpectedly accepted.' }
  if (-not (($output | Out-String) -match 'Existing reference data conflicts with approved seed')) { throw 'Seed migration failed for a reason other than the intended conflict.' }
  $status = docker compose exec -T postgres psql -U grp_admin -d $dbName -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.departments WHERE department_id=1 AND dept_code='SYNTHETIC_CONFLICT') || ',' || (SELECT count(*) FROM grp.countries) || ',' || (SELECT count(*) FROM liquibase.databasechangelog)"
  if ($LASTEXITCODE -ne 0 -or $status.Trim() -ne '1,0,8') { throw 'A failed seed import changed existing records or persisted partial data.' }
  Write-Host 'Conflicting reference row rejected without overwriting or partial import.'
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Pop-Location
}
