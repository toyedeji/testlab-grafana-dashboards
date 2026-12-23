"""Builds grafana/harbor-pine-dashboard.json for the Volition data demo.

Every panel shares the same filters (location, channel, category, customer type,
marketing source), and two pickers re-slice the main charts:
  "Break down by" (location, channel, category, product, customer type, source)
  "Measure"       (revenue, orders, units sold, gross profit)
Tables have click-through links that filter the whole dashboard.
"""
import json, os

DS = {"type": "grafana-postgresql-datasource", "uid": "harbor-pine-demo"}
OUT = os.path.join(os.path.dirname(__file__), "grafana", "harbor-pine-dashboard.json")

DIM_FILTERS = ("location IN (${location:sqlstring}) AND channel IN (${channel:sqlstring}) "
               "AND category IN (${category:sqlstring}) AND customer_type IN (${customer_type:sqlstring}) "
               "AND source IN (${source:sqlstring})")
WHERE = "$__timeFilter(ts) AND " + DIM_FILTERS
PREV_WHERE = ("ts >= $__timeFrom()::timestamptz - ($__timeTo()::timestamptz - $__timeFrom()::timestamptz) "
              "AND ts < $__timeFrom()::timestamptz AND " + DIM_FILTERS)
MEASURE = ("CASE ${measure:sqlstring} WHEN 'Orders' THEN count(DISTINCT order_id)::numeric "
           "WHEN 'Units sold' THEN sum(quantity)::numeric WHEN 'Gross profit' THEN sum(revenue - cost) "
           "ELSE sum(revenue) END")
DIM = ("CASE ${group_by:sqlstring} WHEN 'Channel' THEN channel WHEN 'Category' THEN category "
       "WHEN 'Product' THEN product WHEN 'Customer type' THEN customer_type "
       "WHEN 'Marketing source' THEN source ELSE location END")
KEEP_VARS = ("${__url_time_range}&${channel:queryparam}&${category:queryparam}&${customer_type:queryparam}"
             "&${source:queryparam}&${group_by:queryparam}&${measure:queryparam}")

PALETTE = ["#3ee0b4", "#4cc9ff", "#a78bfa", "#ffb547", "#ff7a90", "#7ee081", "#f5d76e", "#6aa9ff"]

panels, pid = [], [0]

def nid():
    pid[0] += 1
    return pid[0]

def target(sql, fmt="table", ref="A"):
    return {"refId": ref, "datasource": DS, "editorMode": "code", "format": fmt, "rawQuery": True, "rawSql": sql}

def add(p):
    p.setdefault("id", nid())
    p.setdefault("datasource", DS)
    panels.append(p)
    return p

# ── Header ───────────────────────────────────────────────────────────────────
add({"type": "text", "title": "", "gridPos": {"x": 0, "y": 0, "w": 24, "h": 4}, "datasource": None,
     "options": {"mode": "markdown", "content":
        "### Harbor & Pine Coffee Co. · Sales Insights\n"
        "**Sample data from a fictional company**, built by Volition Technology Consulting to show what your own data can look like. "
        "Use the filters at the top to focus on any location, channel, category, customer type or marketing source. "
        "Change **Break down by** and **Measure** to slice the main charts a different way, and click a location or "
        "product in the tables to drill in. Times are Eastern."}})

# ── KPIs with change vs the previous period ─────────────────────────────────
def kpi(title, expr, unit, x, decimals=0):
    sql = (f"WITH cur AS (SELECT {expr} AS v FROM sales WHERE {WHERE}), "
           f"prev AS (SELECT {expr} AS v FROM sales WHERE {PREV_WHERE}) "
           f"SELECT cur.v AS \"{title}\", (cur.v::numeric / NULLIF(prev.v, 0)::numeric - 1) * 100 AS \"vs previous period\" FROM cur, prev")
    add({"type": "stat", "title": title, "gridPos": {"x": x, "y": 4, "w": 4, "h": 5},
         "targets": [target(sql)],
         "fieldConfig": {
             "defaults": {"unit": unit, "decimals": decimals, "color": {"mode": "fixed", "fixedColor": "#e6f1ff"}},
             "overrides": [{"matcher": {"id": "byName", "options": "vs previous period"},
                            "properties": [{"id": "unit", "value": "percent"}, {"id": "decimals", "value": 1},
                                           {"id": "color", "value": {"mode": "thresholds"}},
                                           {"id": "thresholds", "value": {"mode": "absolute", "steps": [
                                               {"color": "#ff7a90", "value": None}, {"color": "#3ee0b4", "value": 0}]}}]}]},
         "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                     "orientation": "horizontal", "textMode": "value_and_name", "colorMode": "value",
                     "text": {"titleSize": 13, "valueSize": 30},
                     "graphMode": "none", "justifyMode": "center", "wideLayout": True}})

