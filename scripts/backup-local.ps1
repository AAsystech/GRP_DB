param([Parameter(Mandatory)][string]$ContainerId)
$ErrorActionPreference = 'Stop'
$backupDirectory = Join-Path (Get-Location).Path '.tmp/backups'
New-Item -ItemType Directory -Force -Path $backupDirectory | Out-Null
$tag = [guid]::NewGuid().ToString('N')
$containerBackup = "/tmp/grp-local-backup-$tag.dump"
$containerVerify = "/tmp/grp-local-verify-$tag.dump"
$backupFile = Join-Path $backupDirectory "grp-dev-$tag.dump"
$verifyDb = 'grp_restore_test_' + $tag.Substring(0, 12)
$created = $false
try {
  $result = docker compose exec -T postgres pg_dump -U grp_admin -d grp_dev --format=custom --file=$containerBackup 2>&1
  if ($LASTEXITCODE -ne 0) { throw 'Local backup creation failed; migration was not run.' }
  $result = docker cp "${ContainerId}:${containerBackup}" $backupFile 2>&1
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $backupFile -PathType Leaf)) { throw 'Local backup copy failed; migration was not run.' }
  $result = docker cp $backupFile "${ContainerId}:${containerVerify}" 2>&1
  if ($LASTEXITCODE -ne 0) { throw 'Backup verification copy failed; migration was not run.' }
  $result = docker compose exec -T postgres createdb -U grp_admin --template=template0 $verifyDb 2>&1
  if ($LASTEXITCODE -ne 0) { throw 'Could not create isolated restore-verification database.' }
  $created = $true
  $result = docker compose exec -T postgres pg_restore -U grp_admin --exit-on-error --dbname=$verifyDb $containerVerify 2>&1
  if ($LASTEXITCODE -ne 0) { throw 'Backup restore verification failed; migration was not run.' }
  Write-Host "Verified local backup saved to $backupFile"
} finally {
  if ($created) {
    $result = docker compose exec -T postgres dropdb -U grp_admin --if-exists $verifyDb 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Warning 'Could not remove isolated restore-verification database.' }
  }
  $result = docker compose exec -T postgres rm -f -- $containerBackup $containerVerify 2>&1
}
if (Test-Path -LiteralPath $backupFile -PathType Leaf) { return [IO.Path]::GetFullPath($backupFile) }
