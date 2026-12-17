param([Parameter(Mandatory)][ValidateSet('grp_dev')][string]$Target, [switch]$ConfirmReset, [string]$Project='grp-ready')
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if (-not $ConfirmReset) { throw 'Reset requires the explicit -ConfirmReset switch.' }
$root=Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if ($env:DOCKER_HOST -and $env:DOCKER_HOST -notlike 'npipe://*') { throw 'Only local Docker Desktop is supported.' }
  if ($Project -ne 'grp-ready' -and $Project -notmatch '^grpverify[0-9a-f]{12}$') { throw 'Unexpected local Compose project.' }
  $env:COMPOSE_PROJECT_NAME=$Project
  $compose=[IO.Path]::GetFullPath((Join-Path $root 'docker-compose.yml'))
  if ($env:COMPOSE_FILE -and [IO.Path]::GetFullPath($env:COMPOSE_FILE) -ne $compose) { throw 'Unexpected Compose file.' }
  $env:COMPOSE_FILE=$compose
  $endpoint=docker context inspect --format '{{.Endpoints.docker.Host}}'
  if ($LASTEXITCODE -ne 0 -or $endpoint -notlike 'npipe://*') { throw 'A local Docker Desktop context is required.' }
  $entry=Select-String -Path .env -Pattern '^POSTGRES_HOST_PORT=(\d+)$' | Select-Object -First 1
  $port=if ($entry) {$entry.Matches.Groups[1].Value} else {'55435'}
  $id=& (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $port -ExpectedProject $Project
  $owner=docker exec $id psql -U grp_admin -d postgres -X -At -v ON_ERROR_STOP=1 -c "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname='grp_dev'"
  if ($LASTEXITCODE -ne 0 -or $owner.Trim() -ne 'grp_migration') { throw 'The target database is not owned by grp_migration; no reset was performed.' }
  $ledger=docker exec $id psql -U grp_admin -d grp_dev -X -At -v ON_ERROR_STOP=1 -c "SELECT to_regclass('public.databasechangelog') IS NOT NULL"
  if ($LASTEXITCODE -ne 0 -or $ledger.Trim() -ne 't') { throw 'The target has no recognized migration history; no reset was performed.' }
  $history=docker exec $id psql -U grp_admin -d grp_dev -X -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM public.databasechangelog WHERE id='consolidated-initial-schema-v2' AND author='grp-db'"
  if ($LASTEXITCODE -ne 0 -or $history.Trim() -ne '1') { throw 'The target is not the consolidated database; no reset was performed.' }
  $connections=docker exec $id psql -U grp_admin -d postgres -X -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname='grp_dev'"
  if ($LASTEXITCODE -ne 0 -or $connections.Trim() -ne '0') { throw 'The target has active connections or could not be inspected; no reset was performed.' }
  docker exec $id psql -U grp_admin -d postgres -X -v ON_ERROR_STOP=1 -c 'DROP DATABASE grp_dev'
  if ($LASTEXITCODE -ne 0) { throw 'Reset failed.' }
  Write-Output 'Removed local grp_dev. Run local-db.ps1 -Action init to create it again.'
} finally { Pop-Location }