kpi("Revenue", "sum(revenue)", "currencyUSD", 0, 2)
kpi("Orders", "count(DISTINCT order_id)", "short", 4, 1)
kpi("Avg order value", "sum(revenue) / NULLIF(count(DISTINCT order_id), 0)", "currencyUSD", 8, 2)
kpi("Gross margin", "sum(revenue - cost) / NULLIF(sum(revenue), 0) * 100", "percent", 12, 1)
kpi("Loyalty & returning share",
    "count(DISTINCT order_id) FILTER (WHERE customer_type <> 'New')::numeric / NULLIF(count(DISTINCT order_id), 0) * 100",
    "percent", 16, 1)
kpi("Units sold", "sum(quantity)", "short", 20, 1)

# ── Main trend, re-sliced by the pickers ─────────────────────────────────────
add({"type": "timeseries", "title": "${measure} over time, broken down by ${group_by}",
     "gridPos": {"x": 0, "y": 9, "w": 16, "h": 10}, "interval": "1w", "maxDataPoints": 60,
     "targets": [target(f"SELECT $__timeGroupAlias(ts, $__interval), {DIM} AS metric, {MEASURE} AS value "
                        f"FROM sales WHERE {WHERE} GROUP BY 1, 2 ORDER BY 1", "time_series")],
     "fieldConfig": {"defaults": {
         "color": {"mode": "palette-classic-by-name"},
         "custom": {"drawStyle": "line", "lineWidth": 2, "fillOpacity": 14, "gradientMode": "opacity",
                    "lineInterpolation": "smooth", "showPoints": "never", "spanNulls": True,
                    "stacking": {"mode": "none", "group": "A"}, "axisSoftMin": 0},
         "unit": "short"}, "overrides": []},
     "options": {"legend": {"displayMode": "table", "placement": "right", "calcs": ["sum"], "sortBy": "Total", "sortDesc": True},
                 "tooltip": {"mode": "multi", "sort": "desc"}}})

add({"type": "piechart", "title": "Share of ${measure} by ${group_by}",
     "gridPos": {"x": 16, "y": 9, "w": 8, "h": 10},
     "targets": [target(f"SELECT {DIM} AS \"${{group_by}}\", {MEASURE} AS value FROM sales WHERE {WHERE} GROUP BY 1 ORDER BY 2 DESC")],
     "fieldConfig": {"defaults": {"color": {"mode": "palette-classic-by-name"}, "unit": "short", "decimals": 0}, "overrides": []},
     "options": {"pieType": "donut", "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": True},
                 "legend": {"displayMode": "table", "placement": "bottom", "values": ["value", "percent"]},
                 "displayLabels": [], "tooltip": {"mode": "single"}}})

# ── Breakdowns ───────────────────────────────────────────────────────────────
add({"type": "bargauge", "title": "${measure} by category",
     "gridPos": {"x": 0, "y": 19, "w": 8, "h": 9},
     "targets": [target(f"SELECT category, {MEASURE} AS value FROM sales WHERE {WHERE} GROUP BY 1 ORDER BY 2 DESC")],
     "fieldConfig": {"defaults": {"color": {"mode": "continuous-BlYlRd"}, "unit": "short", "decimals": 0, "min": 0}, "overrides": []},
     "options": {"orientation": "horizontal", "displayMode": "gradient", "showUnfilled": True, "valueMode": "color",
                 "namePlacement": "top", "sizing": "auto",
                 "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": True}}})

add({"type": "timeseries", "title": "Channel mix over time (% of ${measure})",
     "gridPos": {"x": 8, "y": 19, "w": 8, "h": 9}, "interval": "1w", "maxDataPoints": 60,
     "targets": [target(f"SELECT $__timeGroupAlias(ts, $__interval), channel AS metric, {MEASURE} AS value "
                        f"FROM sales WHERE {WHERE} GROUP BY 1, 2 ORDER BY 1", "time_series")],
     "fieldConfig": {"defaults": {"color": {"mode": "palette-classic-by-name"},
                                  "custom": {"drawStyle": "line", "lineWidth": 1, "fillOpacity": 70, "gradientMode": "none",
                                             "lineInterpolation": "smooth", "showPoints": "never",
                                             "stacking": {"mode": "percent", "group": "A"}},
                                  "unit": "percentunit"}, "overrides": []},
     "options": {"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi", "sort": "desc"}}})

