"""Sample data for the Volition "Data Insights & Dashboards" demo.

Harbor & Pine Coffee Co. is a FICTIONAL company. Every number here is made up.
Writes data/sales.csv: one row per line item, Jan 1 2025 -> Dec 22 2026.
"""
import csv, math, os, random
from datetime import date, datetime, timedelta

random.seed(2026)
OUT = os.path.join(os.path.dirname(__file__), "data", "sales.csv")
START, END = date(2025, 1, 1), date(2026, 12, 22)

LOCATIONS = [  # name, city, lat, lon, opened, base orders/day
    ("Fells Point", "Baltimore", 39.2829, -76.5930, date(2025, 1, 1), 70),
    ("Towson", "Towson", 39.4015, -76.6019, date(2025, 1, 1), 55),
    ("Columbia", "Columbia", 39.2037, -76.8610, date(2025, 1, 1), 50),
    ("Annapolis", "Annapolis", 38.9784, -76.4922, date(2025, 1, 1), 45),
    ("Owings Mills", "Owings Mills", 39.4196, -76.7803, date(2026, 6, 1), 35),
]
PRODUCTS = [  # name, category, price, unit cost, base weight, summer factor
    ("Latte", "Coffee & Espresso", 5.25, 1.30, 14, 0.8),
    ("Cold Brew", "Coffee & Espresso", 4.95, 0.90, 7, 2.2),
    ("Americano", "Coffee & Espresso", 3.75, 0.70, 7, 0.9),
    ("Cappuccino", "Coffee & Espresso", 4.95, 1.20, 6, 0.8),
    ("Iced Caramel Macchiato", "Coffee & Espresso", 5.95, 1.50, 6, 2.0),
    ("Chai Latte", "Tea", 4.95, 1.10, 5, 0.9),
    ("Matcha Latte", "Tea", 5.75, 1.60, 4, 1.2),
    ("Iced Peach Tea", "Tea", 3.95, 0.60, 3, 2.4),
    ("Croissant", "Bakery", 3.75, 0.95, 7, 1.0),
    ("Blueberry Muffin", "Bakery", 3.50, 0.80, 5, 1.0),
    ("Cinnamon Roll", "Bakery", 4.25, 1.00, 4, 0.8),
    ("Breakfast Sandwich", "Breakfast", 7.50, 2.40, 7, 1.0),
    ("Avocado Toast", "Breakfast", 8.95, 2.90, 3, 1.1),
    ("Overnight Oats", "Breakfast", 6.25, 1.80, 2, 1.3),
    ("Turkey Pesto Panini", "Lunch", 10.95, 3.80, 4, 1.0),
    ("Harvest Grain Bowl", "Lunch", 11.95, 4.10, 3, 1.1),
    ("Tomato Soup & Grilled Cheese", "Lunch", 9.50, 3.00, 2, 0.5),
    ("House Blend Beans 12oz", "Retail & Merch", 16.00, 6.50, 1.5, 0.8),
    ("Branded Tumbler", "Retail & Merch", 24.00, 8.00, 0.8, 0.7),
]
CHANNELS = ["In-store", "Online pickup", "Delivery app", "Catering"]
CUSTOMER_TYPES = ["New", "Returning", "Loyalty member"]
SOURCES = ["Walk-in", "Google Search", "Instagram", "Referral", "Email", "Delivery app"]
HOUR_W = {6: 4, 7: 11, 8: 13, 9: 10, 10: 7, 11: 7, 12: 10, 13: 8, 14: 5, 15: 5, 16: 4, 17: 3, 18: 2, 19: 1}
DOW_W = [1.00, 0.97, 0.98, 1.00, 1.08, 1.22, 1.10]  # Mon..Sun

def season(d):
    doy = d.timetuple().tm_yday
    s = 1 + 0.07 * math.sin(2 * math.pi * (doy - 100) / 365)
    if d.month == 12 and d.day >= 1:
        s *= 1.18                      # holiday rush
    if d.month == 1 and d.day <= 10:
        s *= 0.85                      # January slump
    return s

def summer(d):
    return max(0.0, math.sin(2 * math.pi * (d.timetuple().tm_yday - 80) / 365))

rows, order_id = [], 100000
d = START
while d <= END:
    t = (d - START).days / (END - START).days
    for name, city, lat, lon, opened, base in LOCATIONS:
        if d < opened:
            continue
        ramp = min(1.0, 0.45 + (d - opened).days / 180) if opened > START else 1.0
        n = int(random.gauss(base * season(d) * DOW_W[d.weekday()] * (1 + 0.22 * t) * ramp, base * 0.08))
        # Spring promo: Instagram campaign in Apr 2026 lifts traffic
        promo = date(2026, 4, 6) <= d <= date(2026, 4, 26)
        if promo:
            n = int(n * 1.15)
        for _ in range(max(n, 0)):
            order_id += 1
            delivery_share = 0.06 + 0.12 * t
            ch = random.choices(CHANNELS, [0.788 - delivery_share, 0.20, delivery_share, 0.012])[0]
            hour = random.choices(list(HOUR_W), list(HOUR_W.values()))[0]
            if ch == "Catering":
                hour = random.choice([8, 11, 12])
            ts = datetime(d.year, d.month, d.day, hour, random.randint(0, 59), random.randint(0, 59))
            ctype = random.choices(CUSTOMER_TYPES, [0.24 - 0.04 * t, 0.46, 0.30 + 0.04 * t])[0]
            if ch == "Delivery app":
                src = "Delivery app"
            elif ctype == "New":
                src = random.choices(SOURCES[:5], [0.40, 0.25, 0.30 if promo else 0.15, 0.12, 0.05])[0]
            else:
                src = random.choices(SOURCES[:5], [0.55, 0.10, 0.08, 0.07, 0.20])[0]
            sf = summer(d)
            weights = []
            for p in PRODUCTS:
                w = p[4] * (1 + (p[5] - 1) * sf)
                if hour >= 11 and p[1] == "Lunch":
                    w *= 3.0
                if hour >= 11 and p[1] == "Breakfast":
                    w *= 0.4
                if hour < 11 and p[1] == "Lunch":
                    w *= 0.05
                weights.append(w)
            nlines = 1 + (random.random() < 0.55) + (random.random() < 0.18) + (ch == "Catering") * 1
            for p in random.choices(PRODUCTS, weights, k=nlines):
                qty = random.randint(4, 10) if ch == "Catering" else (1 if random.random() < 0.88 else 2)
                disc = 0.10 if ctype == "Loyalty member" and random.random() < 0.25 else 0.0
                price = p[2] * (1.04 if d.year == 2026 else 1.0)   # price increase in 2026
                revenue = round(qty * price * (1 - disc), 2)
                fee = round(revenue * 0.15, 2) if ch == "Delivery app" else 0.0
                rows.append([order_id, ts.isoformat(sep=" "), name, city, lat, lon, ch, ctype, src,
                             p[0], p[1], qty, revenue, round(qty * p[3] + fee, 2)])
    d += timedelta(days=1)

os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["order_id", "ts", "location", "city", "lat", "lon", "channel", "customer_type", "source",
                "product", "category", "quantity", "revenue", "cost"])
    w.writerows(rows)
print(f"{len(rows):,} line items, {order_id - 100000:,} orders -> {OUT}")
