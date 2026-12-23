-- Volition data demo: Harbor & Pine Coffee Co. (FICTIONAL sample data)
SET timezone = 'America/New_York';

CREATE TABLE sales (
  order_id      integer       NOT NULL,
  ts            timestamptz   NOT NULL,
  location      text          NOT NULL,
  city          text          NOT NULL,
  lat           double precision NOT NULL,
  lon           double precision NOT NULL,
  channel       text          NOT NULL,
  customer_type text          NOT NULL,
  source        text          NOT NULL,
  product       text          NOT NULL,
  category      text          NOT NULL,
  quantity      integer       NOT NULL,
  revenue       numeric(10,2) NOT NULL,
  cost          numeric(10,2) NOT NULL
);

COPY sales FROM PROGRAM 'gunzip -c /docker-entrypoint-initdb.d/sales.csv.gz' WITH (FORMAT csv, HEADER true);

CREATE INDEX sales_ts_idx ON sales (ts);
CREATE INDEX sales_dims_idx ON sales (location, channel, category, customer_type, source);
ANALYZE sales;