add({"type": "barchart", "title": "Where new customers come from",
     "gridPos": {"x": 16, "y": 19, "w": 8, "h": 9},
     "targets": [target("SELECT source AS \"Marketing source\", count(DISTINCT order_id) FILTER (WHERE customer_type = 'New') "
                        "AS \"New-customer orders\" FROM sales WHERE " + WHERE + " GROUP BY 1 ORDER BY 2 DESC")],
     "fieldConfig": {"defaults": {"color": {"mode": "fixed", "fixedColor": "#4cc9ff"},
                                  "custom": {"fillOpacity": 85, "gradientMode": "hue", "lineWidth": 0}, "unit": "short"},
                     "overrides": []},
     "options": {"orientation": "horizontal", "xField": "Marketing source", "showValue": "always", "barWidth": 0.7,
                 "legend": {"showLegend": False}, "tooltip": {"mode": "single"}}})

# ── Patterns and places ─────────────────────────────────────────────────────
days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
cols = ", ".join(f"{MEASURE.replace('sum(revenue)', 'sum(revenue) FILTER (WHERE extract(isodow FROM ts) = %d)' % (i + 1)).replace('count(DISTINCT order_id)', 'count(DISTINCT order_id) FILTER (WHERE extract(isodow FROM ts) = %d)' % (i + 1)).replace('sum(quantity)', 'sum(quantity) FILTER (WHERE extract(isodow FROM ts) = %d)' % (i + 1)).replace('sum(revenue - cost)', 'sum(revenue - cost) FILTER (WHERE extract(isodow FROM ts) = %d)' % (i + 1))} AS \"{d}\""
                 for i, d in enumerate(days))
add({"type": "table", "title": "When customers buy: ${measure} by hour and day",
     "gridPos": {"x": 0, "y": 28, "w": 12, "h": 12},
     "targets": [target(f"SELECT to_char(make_time(extract(hour FROM ts)::int, 0, 0), 'FMHH12 AM') AS \"Hour\", {cols} "
                        f"FROM sales WHERE {WHERE} GROUP BY extract(hour FROM ts) ORDER BY extract(hour FROM ts)")],
     "fieldConfig": {"defaults": {"color": {"mode": "continuous-BlPu"}, "unit": "short", "decimals": 0,
                                  "custom": {"align": "center", "cellOptions": {"type": "color-background", "mode": "gradient"}}},
                     "overrides": [{"matcher": {"id": "byName", "options": "Hour"},
                                    "properties": [{"id": "custom.cellOptions", "value": {"type": "auto"}},
                                                   {"id": "custom.width", "value": 80}]}]},
     "options": {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}}})

add({"type": "geomap", "title": "${measure} by location",
     "gridPos": {"x": 12, "y": 28, "w": 12, "h": 12},
     "targets": [target(f"SELECT location, city, lat AS latitude, lon AS longitude, {MEASURE} AS value "
                        f"FROM sales WHERE {WHERE} GROUP BY 1, 2, 3, 4")],
     "fieldConfig": {"defaults": {"color": {"mode": "continuous-GrYlRd"}, "unit": "short", "decimals": 0}, "overrides": []},
     "options": {"view": {"id": "coords", "lat": 39.22, "lon": -76.66, "zoom": 9.2},
                 "controls": {"showZoom": True, "mouseWheelZoom": False, "showAttribution": True},
                 "basemap": {"type": "carto", "name": "Basemap", "config": {"theme": "dark", "showLabels": True}},
                 "layers": [{"type": "markers", "name": "Locations", "tooltip": True,
                             "location": {"mode": "coords", "latitude": "latitude", "longitude": "longitude"},
                             "config": {"showLegend": True,
                                        "style": {"size": {"field": "value", "min": 12, "max": 42, "fixed": 15},
                                                  "color": {"field": "value", "fixed": "#3ee0b4"},
                                                  "opacity": 0.75, "symbol": {"fixed": "img/icons/marker/circle.svg", "mode": "fixed"},
                                                  "text": {"field": "location", "mode": "field", "fixed": ""},
                                                  "textConfig": {"fontSize": 12, "offsetY": -22, "textAlign": "center", "textBaseline": "middle"}}}}],
                 "tooltip": {"mode": "details"}}})

