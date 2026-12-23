# Volition Data Insights & Dashboards: Grafana demo

A ready-to-run demo of the **Data Insights & Dashboards** service on volitiontech.com: a raw data source is loaded into a database, connected to Grafana, and turned into an interactive dashboard you can slice any way you like.

**All data is fictional.** Harbor & Pine Coffee Co. is a made-up company with five Maryland locations and about 194,000 orders (338,000 line items) from Jan 2025 to Dec 22, 2026.

## What the dashboard shows

- **At a glance:** revenue, orders, average order value, gross margin, returning/loyalty share and units sold, each with % change against the previous period of the same length.
- **Slice it any way:** a **Break down by** picker (location, channel, category, product, customer type, marketing source) and a **Measure** picker (revenue, orders, units sold, gross profit) re-slice the main trend chart and the share donut.
- **Filter everything:** multi-select filters for location, channel, category, customer type and marketing source, plus Grafana's time picker.
- **Breakdowns:** by category, channel mix over time, and where new customers come from.
- **Patterns:** an hour-by-day heat table showing when customers buy, and a map of locations sized by the chosen measure.
- **Drill down:** click a location or product category in the tables to filter the whole dashboard to it.
- **Raw data explorer:** the latest 200 line items that match your filters.

## Install (on the machine that runs Grafana, e.g. CT 103)

Needs Docker with the compose plugin, and curl.

```bash
git clone -b volition-sales-demo https://github.com/toyedeji/testlab-grafana-dashboards.git
cd testlab-grafana-dashboards/volition-sales-demo
bash install.sh
```

The script starts the sample database (port 5433), asks for your Grafana admin login (used for the install only, not saved), adds a read-only data source and imports the dashboard. It prints the dashboard link at the end. Re-running it is safe.

Options: `GRAFANA_URL` (default `http://localhost:3000`), `GRAFANA_TOKEN` (service-account token instead of a login), `DEMO_DB_HOST` (address Grafana uses to reach the database; defaults to this machine's first IP), `DEMO_DB_PORT` (default 5433).

To remove everything: `bash uninstall.sh`.

## Files

| File | What it is |
|---|---|
| `install.sh` / `uninstall.sh` | One-command install and removal |
| `docker-compose.yml` | The PostgreSQL 16 container holding the sample data |
| `db/init/` | Table setup, read-only `grafana_reader` login, compressed data |
| `grafana/harbor-pine-dashboard.json` | The dashboard |
| `generate_data.py` | Creates the fictional data (`python3 generate_data.py`) |
| `build_dashboard.py` | Builds the dashboard JSON |
| `test_queries.py` | Runs every dashboard query against the database with many filter combinations |

## Using your own data instead

Load any table into the database (or point Grafana at your existing database), then change the column names in `build_dashboard.py` and rebuild. The filters, pickers and drill-downs work the same way on any data with dates, categories and amounts.
