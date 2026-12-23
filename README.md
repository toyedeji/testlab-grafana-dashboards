# testlab-grafana-dashboards

Prometheus + Grafana monitoring stack for a three-node Proxmox testlab
plus one cloud VM scraped over a private mesh network, with 6 custom
dashboards ready to import. Includes Alertmanager routing to ntfy for
push notifications.

10 scrape targets across 5 display nodes: the three Proxmox hosts, the
LXC container the stack itself runs in, and the cloud VM.

## Dashboards

| Dashboard | Description |
|---|---|
| Fleet Overview | Single-pane fleet health, per-node table, and trends |
| Node Exporter Full | CPU, memory, disk, network per node |
| Cadvisor Exporter | Container resource usage |
| Pi-hole Exporter | DNS query stats and blocklist metrics |
| Proxmox via Prometheus | VM/CT resource usage via pve-exporter |
| Proxmox HA Cluster Overview | Cluster health and HA state |

## Stack

| Service | Image | Purpose |
|---|---|---|
| Prometheus | prom/prometheus | Metrics collection and storage |
| Grafana | grafana/grafana | Dashboards and visualization |
| Alertmanager | prom/alertmanager | Alert routing |
| Node Exporter | prom/node-exporter | Host metrics |
| cAdvisor | gcr.io/cadvisor | Container metrics |
| Pi-hole Exporter | ekofr/pihole-exporter | Pi-hole metrics |
| pve-exporter | prompve/prometheus-pve-exporter | Proxmox metrics |
| ntfy-alertmanager | alexbakker/ntfy-alertmanager | ntfy push alerts |

## Quick Start

```bash
git clone https://github.com/toyedeji/testlab-grafana-dashboards
cd testlab-grafana-dashboards
cp .env.example .env
# Edit .env with your passwords
docker compose up -d
# Access Grafana at http://localhost:3000
```

## Importing Dashboards

1. Open Grafana → Dashboards → Import
2. Upload any JSON from the `dashboards/` folder
3. Select your Prometheus datasource
4. Click Import

## Prometheus Scrape Targets

Edit `prometheus/prometheus.yml` — replace `<LAN_IP_REDACTED>` and
`<TAILNET_IP_REDACTED>` with your actual host addresses, and
`<PVE_NODE1_HOSTNAME>` / `<PVE_NODE2_HOSTNAME>` / `<PVE_NODE3_HOSTNAME>`
with your Proxmox node hostnames.

Every job sets `site` and `node` labels, and the dashboards filter on
those rather than on addresses — so the node names in Grafana stay
stable no matter what the underlying IPs are.

The three hostname-mapping rules at the end of the `proxmox-ve` job
(`<PVE_NODEn_HOSTNAME>` → `sentinel` / `meridian` / `atlas`) are only
needed when your Proxmox hostnames differ from the names you want shown
in Grafana — if yours already match, delete that block entirely.

### pve-exporter returns cluster-wide data

Each Proxmox node's API returns inventory for the **whole cluster**, so
scraping all three nodes yields three copies of every object. Any
`sum()` over raw `pve_*` series triple-counts. The recording rules in
`prometheus/rules/pve-labels.yml` collapse the duplication with
`max by (id)` and join the true owning node back on; the dashboards
query those `pve_guest:*` / `pve_node:*` rules, not the raw series.

## Alerting

Alerts route via Alertmanager → ntfy-alertmanager → ntfy.sh.
Edit `ntfy-alertmanager/config` with your ntfy topic and
`alertmanager/alertmanager.yml` with your webhook URL.

## Prerequisites

- Docker + Docker Compose
- Proxmox API user for pve-exporter (see pve-exporter-config.yml)
- Pi-hole instance (optional — remove service if not needed)
- ntfy account or self-hosted ntfy (optional)

## Volition sales demo

[`volition-sales-demo/`](volition-sales-demo/) is a separate, self-contained Grafana demo for the Volition *Data Insights & Dashboards* service: fictional sales data for a coffee company, loaded into PostgreSQL and shown on an interactive dashboard with filters, re-slicing pickers and drill-downs. See its README for the one-command install.

## Volition Windows kit

[`volition-windows-kit/`](volition-windows-kit/) installs Grafana on a client's Windows machine and turns a local Excel/CSV spreadsheet into an interactive dashboard, with the data staying on that machine. See its README.