# ── Drill-down tables ────────────────────────────────────────────────────────
add({"type": "table", "title": "Locations (click a name to filter the dashboard)",
     "gridPos": {"x": 0, "y": 40, "w": 12, "h": 9},
     "targets": [target(
         "WITH cur AS (SELECT location, sum(revenue) AS revenue, count(DISTINCT order_id) AS orders, "
         "sum(revenue - cost) / NULLIF(sum(revenue), 0) * 100 AS margin FROM sales WHERE " + WHERE + " GROUP BY 1), "
         "prev AS (SELECT location, sum(revenue) AS revenue FROM sales WHERE " + PREV_WHERE + " GROUP BY 1) "
         "SELECT cur.location AS \"Location\", cur.revenue AS \"Revenue\", cur.orders AS \"Orders\", "
         "cur.revenue / NULLIF(cur.orders, 0)::numeric AS \"Avg order\", cur.margin AS \"Margin\", "
         "(cur.revenue / NULLIF(prev.revenue, 0) - 1) * 100 AS \"Growth vs prev.\" "
         "FROM cur LEFT JOIN prev USING (location) ORDER BY 2 DESC")],
     "fieldConfig": {"defaults": {"custom": {"align": "auto", "cellOptions": {"type": "auto"}}},
                     "overrides": [
                         {"matcher": {"id": "byName", "options": "Location"},
                          "properties": [{"id": "links", "value": [{"title": "Filter to ${__value.text}",
                              "url": "/d/${__dashboard.uid}?var-location=${__value.raw}&" + KEEP_VARS}]}]},
                         {"matcher": {"id": "byName", "options": "Revenue"},
                          "properties": [{"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 0},
                                         {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "gradient", "valueDisplayMode": "text"}},
                                         {"id": "color", "value": {"mode": "continuous-GrYlRd"}}]},
                         {"matcher": {"id": "byName", "options": "Orders"}, "properties": [{"id": "unit", "value": "short"}]},
                         {"matcher": {"id": "byName", "options": "Avg order"}, "properties": [{"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 2}]},
                         {"matcher": {"id": "byName", "options": "Margin"}, "properties": [{"id": "unit", "value": "percent"}, {"id": "decimals", "value": 1}]},
                         {"matcher": {"id": "byName", "options": "Growth vs prev."},
                          "properties": [{"id": "unit", "value": "percent"}, {"id": "decimals", "value": 1},
                                         {"id": "custom.cellOptions", "value": {"type": "color-text"}},
                                         {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "#ff7a90", "value": None}, {"color": "#3ee0b4", "value": 0}]}},
                                         {"id": "color", "value": {"mode": "thresholds"}},
                                         {"id": "noValue", "value": "new"}]}]},
     "options": {"showHeader": True, "cellHeight": "md", "footer": {"show": False}}})

add({"type": "table", "title": "Top products (click a category to filter)",
     "gridPos": {"x": 12, "y": 40, "w": 12, "h": 9},
     "targets": [target("SELECT product AS \"Product\", category AS \"Category\", sum(quantity) AS \"Units\", "
                        "sum(revenue) AS \"Revenue\", sum(revenue - cost) / NULLIF(sum(revenue), 0) * 100 AS \"Margin\" "
                        "FROM sales WHERE " + WHERE + " GROUP BY 1, 2 ORDER BY 4 DESC LIMIT 12")],
     "fieldConfig": {"defaults": {"custom": {"align": "auto", "cellOptions": {"type": "auto"}}},
                     "overrides": [
                         {"matcher": {"id": "byName", "options": "Category"},
                          "properties": [{"id": "links", "value": [{"title": "Filter to ${__value.text}",
                              "url": "/d/${__dashboard.uid}?var-category=${__value.raw}&${__url_time_range}&${location:queryparam}"
                                     "&${channel:queryparam}&${customer_type:queryparam}&${source:queryparam}"
                                     "&${group_by:queryparam}&${measure:queryparam}"}]}]},
                         {"matcher": {"id": "byName", "options": "Units"}, "properties": [{"id": "unit", "value": "short"}]},
                         {"matcher": {"id": "byName", "options": "Revenue"},
                          "properties": [{"id": "unit", "value": "currencyUSD"}, {"id": "decimals", "value": 0},
                                         {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "gradient", "valueDisplayMode": "text"}},
                                         {"id": "color", "value": {"mode": "continuous-BlPu"}}]},
                         {"matcher": {"id": "byName", "options": "Margin"}, "properties": [{"id": "unit", "value": "percent"}, {"id": "decimals", "value": 1}]}]},
     "options": {"showHeader": True, "cellHeight": "sm", "footer": {"show": False}}})

