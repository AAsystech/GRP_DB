param([ValidateSet('start','migrate','verify','preview','reset','finalize','stop')][string]$Action = 'start', [string]$Project = 'grp-ready')
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if ($Project -ne 'grp-ready' -and $Project -notmatch '^grpprovisiontest[0-9a-f]{12}$') { throw 'Unexpected local Compose project.' }
  if ($env:COMPOSE_PROJECT_NAME -and $env:COMPOSE_PROJECT_NAME -ne $Project) { throw 'Compose project does not match the intended local database.' }
  $env:COMPOSE_PROJECT_NAME = $Project
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw 'Docker CLI is required.' }
  if ($env:DOCKER_HOST -and $env:DOCKER_HOST -notlike 'npipe://*') { throw 'GRP database lifecycle commands reject non-local DOCKER_HOST targets.' }
  $expectedCompose = [System.IO.Path]::GetFullPath((Join-Path $root 'docker-compose.yml'))
  if ($env:COMPOSE_FILE -and [System.IO.Path]::GetFullPath($env:COMPOSE_FILE) -ne $expectedCompose) { throw 'GRP database lifecycle commands require this repository’s docker-compose.yml.' }
  $env:COMPOSE_FILE = $expectedCompose
  $dockerEndpoint = docker context inspect --format '{{.Endpoints.docker.Host}}'
  if ($LASTEXITCODE -ne 0) { throw 'Could not inspect Docker context.' }
  if ($dockerEndpoint -notlike 'npipe://*') { throw 'GRP database lifecycle commands require the local Windows Docker Desktop engine.' }
  $services = docker compose --profile tools config --services
  if ($LASTEXITCODE -ne 0 -or 'postgres' -notin $services -or 'liquibase' -notin $services) { throw 'Docker Compose configuration is not the expected local GRP database project.' }
  if (-not (Get-Command python -ErrorAction SilentlyContinue)) { throw 'Python is required to derive the verified portable baseline.' }
  if (-not (Test-Path '.env')) { throw 'Create GRP_DB/.env with local-only passwords first.' }
  $hostPort = $env:POSTGRES_HOST_PORT
  if (-not $hostPort) {
    $configuredPort = Select-String -Path '.env' -Pattern '^POSTGRES_HOST_PORT=(.*)$' | Select-Object -First 1
    if ($configuredPort) { $hostPort = $configuredPort.Matches.Groups[1].Value } else { $hostPort = '5433' }
  }
  if ($hostPort -notmatch '^\d+$' -or [int]$hostPort -lt 1 -or [int]$hostPort -gt 65535) { throw 'POSTGRES_HOST_PORT must be a valid TCP port.' }
  if ($Action -ne 'stop' -and (Select-String -Path '.env' -Pattern 'change-me-local-only' -Quiet)) { throw 'Replace every local-only password placeholder in .env before starting PostgreSQL.' }
  if ($Action -eq 'stop') { docker compose down; if ($LASTEXITCODE -ne 0) { throw 'Could not stop the local PostgreSQL container.' }; return }
  if ($Action -eq 'start') { docker compose up -d postgres; if ($LASTEXITCODE -ne 0) { throw 'Could not start the local PostgreSQL container.' } }
  if ($Action -in @('migrate','verify','preview','reset','finalize')) {
    docker compose up -d postgres
    if ($LASTEXITCODE -ne 0) { throw 'Could not start the local PostgreSQL container.' }
    $portableBaseline = Join-Path '.tmp' 'portable-baseline.sql'
    New-Item -ItemType Directory -Force -Path '.tmp' | Out-Null
    Remove-Item -LiteralPath $portableBaseline -Force -ErrorAction SilentlyContinue
    python scripts/derive_portable_baseline.py --output $portableBaseline
    if ($LASTEXITCODE -ne 0) {
      Remove-Item -LiteralPath $portableBaseline -Force -ErrorAction SilentlyContinue
      throw 'Portable baseline derivation failed; Liquibase was not run.'
    }
    if (-not (Test-Path -LiteralPath $portableBaseline -PathType Leaf)) { throw 'Portable baseline derivation produced no output; Liquibase was not run.' }
    python scripts/verify-seed.py
    if ($LASTEXITCODE -ne 0) { throw 'Reference seed verification failed; Liquibase was not run.' }
    $containerId = & (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $hostPort -ExpectedProject $Project
    if ($Action -eq 'reset') {
      if ($Project -ne 'grp-ready') { throw 'Destructive reset is limited to the approved grp-ready local Compose project.' }
      & (Join-Path $PSScriptRoot 'reset-local-database.ps1') -ContainerId $containerId -ExpectedPort $hostPort -Project $Project
      if ($LASTEXITCODE -ne 0) { throw 'Guarded local database reset failed.' }
      return
    }
    if ($Action -eq 'finalize') {
      if ($Project -ne 'grp-ready') { throw 'Finalization is limited to the approved grp-ready local Compose project.' }
      & (Join-Path $PSScriptRoot 'finalize-local-database.ps1') -ContainerId $containerId -ExpectedPort $hostPort -Project $Project
      if ($LASTEXITCODE -ne 0) { throw 'Verified local database finalization failed.' }
      return
    }
    elseif ($Action -eq 'verify') {
      docker compose --profile tools run --rm liquibase validate
      if ($LASTEXITCODE -ne 0) { throw 'Liquibase validate failed.' }
    }
    elseif ($Action -eq 'preview') {
      docker compose --profile tools run --rm liquibase update-sql
      if ($LASTEXITCODE -ne 0) { throw 'Liquibase update-sql failed.' }
    }
    else {
      $lockPath = Join-Path $root '.tmp/migration.lock'
      try { $migrationLock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
      catch { throw 'Another local migration is already running.' }
      $temporaryCreateGrant = $false
      $temporaryTempGrant = $false
      try {
        $migrationPrivileges = docker compose exec -T postgres psql -U grp_admin -d grp_dev -At -v ON_ERROR_STOP=1 -c "SELECT has_database_privilege('grp_migration', 'grp_dev', 'CREATE')::text || ',' || has_database_privilege('grp_migration', 'grp_dev', 'TEMP')::text"
        if ($LASTEXITCODE -ne 0 -or $migrationPrivileges.Trim() -notmatch '^(?:t|true|f|false),(?:t|true|f|false)$') { throw 'Could not validate migration privileges.' }
        $privilegeParts = $migrationPrivileges.Trim() -split ','
        if ($privilegeParts[0] -in @('f','false')) {
          $grantResult = docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1 -c 'GRANT CREATE ON DATABASE grp_dev TO grp_migration' 2>&1
          if ($LASTEXITCODE -ne 0) { throw 'Could not provision local migration privilege.' }
          $temporaryCreateGrant = $true
        }
        if ($privilegeParts[1] -in @('f','false')) {
          $grantResult = docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1 -c 'GRANT TEMP ON DATABASE grp_dev TO grp_migration' 2>&1
          if ($LASTEXITCODE -ne 0) { throw 'Could not provision local temporary-table migration privilege.' }
          $temporaryTempGrant = $true
        }
        docker compose --profile tools run --rm liquibase update
        if ($LASTEXITCODE -ne 0) { throw 'Liquibase update failed.' }
        python scripts/apply-consolidated-seed.py --project $Project
        if ($LASTEXITCODE -ne 0) { throw 'Consolidated development seed failed; database details were suppressed.' }
      } finally {
        $revokeFailed = $false
        if ($temporaryCreateGrant) {
          $revokeResult = docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1 -c 'REVOKE CREATE ON DATABASE grp_dev FROM grp_migration' 2>&1
          if ($LASTEXITCODE -ne 0) { $revokeFailed = $true }
        }
        if ($temporaryTempGrant) {
          $revokeResult = docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1 -c 'REVOKE TEMP ON DATABASE grp_dev FROM grp_migration' 2>&1
          if ($LASTEXITCODE -ne 0) { $revokeFailed = $true }
        }
        $migrationLock.Dispose()
        if ($revokeFailed) { throw 'Temporary migration privilege could not be revoked; inspect local role grants.' }
      }
    }
  }
} finally { Pop-Location }
