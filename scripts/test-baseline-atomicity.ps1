$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
$dbName = 'grp_atomicity_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
$tmp = Join-Path $root '.tmp'
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  python scripts/derive_portable_baseline.py --output (Join-Path $tmp 'portable-baseline.sql')
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create isolated atomicity-test database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;'
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare atomicity-test schemas and extensions.' }
  $baseline = Get-Content -LiteralPath (Join-Path $tmp 'portable-baseline.sql') -Raw
  if (-not $baseline.Contains('CREATE TABLE grp.ai_requests (')) { throw 'Could not locate the injection point in the verified local baseline.' }
  $baseline = $baseline.Replace('CREATE TABLE grp.ai_requests (', "SELECT 1 / 0;`nCREATE TABLE grp.ai_requests (")
  Set-Content -LiteralPath (Join-Path $tmp 'atomicity-failure.sql') -Encoding utf8 -Value $baseline
  Set-Content -LiteralPath (Join-Path $tmp 'atomicity-failure.yaml') -Encoding utf8 -Value @'
databaseChangeLog:
  - changeSet:
      id: baseline-atomicity-failure-probe
      author: GRP_DB
      runInTransaction: true
      preConditions:
        - onFail: HALT
        - onError: HALT
        - sqlCheck:
            expectedResult: "0"
            sql: SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='grp' AND c.relkind IN ('r','p','v','m','S')
      changes:
        - sqlFile:
            path: atomicity-failure.sql
            relativeToChangelogFile: true
            splitStatements: true
            stripComments: false
'@
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --changelog-file .tmp/atomicity-failure.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -eq 0) { throw 'The injected baseline failure unexpectedly succeeded.' }
  $state = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='grp' AND c.relkind IN ('r','p','v','m','S'); SELECT count(*) FROM liquibase.databasechangelog WHERE id IN ('baseline-atomicity-failure-probe','GRP-004-baseline-neon-2026-12-05')"
  if ($LASTEXITCODE -ne 0) { throw 'Could not inspect atomicity-test result.' }
  $parts = @($state -split '\s+' | Where-Object { $_ })
  if ($parts.Count -ne 2 -or $parts[0] -ne '0' -or $parts[1] -ne '0') { throw "Partial baseline objects or successful history remained after failure: $state" }
  Write-Host 'Injected failure after baseline SQL rolled back all grp objects and the Liquibase history record.'
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Remove-Item (Join-Path $tmp 'atomicity-failure.sql') -ErrorAction SilentlyContinue
  Remove-Item (Join-Path $tmp 'atomicity-failure.yaml') -ErrorAction SilentlyContinue
  Pop-Location
}