# ── Raw data (collapsed) ─────────────────────────────────────────────────────
raw = {"type": "table", "title": "Raw data: latest 200 line items matching your filters",
       "gridPos": {"x": 0, "y": 50, "w": 24, "h": 12}, "datasource": DS, "id": nid(),
       "targets": [target("SELECT ts AS \"Time\", order_id AS \"Order\", location AS \"Location\", channel AS \"Channel\", "
                          "customer_type AS \"Customer\", source AS \"Source\", product AS \"Product\", category AS \"Category\", "
                          "quantity AS \"Qty\", revenue AS \"Revenue\" FROM sales WHERE " + WHERE + " ORDER BY ts DESC LIMIT 200")],
       "fieldConfig": {"defaults": {"custom": {"align": "auto", "filterable": True}},
                       "overrides": [{"matcher": {"id": "byName", "options": "Revenue"}, "properties": [{"id": "unit", "value": "currencyUSD"}]}]},
       "options": {"showHeader": True, "cellHeight": "sm"}}
panels.append({"type": "row", "title": "Raw data explorer", "collapsed": True, "id": nid(),
               "gridPos": {"x": 0, "y": 49, "w": 24, "h": 1}, "panels": [raw]})

# ── Variables ────────────────────────────────────────────────────────────────
def qvar(name, label, col):
    return {"name": name, "label": label, "type": "query", "datasource": DS,
            "query": f"SELECT DISTINCT {col} FROM sales ORDER BY 1", "definition": f"SELECT DISTINCT {col} FROM sales ORDER BY 1",
            "refresh": 1, "multi": True, "includeAll": True, "current": {"selected": True, "text": ["All"], "value": ["$__all"]},
            "sort": 0, "options": [], "hide": 0}

def cvar(name, label, values, default):
    opts = [{"text": v, "value": v, "selected": v == default} for v in values]
    return {"name": name, "label": label, "type": "custom", "query": ",".join(values),
            "current": {"selected": True, "text": default, "value": default},
            "options": opts, "multi": False, "includeAll": False, "hide": 0}

variables = [
    cvar("group_by", "Break down by", ["Location", "Channel", "Category", "Product", "Customer type", "Marketing source"], "Location"),
    cvar("measure", "Measure", ["Revenue", "Orders", "Units sold", "Gross profit"], "Revenue"),
    qvar("location", "Location", "location"),
    qvar("channel", "Channel", "channel"),
    qvar("category", "Category", "category"),
    qvar("customer_type", "Customer type", "customer_type"),
    qvar("source", "Marketing source", "source"),
]

dashboard = {
    "uid": "volition-data-demo",
    "title": "Harbor & Pine Coffee Co. · Sales Insights (Sample Data)",
    "description": "Volition Technology Consulting demo dashboard. Fictional company, sample data.",
    "tags": ["volition", "demo", "sample-data"],
    "timezone": "America/New_York",
    "editable": True,
    "graphTooltip": 1,
    "schemaVersion": 39,
    "version": 1,
    "refresh": "",
    "time": {"from": "2026-01-01T05:00:00.000Z", "to": "2026-12-23T04:59:59.000Z"},
    "timepicker": {},
    "fiscalYearStartMonth": 0,
    "templating": {"list": variables},
    "annotations": {"list": [{"builtIn": 1, "datasource": {"type": "grafana", "uid": "-- Grafana --"}, "enable": True,
                              "hide": True, "iconColor": "rgba(0, 211, 255, 1)", "name": "Annotations & Alerts", "type": "dashboard"}]},
    "links": [{"title": "Volition Technology Consulting", "type": "link", "url": "https://volitiontech.com/#dashboards",
               "targetBlank": True, "icon": "external link"}],
    "panels": panels,
}
os.makedirs(os.path.dirname(OUT), exist_ok=True)
json.dump(dashboard, open(OUT, "w"), indent=2)
print("panels:", sum(1 for p in panels if p["type"] != "row") + 1, "->", OUT)
