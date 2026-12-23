"""Runs every dashboard query against the demo database the way Grafana would,
with several filter / breakdown / measure combinations. Fails loudly on any error."""
import itertools, json, re, subprocess, sys

DB = ["/home/claude/tools/mamba/envs/pg/bin/psql", "-h", "/tmp", "-p", "5433", "-U", "grafana_reader", "-d", "demo",
      "-At", "-F", "|", "-v", "ON_ERROR_STOP=1"]
dash = json.load(open("/home/claude/data-demo/grafana/harbor-pine-dashboard.json"))

ALL = {
    "location": ["Fells Point", "Towson", "Columbia", "Annapolis", "Owings Mills"],
    "channel": ["In-store", "Online pickup", "Delivery app", "Catering"],
    "category": ["Coffee & Espresso", "Tea", "Bakery", "Breakfast", "Lunch", "Retail & Merch"],
    "customer_type": ["New", "Returning", "Loyalty member"],
    "source": ["Walk-in", "Google Search", "Instagram", "Referral", "Email", "Delivery app"],
}

def sqlstring(vals):
    return ",".join("'" + v.replace("'", "''") + "'" for v in vals)

def expand(sql, v, t_from, t_to, interval):
    sql = re.sub(r"\$__timeFilter\((\w+)\)", lambda m: f"{m.group(1)} BETWEEN '{t_from}' AND '{t_to}'", sql)
    sql = re.sub(r"\$__timeGroupAlias\((\w+),\s*([^)]+)\)",
                 lambda m: f"floor(extract(epoch from {m.group(1)})/{interval})*{interval} AS \"time\"", sql)
    sql = sql.replace("$__timeFrom()", f"'{t_from}'").replace("$__timeTo()", f"'{t_to}'")
    sql = sql.replace("$__interval", f"{interval}s")
    for k, vals in v.items():
        val = vals if isinstance(vals, list) else [vals]
        sql = sql.replace("${%s:sqlstring}" % k, sqlstring(val))
        sql = sql.replace("${%s}" % k, val[0])
    assert "$" not in sql.replace("$$", ""), "unexpanded placeholder: " + sql[:200]
    return sql

def targets(panels):
    for p in panels:
        if p["type"] == "row":
            yield from targets(p.get("panels", []))
        for t in p.get("targets", []):
            yield p["title"], t["rawSql"]

combos = []
for gb, ms in itertools.product(["Location", "Channel", "Category", "Product", "Customer type", "Marketing source"],
                                ["Revenue", "Orders", "Units sold", "Gross profit"]):
    combos.append(dict(ALL, group_by=gb, measure=ms))
combos.append(dict(ALL, location=["Owings Mills"], channel=["Delivery app"], group_by="Category", measure="Revenue"))
combos.append(dict(ALL, category=["Lunch"], customer_type=["New"], source=["Instagram"], group_by="Location", measure="Orders"))
combos.append(dict(ALL, location=["Annapolis"], category=["Retail & Merch"], channel=["Catering"], group_by="Product", measure="Gross profit"))

ranges = [("2026-01-01 00:00:00-05", "2026-12-22 23:59:59-05", 86400 * 3),
          ("2026-06-01 00:00:00-04", "2026-06-30 23:59:59-04", 86400),
          ("2025-01-01 00:00:00-05", "2026-12-22 23:59:59-05", 86400 * 7)]

n, results = 0, {}
for title, sql in targets(dash["panels"]):
    for i, v in enumerate(combos):
        for r in (ranges if i == 0 else ranges[:1]):
            q = expand(sql, v, *r)
            p = subprocess.run(DB + ["-c", q], capture_output=True, text=True)
            if p.returncode:
                print("FAIL:", title, v["group_by"], v["measure"], r[0], "\n", p.stderr[:400], "\n", q[:600])
                sys.exit(1)
            n += 1
            if i == 0 and r is ranges[0]:
                results[title] = p.stdout.strip().splitlines()
print(f"OK: {n} query runs, 0 errors\n")
for title, rows in results.items():
    print("■", title, f"({len(rows)} rows)")
    for row in rows[:4]:
        print("   ", row[:150])
