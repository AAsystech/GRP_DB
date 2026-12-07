$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
$dbName = 'grp_incompatible_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create isolated incompatible-schema database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; CREATE TABLE grp.ai_extractions (id integer);'
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the incompatible-schema fixture.' }
  $url = "jdbc:postgresql://postgres:5432/${dbName}?currentSchema=grp"
  docker compose --profile tools run --rm liquibase --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -eq 0) { throw 'Liquibase unexpectedly accepted an incompatible existing schema.' }
  $state = docker compose exec -T postgres psql -U grp_admin -d $dbName -Atc "SELECT count(*) FROM liquibase.databasechangelog; SELECT count(*) FROM information_schema.columns WHERE table_schema='grp' AND table_name='ai_extractions';"
  $parts = @($state -split '\s+' | Where-Object { $_ })
  if ($LASTEXITCODE -ne 0 -or $parts.Count -ne 2 -or $parts[0] -ne '0' -or $parts[1] -ne '1') { throw "Unexpected changes after incompatible-schema rejection: $state" }
  Write-Host 'Liquibase safely rejected an incompatible schema; no changeset was recorded and the conflicting table was unchanged.'
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Pop-Location
}
