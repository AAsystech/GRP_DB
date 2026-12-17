param([ValidateSet('init','verify')][string]$Action='init', [string]$Project='grp-ready')
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
$root=Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
  if (-not $env:GRP_ADMIN_EMAIL -and $Action -eq 'init') { throw 'Set GRP_ADMIN_EMAIL to the intended administrator email.' }
  if (-not (Test-Path .env)) { throw 'Copy .env.example to .env and configure local-only passwords.' }
  if ($env:DOCKER_HOST -and $env:DOCKER_HOST -notlike 'npipe://*') { throw 'Only local Docker Desktop is supported.' }
  if ($Project -ne 'grp-ready' -and $Project -notmatch '^grpverify[0-9a-f]{12}$') { throw 'Unexpected local Compose project.' }
  $env:COMPOSE_PROJECT_NAME=$Project
  $expectedCompose=[IO.Path]::GetFullPath((Join-Path $root 'docker-compose.yml'))
  if ($env:COMPOSE_FILE -and [IO.Path]::GetFullPath($env:COMPOSE_FILE) -ne $expectedCompose) { throw 'Unexpected Compose file.' }
  $env:COMPOSE_FILE=$expectedCompose
  $endpoint=docker context inspect --format '{{.Endpoints.docker.Host}}'
  if ($LASTEXITCODE -ne 0 -or $endpoint -notlike 'npipe://*') { throw 'A local Docker Desktop context is required.' }
  $config=@{}; Get-Content .env | ForEach-Object { if ($_ -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { $config[$matches[1]]=$matches[2] } }
  if ($config['POSTGRES_DB'] -and $config['POSTGRES_DB'] -ne 'grp_dev') { throw 'POSTGRES_DB in .env must be grp_dev.' }
  if ($env:POSTGRES_DB -and $env:POSTGRES_DB -ne 'grp_dev') { throw 'POSTGRES_DB environment override must be grp_dev.' }
  foreach ($name in @('POSTGRES_ADMIN_PASSWORD','MIGRATION_DB_PASSWORD','APP_DB_PASSWORD')) { if (-not $config[$name] -or $config[$name] -eq 'change-me-local-only') { throw "Set a local value for $name in .env." } }
  $port=if ($config['POSTGRES_HOST_PORT']) {$config['POSTGRES_HOST_PORT']} else {'55435'}
  if ($port -notmatch '^\d+$' -or [int]$port -lt 1 -or [int]$port -gt 65535) { throw 'Invalid local PostgreSQL port.' }
  if ($env:POSTGRES_HOST_PORT -and $env:POSTGRES_HOST_PORT -ne $port) { throw 'POSTGRES_HOST_PORT environment override must match .env.' }
  if (($config['POSTGRES_ADMIN_USER'] -and $config['POSTGRES_ADMIN_USER'] -ne 'grp_admin') -or ($env:POSTGRES_ADMIN_USER -and $env:POSTGRES_ADMIN_USER -ne 'grp_admin')) { throw 'POSTGRES_ADMIN_USER must be grp_admin.' }
  $running=@(docker compose ps -q postgres)
  if ($LASTEXITCODE -ne 0) { throw 'Could not inspect local PostgreSQL.' }
  if ($running.Count -eq 0) {
    docker compose up -d postgres
    if ($LASTEXITCODE -ne 0) { throw 'Could not start local PostgreSQL.' }
  }
  $id=& (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $port -ExpectedProject $Project
  $exists=docker exec $id psql -U grp_admin -d postgres -X -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_database WHERE datname='grp_dev'"
  if ($LASTEXITCODE -ne 0) { throw 'Could not inspect local target.' }
  if ($exists.Trim() -eq '0') {
    if ($Action -ne 'init') { throw 'grp_dev does not exist.' }
    docker exec $id psql -U grp_admin -d postgres -X -v ON_ERROR_STOP=1 -c 'CREATE DATABASE grp_dev OWNER grp_migration'
    if ($LASTEXITCODE -ne 0) { throw 'Could not create grp_dev.' }
  } elseif ($exists.Trim() -ne '1') { throw 'Unexpected database inspection result.' }
  $owner=docker exec $id psql -U grp_admin -d postgres -X -At -v ON_ERROR_STOP=1 -c "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname='grp_dev'"
  if ($LASTEXITCODE -ne 0 -or $owner.Trim() -ne 'grp_migration') { throw 'The grp_dev database must be owned by grp_migration; no migration was run.' }
  $ledger=docker exec $id psql -U grp_admin -d grp_dev -X -At -v ON_ERROR_STOP=1 -c "SELECT to_regclass('public.databasechangelog') IS NOT NULL"
  if ($LASTEXITCODE -ne 0) { throw 'Could not inspect target migration history.' }
  if ($ledger.Trim() -eq 't') {
    $history=docker exec $id psql -U grp_admin -d grp_dev -X -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM public.databasechangelog WHERE id='consolidated-initial-schema-v2' AND author='grp-db'"
    if ($LASTEXITCODE -ne 0 -or $history.Trim() -ne '1') { throw 'Target migration history does not match this baseline.' }
  } else {
    $objects=docker exec $id psql -U grp_admin -d grp_dev -X -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%' AND c.relkind IN ('r','p','v','m','S')"
    if ($LASTEXITCODE -ne 0 -or $objects.Trim() -ne '0') { throw 'Target is not empty and has no recognized migration history.' }
  }
  $args=@('compose','--profile','tools','run','--rm','--no-deps','-e','LIQUIBASE_COMMAND_URL=jdbc:postgresql://postgres:5432/grp_dev','-e','LIQUIBASE_COMMAND_CHANGELOG_FILE=changelog/db.changelog-master.yaml','-e','LIQUIBASE_LIQUIBASE_SCHEMA_NAME=public','liquibase')
  & docker @args validate
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase validate failed.' }
  if ($Action -eq 'init') { & docker @args update; if ($LASTEXITCODE -ne 0) { throw 'Liquibase update failed.' } }
  else { & docker @args status; if ($LASTEXITCODE -ne 0) { throw 'Liquibase status failed.' } }
  $env:PGPASSWORD=$config['MIGRATION_DB_PASSWORD']
  $env:GRP_MIGRATION_DSN="host=127.0.0.1 port=$port dbname=grp_dev user=grp_migration"
  if ($Action -eq 'init') {
    python scripts/bootstrap-admin.py; if ($LASTEXITCODE -ne 0) { throw 'Administrator bootstrap failed.' }
    python scripts/init-checkpoints.py; if ($LASTEXITCODE -ne 0) { throw 'Checkpoint setup failed.' }
  }
  python scripts/validate-seed.py; if ($LASTEXITCODE -ne 0) { throw 'Seed validation failed.' }
} finally { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue; Pop-Location }
