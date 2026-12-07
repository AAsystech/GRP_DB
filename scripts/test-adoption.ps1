$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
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
  $appPassword = [uri]::EscapeDataString($configuration['APP_DB_PASSWORD'])
  $env:DATABASE_URL = "postgresql+psycopg://grp_app:${appPassword}@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$databaseName"
  $env:EXPECTED_SCHEMA_READY = $expectedReady.ToString()
  Push-Location (Join-Path $root '..\GRP_AIENGINE')
  try {
    & .\.venv\Scripts\python.exe -c "import os,sys; from grp_app.database import make_engine,schema_ready; e=make_engine(); ready=schema_ready(e); e.dispose(); print(f'readiness={ready}'); sys.exit(0 if ready == (os.environ['EXPECTED_SCHEMA_READY']=='True') else 1)"
    if ($LASTEXITCODE -ne 0) { throw "Backend readiness did not equal expected value $expectedReady for isolated database." }
  } finally { Pop-Location }
}
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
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
  Assert-BackendReadiness $dbName $false
  $referenceName = 'grp_reference_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
  docker compose exec -T postgres createdb -U grp_admin $referenceName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable baseline reference database.' }
  try {
    docker compose exec -T postgres psql -U grp_admin -d $referenceName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT CONNECT ON DATABASE $referenceName TO grp_app; GRANT USAGE ON SCHEMA grp TO grp_app;"
    if ($LASTEXITCODE -ne 0) { throw 'Could not prepare disposable baseline reference database.' }
    docker compose exec -T postgres psql -U grp_migration -d $referenceName -v ON_ERROR_STOP=1 -f /tmp/grp-baseline/portable-baseline.sql
    if ($LASTEXITCODE -ne 0) { throw 'Could not restore approved baseline into disposable reference database.' }
    $referenceUrl = "postgresql+psycopg://grp_migration:$([uri]::EscapeDataString($configuration['MIGRATION_DB_PASSWORD']))@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$referenceName"
    $candidateUrl = "postgresql+psycopg://grp_migration:$([uri]::EscapeDataString($configuration['MIGRATION_DB_PASSWORD']))@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$dbName"
    Push-Location (Join-Path $root '..\GRP_AIENGINE')
    try {
      & .\.venv\Scripts\python.exe ..\GRP_DB\scripts\compare_schema.py $referenceUrl $candidateUrl
      if ($LASTEXITCODE -ne 0) { throw 'Candidate schema failed structural comparison against the approved baseline.' }
    } finally { Pop-Location }
  } finally { docker compose exec -T postgres dropdb -U grp_admin --if-exists $referenceName | Out-Null }
  Write-Host 'Full structural schema comparison passed before baseline-only changelogSync.'
  $adoptionChangelog = Join-Path $root '.tmp\adoption-baseline-only.yaml'
  Set-Content -LiteralPath $adoptionChangelog -Encoding utf8 -Value @'
databaseChangeLog:
  - changeSet:
      id: GRP-004-baseline-neon-2026-12-05
      author: GRP_DB
      logicalFilePath: changelog/db.changelog-master.yaml
      labels: baseline
      validCheckSum: 9:2346136fdb03e4855d3a972c85001ef3
      runInTransaction: true
      preConditions:
        - onFail: HALT
        - onError: HALT
        - sqlCheck:
            expectedResult: "0"
            sql: SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'grp' AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
      changes:
        - sqlFile:
            path: portable-baseline.sql
            relativeToChangelogFile: true
            splitStatements: true
            stripComments: false
'@
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file .tmp/adoption-baseline-only.yaml --url $url --liquibase-schema-name liquibase changelogSync
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase existing-baseline adoption failed.' }
  $synced = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT count(*) || ',' || count(*) FILTER (WHERE id='GRP-004-baseline-neon-2026-12-05') FROM liquibase.databasechangelog"
  if ($LASTEXITCODE -ne 0 -or $synced.Trim() -ne '1,1') { throw "changelogSync marked changes beyond the immutable baseline: $synced" }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Adopted baseline changelog validation failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Repeated adopted-baseline update failed.' }
  Assert-BackendReadiness $dbName $true
  $env:DATABASE_URL = "postgresql+psycopg://grp_app:$([uri]::EscapeDataString($configuration['APP_DB_PASSWORD']))@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$dbName"
  Push-Location (Join-Path $root '..\GRP_AIENGINE')
  try {
    & .\.venv\Scripts\python.exe ..\GRP_DB\scripts\check_app_permissions.py
    if ($LASTEXITCODE -ne 0) { throw 'Least-privilege application role checks failed.' }
  } finally { Pop-Location }
  $objects = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_views WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='grp') || ',' || (SELECT count(*) FROM liquibase.databasechangelog)"
  if ($LASTEXITCODE -ne 0 -or $objects.Trim() -ne '22,3,66,3') { throw "Adopted baseline inventory mismatch: $objects" }
  Write-Host "Verified existing-baseline adoption for ${dbName}: 22 tables, 3 views, 66 constraints, 3 Liquibase records."
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Remove-Item (Join-Path $root '.tmp\adoption-baseline-only.yaml') -ErrorAction SilentlyContinue
  $env:DATABASE_URL = $previousDatabaseUrl
  Remove-Item Env:EXPECTED_SCHEMA_READY -ErrorAction SilentlyContinue
  Pop-Location
}
