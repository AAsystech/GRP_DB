$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$dbName = 'grp_adopt_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
$previousDatabaseUrl = $env:DATABASE_URL
$configuration = @{}
Get-Content '.env' -ErrorAction SilentlyContinue | ForEach-Object {
  if ($_ -match '^([^=]+)=(.*)$') { $configuration[$matches[1]] = $matches[2] }
}
function Assert-BackendReadiness([string]$databaseName, [bool]$expectedReady) {
  $env:DATABASE_URL = "postgresql+psycopg://grp_app:$($configuration['APP_DB_PASSWORD'])@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$databaseName"
  $env:EXPECTED_SCHEMA_READY = $expectedReady.ToString()
  Push-Location (Join-Path $root '..\GRP_AIENGINE')
  try {
    & .\.venv\Scripts\python.exe -c "import os,sys; from grp_app.database import make_engine,schema_ready; e=make_engine(); ready=schema_ready(e); e.dispose(); print(f'readiness={ready}'); sys.exit(0 if ready == (os.environ['EXPECTED_SCHEMA_READY']=='True') else 1)"
    if ($LASTEXITCODE -ne 0) { throw "Backend readiness did not equal expected value $expectedReady for isolated database." }
  } finally { Pop-Location }
}
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create isolated baseline-adoption database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $dbName TO grp_app; GRANT USAGE ON SCHEMA grp TO grp_app;"
  if ($LASTEXITCODE -ne 0) { throw 'Local bootstrap for adoption database failed.' }
  Assert-BackendReadiness $dbName $false
  docker compose exec -T postgres psql -U grp_migration -d $dbName -v ON_ERROR_STOP=1 -f /tmp/grp-baseline/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Portable baseline load failed.' }
  Assert-BackendReadiness $dbName $true
  docker compose exec -T postgres psql -U grp_migration -d $dbName -v ON_ERROR_STOP=1 -c 'GRANT SELECT ON ALL TABLES IN SCHEMA grp TO grp_app; GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA grp TO grp_app; ALTER DEFAULT PRIVILEGES IN SCHEMA grp GRANT SELECT ON TABLES TO grp_app; ALTER DEFAULT PRIVILEGES IN SCHEMA grp GRANT USAGE, SELECT ON SEQUENCES TO grp_app;'
  if ($LASTEXITCODE -ne 0) { throw 'Local application-role grants failed.' }
  $structure = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_views WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='grp') || ',' || (SELECT count(*) FROM pg_indexes WHERE schemaname='grp' AND indexname LIKE 'idx_%') || ',' || (SELECT count(*) FROM pg_sequences WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_extension WHERE extname IN ('pg_trgm','pgcrypto'))"
  if ($LASTEXITCODE -ne 0 -or $structure.Trim() -ne '22,3,66,12,18,2') { throw "Existing schema did not match the verified baseline inventory before changelogSync: $structure" }
  Write-Host 'Existing schema inventory verified before baseline-only changelogSync.'
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase changelogSync --label-filter=baseline
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase existing-baseline adoption failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Adopted baseline changelog validation failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Repeated adopted-baseline update failed.' }
  $objects = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_views WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='grp') || ',' || (SELECT count(*) FROM liquibase.databasechangelog)"
  if ($LASTEXITCODE -ne 0 -or $objects.Trim() -ne '22,3,66,2') { throw "Adopted baseline inventory mismatch: $objects" }
  Write-Host "Verified existing-baseline adoption for ${dbName}: 22 tables, 3 views, 66 constraints, 2 Liquibase records."
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  $env:DATABASE_URL = $previousDatabaseUrl
  Remove-Item Env:EXPECTED_SCHEMA_READY -ErrorAction SilentlyContinue
  Pop-Location
}
