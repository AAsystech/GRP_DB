$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$PSNativeCommandUseErrorActionPreference = $false
Push-Location $root
try {
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not verify/start the intended local Docker PostgreSQL environment.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file tests/rollback-changelog.yaml --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Disposable rollback probe migration failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file tests/rollback-changelog.yaml --liquibase-schema-name liquibase rollback-count 1
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase rollback probe failed.' }
  $remaining = docker compose exec -T postgres psql -U grp_admin -d grp_dev -Atc "SELECT to_regclass('grp.grp_004_rollback_probe') IS NOT NULL"
  if ($LASTEXITCODE -ne 0 -or $remaining.Trim() -ne 'f') { throw 'Rollback verification failed: probe table remains.' }
  Write-Host 'Liquibase test changeset rolled back and probe table is absent.'
} finally { Pop-Location }
