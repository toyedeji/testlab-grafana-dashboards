#!/usr/bin/env bash
# Removes the Volition demo: the dashboard, the data source and the sample database.
set -euo pipefail
cd "$(dirname "$0")"
GRAFANA_URL="${GRAFANA_URL:-http://localhost:3000}"
if [ -n "${GRAFANA_TOKEN:-}" ]; then AUTH=(-H "Authorization: Bearer $GRAFANA_TOKEN")
else
  read -rp "Grafana username [admin]: " GUSER; GUSER="${GUSER:-admin}"
  read -rsp "Grafana password: " GPASS; echo
  AUTH=(-u "$GUSER:$GPASS")
fi
curl -sS -o /dev/null "${AUTH[@]}" -X DELETE "$GRAFANA_URL/api/dashboards/uid/volition-data-demo" || true
curl -sS -o /dev/null "${AUTH[@]}" -X DELETE "$GRAFANA_URL/api/datasources/uid/harbor-pine-demo" || true
docker compose down -v
echo "Removed the demo dashboard, data source and database."
