$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
$reference = 'grp_reference_test_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$candidate = 'grp_candidate_test_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$created = @()
$configuration = @{}
function Get-BusinessInventory([string]$name) {
  $value = docker compose exec -T postgres psql -U grp_admin -d $name -Atc "SELECT (SELECT count(*) FROM pg_tables WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_views WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace WHERE n.nspname='grp') || ',' || (SELECT count(*) FROM pg_indexes WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_sequences WHERE schemaname='grp') || ',' || (SELECT count(*) FROM pg_extension WHERE extname IN ('pg_trgm','pgcrypto'))"
  if ($LASTEXITCODE -ne 0) { throw "Could not inventory $name." }
  return $value.Trim()
}
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  Get-Content '.env' -ErrorAction Stop | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { $configuration[$matches[1]] = $matches[2] } }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline checksum/derivation failed.' }
  foreach ($name in @($reference, $candidate)) {
    docker compose exec -T postgres createdb -U grp_admin $name
    if ($LASTEXITCODE -ne 0) { throw "Could not create disposable schema test database $name." }
    $created += $name
    docker compose exec -T postgres psql -U grp_admin -d $name -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;'
    if ($LASTEXITCODE -ne 0) { throw "Could not prepare $name." }
    docker compose exec -T postgres psql -U grp_migration -d $name -v ON_ERROR_STOP=1 -f /tmp/grp-baseline/portable-baseline.sql
    if ($LASTEXITCODE -ne 0) { throw "Could not restore baseline to $name." }
  }
  $referenceInventory = Get-BusinessInventory $reference
  $candidateInventory = Get-BusinessInventory $candidate
  if ($referenceInventory -ne $candidateInventory) { throw "Reference and candidate object counts differ before mutation: $referenceInventory vs $candidateInventory" }
  $candidatePassword = [uri]::EscapeDataString($configuration['MIGRATION_DB_PASSWORD'])
  $referenceUrl = "postgresql+psycopg://grp_migration:${candidatePassword}@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$reference"
  $candidateUrl = "postgresql+psycopg://grp_migration:${candidatePassword}@127.0.0.1:$($configuration['POSTGRES_HOST_PORT'])/$candidate"
  docker compose exec -T postgres psql -U grp_admin -d $candidate -v ON_ERROR_STOP=1 -c 'ALTER TABLE grp.tickets ALTER COLUMN description TYPE varchar(100)'
  if ($LASTEXITCODE -ne 0) { throw 'Could not apply same-count column mismatch fixture.' }
  if ((Get-BusinessInventory $candidate) -ne $referenceInventory) { throw 'The incompatible column fixture unexpectedly changed business object counts.' }
  Push-Location (Join-Path $root '..\GRP_AIENGINE')
  try {
    & .\.venv\Scripts\python.exe ..\GRP_DB\scripts\compare_schema.py $referenceUrl $candidateUrl
    if ($LASTEXITCODE -ne 1) { throw 'Structural comparator did not reject the same-count column mismatch.' }
  } finally { Pop-Location }
  $history = docker compose exec -T postgres psql -U grp_admin -d $candidate -Atc "SELECT to_regclass('liquibase.databasechangelog') IS NULL"
  if ($LASTEXITCODE -ne 0 -or $history.Trim() -ne 't') { throw 'Incompatible-schema rejection created baseline tracking history.' }
  Write-Host 'Same-count incompatible column definition was rejected before changelogSync; no baseline history was recorded.'
} finally {
  foreach ($name in $created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $name | Out-Null }
  Pop-Location
}
