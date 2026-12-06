param([ValidateSet('start','migrate','verify','preview','stop')][string]$Action = 'start')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if ($Action -eq 'stop') { docker compose down; if ($LASTEXITCODE -ne 0) { throw 'Could not stop the local PostgreSQL container.' }; return }
  if (-not (Test-Path '.env')) { Copy-Item '.env.example' '.env'; throw 'Created .env. Replace each placeholder with a random local-only password, then rerun.' }
  if (Select-String -Path '.env' -Pattern 'change-me-local-only' -Quiet) { throw 'Replace every local-only password placeholder in .env before starting PostgreSQL.' }
  if ($Action -eq 'start') { docker compose up -d postgres }
  if ($Action -in @('migrate','verify','preview')) {
    docker compose up -d postgres
    python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
    if ($Action -eq 'verify') { docker compose --profile tools run --rm liquibase validate }
    elseif ($Action -eq 'preview') { docker compose --profile tools run --rm liquibase update-sql }
    else { docker compose --profile tools run --rm liquibase update }
  }
} finally { Pop-Location }
