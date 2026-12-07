$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
$dbName = 'grp_fresh_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable fresh-initialization database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $dbName TO grp_app; GRANT USAGE ON SCHEMA grp TO grp_app;"
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the disposable fresh database.' }
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Fresh Liquibase initialization failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Fresh Liquibase validation failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Repeated fresh Liquibase update failed.' }
  $state = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM liquibase.databasechangelog)"
  if ($LASTEXITCODE -ne 0 -or $state.Trim() -ne '22,3') { throw "Fresh database verification failed: $state" }
  Write-Host "Fresh transactional Liquibase initialization verified in disposable database $dbName."
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Pop-Location
}
