$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
$project = 'grpprovisiontest' + [guid]::NewGuid().ToString('N').Substring(0, 12)
if ($project -notmatch '^grpprovisiontest[0-9a-f]{12}$') { throw 'Invalid disposable project name.' }
$names = @('COMPOSE_PROJECT_NAME','COMPOSE_FILE','POSTGRES_HOST_PORT','POSTGRES_DB','POSTGRES_ADMIN_USER','POSTGRES_ADMIN_PASSWORD','APP_DB_PASSWORD','MIGRATION_DB_PASSWORD')
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$listener.Start()
$port = $listener.LocalEndpoint.Port
$listener.Stop()
Push-Location $root
try {
  $env:COMPOSE_PROJECT_NAME = $project
  $env:COMPOSE_FILE = $null
  $env:POSTGRES_HOST_PORT = "$port"
  $env:POSTGRES_DB = 'grp_dev'
  $env:POSTGRES_ADMIN_USER = 'grp_admin'
  $env:POSTGRES_ADMIN_PASSWORD = 'synthetic-admin-only'
  $env:APP_DB_PASSWORD = 'synthetic-app-only'
  $env:MIGRATION_DB_PASSWORD = 'synthetic-migration-only'
  & .\scripts\local-db.ps1 -Action migrate -Project $project
  if ($LASTEXITCODE -ne 0) { throw 'Fresh disposable provisioning failed.' }
  $freshPrivilege = docker compose exec -T postgres psql -U grp_admin -d grp_dev -At -v ON_ERROR_STOP=1 -c "SELECT has_database_privilege('grp_migration','grp_dev','CREATE')"
  if ($LASTEXITCODE -ne 0 -or $freshPrivilege.Trim() -ne 'f') { throw 'Fresh provisioning did not revoke temporary CREATE privilege.' }
  $sql = @'
BEGIN;
SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000004',true);
INSERT INTO grp.users(first_name,last_name) VALUES ('Provisioning','Synthetic');
COMMIT;
REVOKE CREATE ON DATABASE grp_dev FROM grp_migration;
'@
  $sql | docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1
  if ($LASTEXITCODE -ne 0) { throw 'Disposable existing-database setup failed.' }
  & .\scripts\local-db.ps1 -Action migrate -Project $project
  if ($LASTEXITCODE -ne 0) { throw 'Existing disposable provisioning failed.' }
  $result = docker compose exec -T postgres psql -U grp_admin -d grp_dev -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM grp.users WHERE first_name='Provisioning' AND last_name='Synthetic') || ',' || has_database_privilege('grp_migration','grp_dev','CREATE')"
  if ($LASTEXITCODE -ne 0 -or $result.Trim() -ne '1,false') { throw 'Disposable provisioning did not preserve data and revoke temporary privilege.' }
  Write-Host 'Fresh and existing-volume local provisioning passed; temporary CREATE privilege revoked.'
} finally {
  if ($env:COMPOSE_PROJECT_NAME -eq $project -and $project -match '^grpprovisiontest[0-9a-f]{12}$') {
    docker compose down --volumes --remove-orphans | Out-Null
  }
  Pop-Location
  foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
}
