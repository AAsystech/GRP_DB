$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$dbName = 'grp_upgrade_test_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
$created = $false
try {
  & .\scripts\local-db.ps1 -Action start
  if ($LASTEXITCODE -ne 0) { throw 'Could not start local PostgreSQL.' }
  python scripts/derive_portable_baseline.py --output .tmp/portable-baseline.sql
  if ($LASTEXITCODE -ne 0) { throw 'Approved baseline verification failed.' }
  python scripts/verify-seed.py
  if ($LASTEXITCODE -ne 0) { throw 'Private consolidated seed verification failed.' }

  docker compose exec -T postgres createdb -U grp_admin $dbName
  if ($LASTEXITCODE -ne 0) { throw 'Could not create disposable populated-upgrade database.' }
  $created = $true
  docker compose exec -T postgres psql -U grp_admin -d postgres -v ON_ERROR_STOP=1 -c "REVOKE ALL ON DATABASE $dbName FROM PUBLIC; GRANT CONNECT ON DATABASE $dbName TO grp_admin,grp_migration; GRANT CREATE,TEMP ON DATABASE $dbName TO grp_migration"
  if ($LASTEXITCODE -ne 0) { throw 'Could not configure the disposable database roles.' }
  docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA grp AUTHORIZATION grp_migration; CREATE SCHEMA liquibase AUTHORIZATION grp_migration; CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public; CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public; GRANT USAGE ON SCHEMA grp TO grp_app;'
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the disposable database.' }
  $url = 'jdbc:postgresql://postgres:5432/' + $dbName + '?currentSchema=grp'

  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update-count --count=34
  if ($LASTEXITCODE -ne 0) { throw 'Could not install the populated pre-GRP-026 schema.' }
  $fixture = @'
BEGIN;
SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000026',true);
INSERT INTO grp.users(user_id,first_name,last_name,user_type,is_active,is_verified,account_state)
OVERRIDING SYSTEM VALUE VALUES(999999999,'Persistent','UpgradeFixture','2',false,false,'PENDING');
INSERT INTO grp.staff_profiles(user_id,employee_number,designation,employment_status)
VALUES(999999999,'UPGRADE-FIXTURE','Fixture designation','PENDING');
INSERT INTO grp.legacy_source_user_map(source_system,source_user_id,local_user_id,source_is_active,source_fingerprint)
VALUES('upgrade-test',999999999,999999999,false,digest('synthetic-fixture','sha256'));
COMMIT;
'@
  $fixture | docker compose exec -T postgres psql -U grp_admin -d $dbName -v ON_ERROR_STOP=1
  if ($LASTEXITCODE -ne 0) { throw 'Could not prepare synthetic populated legacy records.' }

  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase update
  if ($LASTEXITCODE -ne 0) { throw 'Populated GRP-026 upgrade failed.' }
  docker compose --profile tools run --rm liquibase --changelog-file changelog/db.changelog-master.yaml --url $url --liquibase-schema-name liquibase validate
  if ($LASTEXITCODE -ne 0) { throw 'Populated Liquibase validation failed.' }
  $beforeSeed = docker compose exec -T postgres psql -U grp_admin -d $dbName -At -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM liquibase.databasechangelog)||','||(SELECT count(*) FROM grp.users WHERE user_id=999999999)||','||(SELECT count(*) FROM grp.staff_profiles WHERE user_id=999999999 AND employee_number='UPGRADE-FIXTURE')||','||(SELECT count(*) FROM grp.legacy_source_user_map WHERE source_system='upgrade-test' AND source_is_verified IS NULL)"
  if ($LASTEXITCODE -ne 0 -or $beforeSeed.Trim() -ne '36,1,1,1') { throw 'Populated upgrade did not preserve existing identity and staff records.' }

  Write-Host 'Populated GRP-026/027 upgrade preserved pre-existing user, staff-profile, and legacy-map rows while adding the new reconciliation and geography schema.'
} finally {
  if ($created) { docker compose exec -T postgres dropdb -U grp_admin --if-exists $dbName | Out-Null }
  Pop-Location
}
