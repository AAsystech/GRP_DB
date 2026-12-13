param([Parameter(Mandatory)][int]$Port)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dbName = 'grp_preflight_' + [guid]::NewGuid().ToString('N').Substring(0, 12)
$created = $false
$oldReference = $env:GRP_PREFLIGHT_REFERENCE
$oldCandidate = $env:GRP_PREFLIGHT_CANDIDATE
Push-Location $root
try {
  if ($dbName -notmatch '^grp_preflight_[0-9a-f]{12}$') { throw 'Invalid disposable database name.' }
  $configuration = @{}
  Get-Content '.env' | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { $configuration[$matches[1]] = $matches[2] } }
  if (-not $configuration['MIGRATION_DB_PASSWORD']) { throw 'Local migration password is missing.' }
  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable reference database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c "CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;"
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare disposable baseline reference.' }
  docker compose exec -T postgres psql -U grp_migration -d $dbName -v ON_ERROR_STOP=1 -f /tmp/grp-baseline/portable-baseline.sql | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'Could not load disposable baseline reference.' }
  $encodedPassword = [uri]::EscapeDataString($configuration['MIGRATION_DB_PASSWORD'])
  $env:GRP_PREFLIGHT_REFERENCE = "postgresql+psycopg://grp_migration:${encodedPassword}@127.0.0.1:$Port/$dbName"
  $env:GRP_PREFLIGHT_CANDIDATE = "postgresql+psycopg://grp_migration:${encodedPassword}@127.0.0.1:$Port/grp_dev"
  $python = Join-Path $root '..\GRP_AIENGINE\.venv\Scripts\python.exe'
  & $python -c "import os,sys; sys.path.insert(0,'scripts'); from compare_schema import signature; a=signature(os.environ['GRP_PREFLIGHT_REFERENCE']); b=signature(os.environ['GRP_PREFLIGHT_CANDIDATE']); print('Baseline signature matches' if a == b else 'Baseline signature differs'); sys.exit(0 if a == b else 1)"
  if ($LASTEXITCODE -ne 0) { throw 'Existing local schema does not match the approved baseline.' }
} finally {
  $env:GRP_PREFLIGHT_REFERENCE = $oldReference
  $env:GRP_PREFLIGHT_CANDIDATE = $oldCandidate
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Pop-Location
}
