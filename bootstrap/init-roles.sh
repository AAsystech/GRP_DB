#!/bin/sh
set -eu
: "${POSTGRES_DB:=grp_dev}"
: "${APP_DB_PASSWORD:?Set APP_DB_PASSWORD in the local .env file}"
: "${MIGRATION_DB_PASSWORD:?Set MIGRATION_DB_PASSWORD in the local .env file}"
psql --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  --set=app_password="$APP_DB_PASSWORD" \
  --set=migration_password="$MIGRATION_DB_PASSWORD" <<'SQL'
CREATE ROLE grp_migration LOGIN PASSWORD :'migration_password';
CREATE ROLE grp_app LOGIN PASSWORD :'app_password';
CREATE SCHEMA grp AUTHORIZATION grp_migration;
CREATE SCHEMA liquibase AUTHORIZATION grp_migration;
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;
SELECT format('GRANT CONNECT ON DATABASE %I TO grp_app', current_database()) \gexec
GRANT USAGE ON SCHEMA grp TO grp_app;
SQL
