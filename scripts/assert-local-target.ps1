param([Parameter(Mandatory)][string]$ExpectedPort, [Parameter(Mandatory)][string]$ExpectedProject)
$ErrorActionPreference = 'Stop'
$containerId = @(docker compose ps -q postgres)
if ($LASTEXITCODE -ne 0 -or $containerId.Count -ne 1 -or $containerId[0] -notmatch '^[0-9a-f]{12,64}$') { throw 'Expected exactly one local PostgreSQL Compose container.' }
$id = $containerId[0]
$healthy = $false
for ($attempt = 0; $attempt -lt 60; $attempt++) {
  $health = docker inspect --format '{{.State.Health.Status}}' $id
  if ($LASTEXITCODE -ne 0) { throw 'Could not inspect PostgreSQL health.' }
  if ($health.Trim() -eq 'healthy') { $healthy = $true; break }
  if ($health.Trim() -eq 'unhealthy') { throw 'Local PostgreSQL is unhealthy.' }
  Start-Sleep -Milliseconds 500
}
if (-not $healthy) { throw 'Local PostgreSQL did not become healthy.' }
$labels = (docker inspect --format '{{json .Config.Labels}}' $id) | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or [IO.Path]::GetFullPath($labels.'com.docker.compose.project.working_dir') -ne [IO.Path]::GetFullPath((Get-Location).Path)) { throw 'PostgreSQL container does not belong to this workspace.' }
$project = $labels.'com.docker.compose.project'
if ($LASTEXITCODE -ne 0 -or $project -ne $ExpectedProject) { throw 'Unexpected PostgreSQL Compose project.' }
$containerName = docker inspect --format '{{.Name}}' $id
if ($LASTEXITCODE -ne 0 -or $containerName.Trim().TrimStart('/') -ne "${project}-postgres-1") { throw 'Unexpected PostgreSQL container name.' }
$mounts = (docker inspect --format '{{json .Mounts}}' $id) | ConvertFrom-Json
$volume = @($mounts | Where-Object { $_.Destination -eq '/var/lib/postgresql/data' -and $_.Type -eq 'volume' })
if ($volume.Count -ne 1) { throw 'Expected exactly one PostgreSQL data volume.' }
$volume = $volume[0].Name
if ($LASTEXITCODE -ne 0 -or $volume -ne "${project}_grp_pgdata") { throw 'PostgreSQL data is not on the expected Compose volume.' }
$port = @(docker port $id 5432/tcp)
if ($LASTEXITCODE -ne 0 -or $port.Count -ne 1 -or $port[0].Trim() -ne "127.0.0.1:$ExpectedPort") { throw 'PostgreSQL is not bound to the expected loopback port.' }
$identity = $null
for ($attempt = 0; $attempt -lt 60; $attempt++) {
  $identity = docker compose exec -T postgres psql -U grp_admin -d postgres -At -v ON_ERROR_STOP=1 -c "SELECT current_database() || ',' || current_user" 2>$null
  if ($LASTEXITCODE -eq 0) {
    if ($identity.Trim() -ne 'postgres,grp_admin') { throw 'Unexpected local maintenance database identity.' }
    break
  }
  Start-Sleep -Milliseconds 500
}
if ($LASTEXITCODE -ne 0 -or -not $identity -or $identity.Trim() -ne 'postgres,grp_admin') { throw 'Expected local postgres maintenance database and grp_admin provisioning account.' }
return $id
