#!/bin/sh
set -eu
: "${POSTGRES_DB:=grp_dev}"
[ "$POSTGRES_DB" = "grp_dev" ] || { echo 'POSTGRES_DB must be grp_dev.' >&2; exit 1; }
: "${APP_DB_PASSWORD:?Set APP_DB_PASSWORD in the local .env file}"
: "${MIGRATION_DB_PASSWORD:?Set MIGRATION_DB_PASSWORD in the local .env file}"
psql --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  --set=db_name="$POSTGRES_DB" \
  --set=app_password="$APP_DB_PASSWORD" \
  --set=migration_password="$MIGRATION_DB_PASSWORD" <<'SQL'
CREATE ROLE grp_migration LOGIN PASSWORD :'migration_password';
CREATE ROLE grp_app LOGIN PASSWORD :'app_password';
ALTER DATABASE :"db_name" OWNER TO grp_migration;
SQL
