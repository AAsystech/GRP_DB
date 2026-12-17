param([Parameter(Mandatory)][ValidateSet('grp_dev_v2')][string]$Target, [switch]$ConfirmReset)
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if (-not $ConfirmReset) { throw 'Reset requires the explicit -ConfirmReset switch.' }
$root=Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if ($env:DOCKER_HOST -and $env:DOCKER_HOST -notlike 'npipe://*') { throw 'Only local Docker Desktop is supported.' }
  $env:COMPOSE_PROJECT_NAME='grp-ready'
  $compose=[IO.Path]::GetFullPath((Join-Path $root 'docker-compose.yml'))
  if ($env:COMPOSE_FILE -and [IO.Path]::GetFullPath($env:COMPOSE_FILE) -ne $compose) { throw 'Unexpected Compose file.' }
  $env:COMPOSE_FILE=$compose
  $endpoint=docker context inspect --format '{{.Endpoints.docker.Host}}'
  if ($LASTEXITCODE -ne 0 -or $endpoint -notlike 'npipe://*') { throw 'A local Docker Desktop context is required.' }
  $entry=Select-String -Path .env -Pattern '^POSTGRES_HOST_PORT=(\d+)$' | Select-Object -First 1
  $port=if ($entry) {$entry.Matches.Groups[1].Value} else {'5433'}
  $id=& (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $port -ExpectedProject 'grp-ready'
  $connections=docker exec $id psql -U grp_admin -d postgres -X -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname='grp_dev_v2'"
  if ($LASTEXITCODE -ne 0 -or $connections.Trim() -ne '0') { throw 'The target has active connections or could not be inspected; no reset was performed.' }
  docker exec $id psql -U grp_admin -d postgres -X -v ON_ERROR_STOP=1 -c 'DROP DATABASE grp_dev_v2'
  if ($LASTEXITCODE -ne 0) { throw 'Reset failed.' }
  Write-Output 'Removed local grp_dev_v2. Run local-db.ps1 -Action init to create it again.'
} finally { Pop-Location }
