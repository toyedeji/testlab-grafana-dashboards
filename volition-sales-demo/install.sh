#!/usr/bin/env bash
# Installs the Volition "Data Insights & Dashboards" demo next to an existing Grafana:
#   1. starts a small PostgreSQL container loaded with fictional sample sales data
#   2. adds it to Grafana as a data source (read-only login)
#   3. imports the "Harbor & Pine Coffee Co. · Sales Insights" dashboard
# Safe to re-run: it updates the data source and dashboard in place.
#
# Options (environment variables):
#   GRAFANA_URL      Grafana address as seen from this machine (default http://localhost:3000)
#   GRAFANA_TOKEN    a Grafana service-account token; if unset you are asked for a Grafana admin login
#   DEMO_DB_HOST     address Grafana uses to reach the database (default: this machine's first IP)
#   DEMO_DB_PORT     port to publish the database on (default 5433)
set -euo pipefail
cd "$(dirname "$0")"

GRAFANA_URL="${GRAFANA_URL:-http://localhost:3000}"
DEMO_DB_PORT="${DEMO_DB_PORT:-5433}"
DEMO_DB_HOST="${DEMO_DB_HOST:-$(hostname -I | awk '{print $1}')}"
DS_UID="harbor-pine-demo"
DASH_FILE="grafana/harbor-pine-dashboard.json"

say() { printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null || die "docker is not installed on this machine."
docker compose version >/dev/null 2>&1 || die "the docker compose plugin is not installed."
command -v curl >/dev/null || die "curl is not installed."

# ── 1. Passwords for the demo database (generated once, kept in .env) ───────
if [ ! -f .env ]; then
  say "Creating random passwords for the demo database (.env)"
  gen() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 24; }
  umask 077
  printf 'DEMO_ADMIN_PASSWORD=%s\nDEMO_READER_PASSWORD=%s\nDEMO_DB_PORT=%s\n' "$(gen)" "$(gen)" "$DEMO_DB_PORT" > .env
fi
set -a; . ./.env; set +a

# ── 2. Start the database ────────────────────────────────────────────────────
say "Starting the sample database (first start loads ~340,000 rows, about a minute)"
docker compose up -d
for i in $(seq 1 300); do
  N=$(docker compose exec -T -e PGPASSWORD="$DEMO_ADMIN_PASSWORD" harbor-pine-db psql -h 127.0.0.1 -U demo_admin -d harborpine -Atc "SELECT count(*) FROM sales" 2>/dev/null | tr -dc '0-9')
  if [ "${N:-0}" -gt 0 ]; then
    break
  fi
  sleep 2
  [ "$i" = 300 ] && die "the database did not become ready. Check: docker compose logs harbor-pine-db"
done
ROWS=$(docker compose exec -T -e PGPASSWORD="$DEMO_ADMIN_PASSWORD" harbor-pine-db psql -h 127.0.0.1 -U demo_admin -d harborpine -Atc "SELECT count(*) FROM sales")
echo "    Loaded $ROWS sales rows."

# ── 3. Grafana login ─────────────────────────────────────────────────────────
curl -fsS "$GRAFANA_URL/api/health" >/dev/null || die "can't reach Grafana at $GRAFANA_URL (set GRAFANA_URL)."
if [ -n "${GRAFANA_TOKEN:-}" ]; then
  AUTH=(-H "Authorization: Bearer $GRAFANA_TOKEN")
else
  say "Grafana admin login (used only for this install, not saved)"
  read -rp "    Grafana username [admin]: " GUSER; GUSER="${GUSER:-admin}"
  read -rsp "    Grafana password: " GPASS; echo
  AUTH=(-u "$GUSER:$GPASS")
fi
api() { curl -sS -o /tmp/harbor-api.out -w '%{http_code}' "${AUTH[@]}" -H 'Content-Type: application/json' "$@"; }
code=$(api "$GRAFANA_URL/api/user") || true
[ "$code" = 200 ] || die "Grafana rejected the login (HTTP $code)."

# ── 4. Data source ───────────────────────────────────────────────────────────
ds_json() {
  cat <<JSON
{"name":"Harbor & Pine (sample data)","uid":"$DS_UID","type":"$1","access":"proxy",
 "url":"$DEMO_DB_HOST:$DEMO_DB_PORT","user":"grafana_reader","database":"harborpine","isDefault":false,
 "jsonData":{"database":"harborpine","sslmode":"disable","postgresVersion":1600,"timescaledb":false,"maxOpenConns":10},
 "secureJsonData":{"password":"$DEMO_READER_PASSWORD"}}
JSON
}
say "Adding the data source to Grafana (Grafana connects to $DEMO_DB_HOST:$DEMO_DB_PORT)"
DS_TYPE=""
for t in grafana-postgresql-datasource postgres; do
  if [ "$(api "$GRAFANA_URL/api/datasources/uid/$DS_UID")" = 200 ]; then
    code=$(api -X PUT "$GRAFANA_URL/api/datasources/uid/$DS_UID" --data-binary "$(ds_json "$t")")
  else
    code=$(api -X POST "$GRAFANA_URL/api/datasources" --data-binary "$(ds_json "$t")")
  fi
  if [ "$code" = 200 ]; then DS_TYPE="$t"; break; fi
done
[ -n "$DS_TYPE" ] || die "Grafana would not create the data source: $(cat /tmp/harbor-api.out)"
code=$(api "$GRAFANA_URL/api/datasources/uid/$DS_UID/health") || true
if [ "$code" = 200 ]; then echo "    Data source connected."
else echo "    Warning: Grafana could not reach the database yet ($(cat /tmp/harbor-api.out)). If this persists, re-run with DEMO_DB_HOST set to an address Grafana can reach."; fi

# ── 5. Dashboard ─────────────────────────────────────────────────────────────
say "Importing the dashboard"
{
  printf '{"overwrite":true,"message":"Volition demo install","dashboard":'
  sed "s/\"grafana-postgresql-datasource\"/\"$DS_TYPE\"/g" "$DASH_FILE"
  printf '}'
} > /tmp/harbor-dashboard-payload.json
code=$(api -X POST "$GRAFANA_URL/api/dashboards/db" --data-binary @/tmp/harbor-dashboard-payload.json)
[ "$code" = 200 ] || die "dashboard import failed (HTTP $code): $(cat /tmp/harbor-api.out)"
URL_PATH=$(sed -n 's/.*"url" *: *"\([^"]*\)".*/\1/p' /tmp/harbor-api.out)
rm -f /tmp/harbor-api.out /tmp/harbor-dashboard-payload.json

say "Done. Open: ${GRAFANA_URL%/}${URL_PATH}"
