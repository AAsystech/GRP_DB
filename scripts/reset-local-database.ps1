param(
  [Parameter(Mandatory)][string]$ContainerId,
  [Parameter(Mandatory)][string]$ExpectedPort,
  [Parameter(Mandatory)][string]$Project
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if ($Project -ne 'grp-ready' -or $ExpectedPort -notmatch '^\d+$' -or $ContainerId -notmatch '^[0-9a-f]{12,64}$') {
  throw 'Reset target is outside the approved local GRP database.'
}
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$lock = $null
$backupFile = $null
$originalConnectionLimit = $null
$resetStarted = $false
$resetCompleted = $false
$tag = [guid]::NewGuid().ToString('N')
$containerRestore = "/tmp/grp-local-recovery-$tag.dump"
try {
  $lockPath = Join-Path $root '.tmp/migration.lock'
  try { $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
  catch { throw 'Another local migration or reset is already running.' }

  $confirmedContainer = & (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $ExpectedPort -ExpectedProject $Project
  if ($confirmedContainer -ne $ContainerId) { throw 'The local PostgreSQL container changed during reset preparation.' }
  $preflight = docker compose exec -T postgres psql -U grp_admin -d postgres -At -v ON_ERROR_STOP=1 -c "SELECT r.rolsuper::text || ',' || d.datconnlimit::text || ',' || pg_get_userbyid(d.datdba) FROM pg_roles r CROSS JOIN pg_database d WHERE r.rolname=current_user AND d.datname='grp_dev'"
  # PostgreSQL renders boolean::text as "true"; accept both canonical
  # textual forms for portability across driver/query output modes.
  if ($LASTEXITCODE -ne 0 -or $preflight.Trim() -notmatch '^(?:t|true),-?\d+,grp_admin$') {
    throw 'Reset requires the verified grp_admin local database owner and a superuser recovery account.'
  }
  $originalConnectionLimit = [int](($preflight.Trim() -split ',')[1])
  $unexpected = docker compose exec -T postgres psql -U grp_admin -d postgres -At -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity WHERE datname='grp_dev' AND usename NOT IN ('grp_admin','grp_migration','grp_app')"
  if ($LASTEXITCODE -ne 0 -or $unexpected.Trim() -ne '0') { throw 'Unexpected database clients are connected; local reset stopped before backup.' }

  $quiesce = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'ALTER DATABASE grp_dev CONNECTION LIMIT 0'
  if ($LASTEXITCODE -ne 0) { throw 'Could not stop local application database writes.' }
  $terminate = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='grp_dev' AND pid <> pg_backend_pid()"
  if ($LASTEXITCODE -ne 0) { throw 'Could not stop local application database sessions.' }

  $backupFile = & (Join-Path $PSScriptRoot 'backup-local.ps1') -ContainerId $ContainerId
  if ($LASTEXITCODE -ne 0 -or -not $backupFile -or -not (Test-Path -LiteralPath $backupFile -PathType Leaf)) {
    throw 'Pre-reset database backup and restore verification failed.'
  }

  $confirmedContainer = & (Join-Path $PSScriptRoot 'assert-local-target.ps1') -ExpectedPort $ExpectedPort -ExpectedProject $Project
  if ($confirmedContainer -ne $ContainerId) { throw 'The local database target changed after backup verification.' }

  $drop = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'DROP DATABASE grp_dev WITH (FORCE)'
  if ($LASTEXITCODE -ne 0) { throw 'Could not reset the approved local grp_dev database.' }
  $resetStarted = $true
  $create = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'CREATE DATABASE grp_dev OWNER grp_admin'
  if ($LASTEXITCODE -ne 0) { throw 'Could not recreate the approved local grp_dev database.' }
  $prepare = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "REVOKE ALL PRIVILEGES ON DATABASE grp_dev FROM PUBLIC; GRANT CONNECT ON DATABASE grp_dev TO grp_admin, grp_migration; GRANT CREATE, TEMP ON DATABASE grp_dev TO grp_migration;"
  if ($LASTEXITCODE -ne 0) { throw 'Could not configure the rebuilt local database roles.' }
  $schema = docker compose exec -T postgres psql -U grp_admin -d grp_dev -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT USAGE ON SCHEMA grp TO grp_app;'
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the baseline schemas and extensions.' }

  docker compose --profile tools run --rm liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase initialization failed during local reset.' }
  docker compose --profile tools run --rm liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Liquibase validation failed during local reset.' }
  python scripts/apply-consolidated-seed.py --project $Project
  if ($LASTEXITCODE -ne 0) { throw 'The consolidated seed failed during local reset.' }
  python scripts/apply-consolidated-seed.py --project $Project
  if ($LASTEXITCODE -ne 0) { throw 'Repeated consolidated seed verification failed during local reset.' }
  docker compose --profile tools run --rm liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Repeated Liquibase initialization failed during local reset.' }

  $verify = docker compose exec -T postgres psql -U grp_admin -d grp_dev -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM liquibase.databasechangelog) || ',' || (SELECT count(*) FROM grp.org_units) || ',' || (SELECT count(*) FROM grp.users) || ',' || (SELECT count(*) FROM grp.staff_profiles) || ',' || (SELECT count(*) FROM grp.application_roles) || ',' || (SELECT count(*) FROM grp.user_application_role_grants) || ',' || (SELECT count(*) FROM grp.local_seed_runs)"
  if ($LASTEXITCODE -ne 0 -or $verify.Trim() -ne '31,118133,352,126,4,0,1') {
    throw 'Post-reset schema, seed, or authorization verification failed.'
  }
  $revokeMigrationPrivileges = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'REVOKE CREATE, TEMP ON DATABASE grp_dev FROM grp_migration'
  if ($LASTEXITCODE -ne 0) { throw 'Could not revoke temporary migration database privileges.' }
  $grantApp = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'GRANT CONNECT ON DATABASE grp_dev TO grp_app'
  if ($LASTEXITCODE -ne 0) { throw 'Could not safely enable the rebuilt database for the application.' }
  $enableConnections = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'ALTER DATABASE grp_dev CONNECTION LIMIT -1'
  if ($LASTEXITCODE -ne 0) { throw 'Could not safely enable the rebuilt database for the application.' }
  $resetCompleted = $true
  Write-Host "Local grp_dev reset and initialization succeeded. Backup retained at $backupFile"
}
catch {
  $failure = $_.Exception.Message
  if ($originalConnectionLimit -ne $null) {
    if ($resetStarted -and $backupFile -and (Test-Path -LiteralPath $backupFile -PathType Leaf) -and -not $resetCompleted) {
      try {
        $dropFailed = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'DROP DATABASE IF EXISTS grp_dev WITH (FORCE)'
        if ($LASTEXITCODE -ne 0) { throw 'drop failed' }
        $createFailed = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'CREATE DATABASE grp_dev OWNER grp_admin'
        if ($LASTEXITCODE -ne 0) { throw 'create failed' }
        $aclFailed = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c 'REVOKE ALL PRIVILEGES ON DATABASE grp_dev FROM PUBLIC; GRANT CONNECT ON DATABASE grp_dev TO grp_admin'
        if ($LASTEXITCODE -ne 0) { throw 'recovery permissions failed' }
        docker cp $backupFile "${ContainerId}:$containerRestore" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'backup copy failed' }
        docker compose exec -T postgres pg_restore -U grp_admin --exit-on-error --dbname=grp_dev $containerRestore
        if ($LASTEXITCODE -ne 0) { throw 'backup restore failed' }
        $restoreAccess = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "GRANT CONNECT ON DATABASE grp_dev TO grp_app, grp_migration; ALTER DATABASE grp_dev CONNECTION LIMIT $originalConnectionLimit;"
        if ($LASTEXITCODE -ne 0) { throw 'application access recovery failed' }
        throw "Local reset failed; the verified pre-reset database was restored. Backup retained at $backupFile. Cause: $failure"
      }
      catch {
        if ($_.Exception.Message -like 'Local reset failed; the verified pre-reset database was restored.*') { throw }
        throw "Local reset failed after the database was recreated, and automatic recovery did not complete. The verified backup remains at $backupFile. Cause: $failure"
      }
    }
    else {
      $restoreLimit = docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "ALTER DATABASE grp_dev CONNECTION LIMIT $originalConnectionLimit"
      if ($LASTEXITCODE -ne 0) { throw "Local reset stopped before database replacement, but the original connection limit could not be restored. Cause: $failure" }
    }
  }
  throw "Local database reset failed safely. Cause: $failure"
}
finally {
  docker compose exec -T postgres rm -f -- $containerRestore 2>&1 | Out-Null
  if ($lock) { $lock.Dispose() }
  Pop-Location
}
