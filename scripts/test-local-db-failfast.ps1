$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $root '.tmp'))
$fixture = [System.IO.Path]::GetFullPath((Join-Path $tmpRoot ('local-db-failfast-' + [guid]::NewGuid().ToString('N'))))
if (-not $fixture.StartsWith($tmpRoot + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
  throw 'Fail-fast test fixture must remain inside GRP_DB/.tmp.'
}
$savedEnvironment = @{}
foreach ($name in @('PATH', 'DOCKER_HOST', 'COMPOSE_FILE', 'COMPOSE_PROJECT_NAME', 'GRP_TEST_DOCKER_LOG', 'GRP_TEST_DOCKER_FAIL', 'GRP_TEST_PYTHON_EXIT', 'GRP_TEST_BACKUP_FAIL')) {
  $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
$dockerLog = Join-Path $fixture 'docker.log'

function Invoke-LocalDbCase([string]$Action, [string]$PythonExit, [string]$DockerFail) {
  $env:GRP_TEST_PYTHON_EXIT = $PythonExit
  $env:GRP_TEST_DOCKER_FAIL = $DockerFail
  Remove-Item -LiteralPath $dockerLog -Force -ErrorAction SilentlyContinue
  $failure = $null
  try {
    & (Join-Path $fixture 'scripts/local-db.ps1') -Action $Action
  } catch {
    $failure = $_.Exception.Message
  }
  [pscustomobject]@{
    Failure = $failure
    DockerCalls = if (Test-Path -LiteralPath $dockerLog) { Get-Content -LiteralPath $dockerLog } else { @() }
  }
}

try {
  New-Item -ItemType Directory -Force -Path (Join-Path $fixture 'scripts'), (Join-Path $fixture '.tmp'), (Join-Path $fixture 'mock-bin') | Out-Null
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'local-db.ps1') -Destination (Join-Path $fixture 'scripts/local-db.ps1')
  Set-Content -LiteralPath (Join-Path $fixture 'scripts/assert-local-target.ps1') -Value "param([string]`$ExpectedPort,[string]`$ExpectedProject); 'synthetic-container'" -Encoding Ascii
  Set-Content -LiteralPath (Join-Path $fixture 'scripts/backup-local.ps1') -Value 'param([string]$ContainerId); if ($env:GRP_TEST_BACKUP_FAIL -eq "1") { throw "Synthetic backup failure" }' -Encoding Ascii
  Set-Content -LiteralPath (Join-Path $fixture 'docker-compose.yml') -Value 'services: {}' -Encoding Ascii
  Set-Content -LiteralPath (Join-Path $fixture '.env') -Value 'POSTGRES_PASSWORD=synthetic-local-test' -Encoding Ascii
  Set-Content -LiteralPath (Join-Path $fixture 'mock-bin/python.cmd') -Encoding Ascii -Value @'
@echo off
if "%GRP_TEST_PYTHON_EXIT%"=="0" (
  > .tmp\portable-baseline.sql echo -- freshly derived test baseline
  exit /b 0
)
exit /b 17
'@
  Set-Content -LiteralPath (Join-Path $fixture 'mock-bin/docker.cmd') -Encoding Ascii -Value @'
@echo off
>> "%GRP_TEST_DOCKER_LOG%" echo %*
if "%1"=="context" if "%2"=="inspect" (
  echo npipe://./pipe/docker_engine
  exit /b 0
)
if "%1"=="compose" if "%4"=="config" (
  echo postgres
  echo liquibase
  exit /b 0
)
if "%1"=="compose" if "%2"=="exec" (
  echo t
  exit /b 0
)
if "%1"=="compose" if "%4"=="run" if not "%GRP_TEST_DOCKER_FAIL%"=="" if "%7"=="%GRP_TEST_DOCKER_FAIL%" exit /b 23
exit /b 0
'@
  $env:PATH = (Join-Path $fixture 'mock-bin') + [System.IO.Path]::PathSeparator + $savedEnvironment['PATH']
  $env:DOCKER_HOST = $null
  $env:COMPOSE_FILE = $null
  $env:COMPOSE_PROJECT_NAME = $null
  $env:GRP_TEST_DOCKER_LOG = $dockerLog

  Set-Content -LiteralPath (Join-Path $fixture '.tmp/portable-baseline.sql') -Value '-- stale generated baseline' -Encoding Ascii
  $deriveFailure = Invoke-LocalDbCase 'migrate' '17' ''
  if ($deriveFailure.Failure -ne 'Portable baseline derivation failed; Liquibase was not run.') {
    throw "Expected a controlled derivation error, got: $($deriveFailure.Failure)"
  }
  if ($deriveFailure.DockerCalls | Where-Object { $_ -match 'run --rm liquibase' }) {
    throw 'Liquibase was invoked after portable baseline derivation failed.'
  }
  if (Test-Path -LiteralPath (Join-Path $fixture '.tmp/portable-baseline.sql')) {
    throw 'The stale portable baseline remained after failed derivation.'
  }

  $env:GRP_TEST_BACKUP_FAIL = '1'
  $backupFailure = Invoke-LocalDbCase 'migrate' '0' ''
  $env:GRP_TEST_BACKUP_FAIL = $null
  if ($backupFailure.Failure -ne 'Synthetic backup failure') { throw 'Backup failure did not stop migration.' }
  if ($backupFailure.DockerCalls | Where-Object { $_ -match 'run --rm liquibase|GRANT CREATE' }) {
    throw 'Migration or privilege grant ran after backup failure.'
  }

  foreach ($case in @(
    @{ Action = 'verify'; Command = 'validate'; Message = 'Liquibase validate failed.' },
    @{ Action = 'preview'; Command = 'update-sql'; Message = 'Liquibase update-sql failed.' },
    @{ Action = 'migrate'; Command = 'update'; Message = 'Liquibase update failed.' }
  )) {
    $liquibaseFailure = Invoke-LocalDbCase $case.Action '0' $case.Command
    if ($liquibaseFailure.Failure -ne $case.Message) {
      throw "Expected '$($case.Message)', got: $($liquibaseFailure.Failure)"
    }
    if (-not ($liquibaseFailure.DockerCalls | Where-Object { $_ -match "run --rm liquibase $([regex]::Escape($case.Command))" })) {
      throw "The controlled Liquibase $($case.Command) failure was not exercised."
    }
  }

  Write-Host 'Baseline and backup failures stopped before migration; validate, update-sql, and update failures returned controlled errors.'
} finally {
  foreach ($name in $savedEnvironment.Keys) {
    [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
  }
  if (Test-Path -LiteralPath $fixture) {
    $resolvedFixture = [System.IO.Path]::GetFullPath($fixture)
    if (-not $resolvedFixture.StartsWith($tmpRoot + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
      throw 'Refusing to remove a fail-fast fixture outside GRP_DB/.tmp.'
    }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
  }
}
