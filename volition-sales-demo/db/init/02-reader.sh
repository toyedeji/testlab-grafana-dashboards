#!/bin/bash
# Read-only login that Grafana uses to query the demo data.
set -e
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-SQL
  CREATE ROLE grafana_reader LOGIN PASSWORD '${DEMO_READER_PASSWORD}';
  GRANT CONNECT ON DATABASE ${POSTGRES_DB} TO grafana_reader;
  GRANT USAGE ON SCHEMA public TO grafana_reader;
  GRANT SELECT ON ALL TABLES IN SCHEMA public TO grafana_reader;
  ALTER ROLE grafana_reader SET timezone = 'America/New_York';
SQL
