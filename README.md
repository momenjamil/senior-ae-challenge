# Payments Pipeline — Senior AE Challenge

End-to-end ELT pipeline that ingests card payment data from Excel files into
DuckDB and transforms it through a layered dbt project to answer five business
questions.

---

## Architecture

```
┌─────────────────────────────────────────────────────────┐
│  SOURCE FILES (data/)                                    │
│  stores.xlsx   devices.xlsx   transactions.xlsx          │
└────────────────────────┬────────────────────────────────┘
                         │  Python — openpyxl + duckdb
                         │  ingestion/load_to_duckdb.py
                         ▼
┌─────────────────────────────────────────────────────────┐
│  DuckDB  ·  raw schema                                   │
│  raw.stores    raw.devices    raw.transactions           │
└────────────────────────┬────────────────────────────────┘
                         │  dbt snapshot  (SCD Type 4)
                         ▼
┌─────────────────────────────────────────────────────────┐
│  DuckDB  ·  snapshots schema                             │
│  snp_stores              snp_devices                     │
└────────────────────────┬────────────────────────────────┘
                         │  dbt run  →  staging (views)
                         ▼
┌─────────────────────────────────────────────────────────┐
│  DuckDB  ·  main_staging schema                          │
│  stg_stores    stg_devices    stg_transactions           │
└────────────────────────┬────────────────────────────────┘
                         │  dbt run  →  intermediate (incremental table)
                         ▼
┌─────────────────────────────────────────────────────────┐
│  DuckDB  ·  main_intermediate schema                     │
│  int_transactions_enriched                               │
└────────────────────────┬────────────────────────────────┘
                         │  dbt run  →  marts (tables)
                         ▼
┌─────────────────────────────────────────────────────────┐
│  DuckDB  ·  main_marts schema                            │
│  mart_top_10_stores_by_amount                            │
│  mart_top_10_products_sold                               │
│  mart_avg_amount_by_typology_country                     │
│  mart_transaction_pct_by_device_type                     │
│  mart_avg_time_to_first_5_transactions                   │
└─────────────────────────────────────────────────────────┘
```

---

## Prerequisites

- Python 3.9 or later
- No other dependencies — DuckDB is an embedded database, nothing to install separately

---

## Setup

```bash
# 1. Clone the repo
git clone <repo-url>
cd senior-ae-challenge

# 2. Create and activate a virtual environment (recommended)
python3 -m venv .venv
source .venv/bin/activate        # macOS / Linux
# .venv\Scripts\activate         # Windows

# 3. Install all dependencies (ingestion + dbt)
pip install -r requirements.txt

# 4. Install dbt packages
cd transform
dbt deps --profiles-dir .
cd ..
```

---

## Running the pipeline

### Step 1 — Load raw data

Run from the project root:

```bash
python3 ingestion/load_to_duckdb.py
```

This creates `warehouse.duckdb` and loads three raw tables.
The script is safe to re-run: dimension tables are fully refreshed,
transaction rows are appended without duplicates.

Optional: point at a different database file:

```bash
python3 ingestion/load_to_duckdb.py --db-path /path/to/my.duckdb
```

### Step 2 — Run dbt

All dbt commands run from the `transform/` directory:

```bash
cd transform

# Capture a snapshot of current dimension state (SCD Type 4)
dbt snapshot --profiles-dir .

# Build all models: staging → intermediate → marts
dbt run --profiles-dir .

# Run all 83 data quality tests
dbt test --profiles-dir .

# Generate and serve documentation
dbt docs generate --profiles-dir .
dbt docs serve --profiles-dir .
```

To override the incremental lookback window (default 3 days):

```bash
dbt run --profiles-dir . --vars '{"incremental_lookback_days": 7}'
```

---

## Business questions answered

| Mart | Question |
|---|---|
| `mart_top_10_stores_by_amount` | Top 10 stores by total transacted amount |
| `mart_top_10_products_sold` | Top 10 products by number of transactions |
| `mart_avg_amount_by_typology_country` | Average transaction amount per store typology and country |
| `mart_transaction_pct_by_device_type` | Percentage of transactions per device type |
| `mart_avg_time_to_first_5_transactions` | Average time from store creation to its 5th accepted transaction |

---

## Assumptions

### Business rules

- **Accepted transactions only** — all five business questions are computed on
  `status = 'accepted'`. Refused and cancelled payments represent no real money
  movement and are excluded from financial metrics.

- **`happened_at` as the business timestamp** — transactions have two timestamps:
  `happened_at` (when the payment occurred) and `created_at` (when the record
  was written to the system). All time-based calculations use `happened_at`,
  renamed to `transacted_at` in staging.

- **All statuses retained through staging and intermediate** — filtering to
  `accepted` is a business decision applied explicitly in each mart's `WHERE`
  clause, not a data cleaning step. This keeps staging and intermediate
  general-purpose and reusable for future questions that may need refused or
  cancelled data (e.g. decline rate analysis, chargebacks).

- **Inner joins in the intermediate layer** — transactions referencing a device
  or store not present in the dimension tables are excluded. These cases would
  already fail the referential integrity tests in staging, so their exclusion
  here signals an upstream data quality issue rather than silent data loss.

- **Q4: percentage over accepted transactions only** — consistent with all other
  mart models. If the intent is to measure device usage across all payment
  attempts including refused and cancelled, the `WHERE status = 'accepted'`
  filter should be removed and confirmed with the team.

- **Q5: time from `store_created_at` to the 5th accepted transaction** —
  `store_created_at` is the reference start point (when the store was registered
  in the system). Stores with fewer than 5 accepted transactions are excluded —
  including them would produce an incomparable and misleading average. Hours is
  the base unit, precise enough for stores that ramp up quickly and easy to
  convert to days for slower ones.

### Product data

- **`product_sku` as the canonical product key** — the same SKU appears across
  many transactions and is the stable identifier for a product. Product names
  can change over time for the same SKU (renamed product, updated description).
  The mart groups by SKU only and uses `MAX(product_name)` as a display label.
  In production, a dedicated product dimension table would be the correct source
  for the canonical current name.

- **`product_sku` is VARCHAR** — the source data contains a mix of
  numeric-looking values (e.g. `3770009015048`) and prefixed strings
  (e.g. `v3770009015028`). Casting to text preserves all values without data
  loss.

### PII and data sensitivity

- **`card_number` and `cvv` excluded at the staging layer** — both fields are
  PII with no analytical value. Dropping them at staging guarantees they never
  appear in any intermediate model, mart, or dbt artifact regardless of how
  downstream models are written.

### Dimensions (validate with the team)

- **Stores can change their attributes over time** — typology, name, and
  address are assumed to be mutable. SCD Type 4 is implemented via dbt
  snapshots: `raw.stores` always holds the current state; `snp_stores` holds
  the full change history. If stores are truly immutable, the snapshot can be
  removed without affecting any mart.

- **Devices can be reassigned to different stores** — `store_id` on a device
  is assumed to change over time. This directly affects transaction attribution:
  if a device moves from Store A to Store B, historical transactions should
  stay attributed to Store A. The `snp_devices` snapshot captures this history.
  The current marts use the current device-to-store assignment (via staging),
  which is correct for present-day analysis. For historical attribution, join
  `snp_devices` on a date range against `transacted_at`.

  **Please verify both assumptions with the business / data team.**

---

## Data model design decisions

### Why DuckDB?

DuckDB is an embedded columnar analytical database — no server, no config,
just a single file. It reads only the columns a query needs (unlike row-oriented
databases that scan full rows), which makes aggregations orders of magnitude
faster. The dbt-duckdb adapter is mature and all SQL patterns used here
translate directly to Snowflake or BigQuery if the project migrates to a
cloud warehouse.

### Why a single intermediate table (OBT)?

All five business questions share the same join: transactions → devices → stores.
Writing that join once in `int_transactions_enriched` and having every mart read
from it avoids duplication, ensures consistency, and makes the join easy to test
independently. DuckDB's columnar engine means unused columns in the wide table
add no query cost.

### Why SCD Type 4 over Type 2?

Type 2 mixes current and historical rows in one table, forcing every query to
filter `WHERE is_current = true`. Type 4 keeps them separate: current state in
the raw tables (fast, no filter needed), history in the snapshot tables
(available when needed, out of the way when not).

### Materialisation strategy

| Layer | Materialisation | Rationale |
|---|---|---|
| Staging | View | Lightweight rename/cast layer. No business logic, no reason to store data twice. |
| Intermediate | Incremental table | Expensive join computed once. Only new transactions are re-processed on each run. |
| Marts | Table (full refresh) | Aggregated results are tiny. Full refresh is correct — you can't meaningfully increment a SUM or RANK. |

### Why filter status in marts, not staging?

Filtering to `accepted` at staging would lock the layer to one use case.
Keeping all statuses through staging and intermediate means the pipeline is
immediately ready for future questions that need refused or cancelled data
(e.g. decline rate by device type, chargeback analysis) without any model
changes.

### Why include store_count and total_transactions in Q3?

An average amount based on 3 transactions in 1 store is not statistically
comparable to one based on 5,000 transactions across 20 stores. Including
`store_count` and `total_transactions` alongside the average lets the consumer
assess the reliability and weight of each number without a second query.

### Why output per-store detail in Q5?

The mart includes per-store elapsed time alongside the overall average as window
columns in every row. This makes it useful both as a summary KPI
(`avg_days_across_all_stores`) and as a store-level diagnostic for finding
outliers — a single query serves both use cases.

---

## Scalability

This pipeline is designed to scale to billions of records without changing any
SQL logic. Key design choices:

**Incremental processing** — `int_transactions_enriched` uses an incremental
materialisation with a configurable lookback window. Only new transactions are
processed on each run. The full history is never re-scanned.

**Aggregation in SQL** — every mart uses `GROUP BY`, `SUM`, `COUNT`, `AVG`, and
window functions. There is no row-by-row Python logic or Jinja loops. DuckDB
(and any cloud warehouse) can execute these in parallel across partitions.

**Partitioning guidance** — production deployments on cloud warehouses should
partition `int_transactions_enriched` by `DATE(transacted_at)` (daily) and
cluster by `store_id`. Payment analytics queries almost always filter to a
date range; daily partitions ensure those queries scan the minimum data. Notes
are included as comments in the model config.

Dimension tables (`stg_stores`, `stg_devices`) are configured to cluster by
their primary join key (`store_id` and `device_id` respectively). This assumes
both dimensions grow to billions of rows — if they remain small, clustering adds
maintenance overhead with little benefit and can be dropped after validating
actual cardinality with the team.

**Window functions over self-joins** — Q5 (first 5 transactions) uses
`ROW_NUMBER() OVER (PARTITION BY store_id ORDER BY transacted_at)` rather than
a self-join. Window functions scale linearly with data size; self-joins scale
quadratically.

**PII excluded early** — `card_number` and `cvv` are dropped at the staging
layer. This reduces the volume of sensitive data stored in intermediate and mart
tables, which also reduces scan cost at scale.

---

## Data quality

Tests are split into generic tests (defined in `.yml` files, run per column)
and singular tests (custom SQL in `tests/`, run as a single query).

**Generic tests — staging layer**

| Test | What it checks |
|---|---|
| `unique` + `not_null` on PKs | `store_id`, `device_id`, `transaction_id` are present and deduplicated |
| `not_null` on FKs | `device_id` on transactions, `store_id` on devices are never null |
| `relationships` | Every device references a real store; every transaction references a real device |
| `accepted_values` on `store_typology` | Only known typologies (Beauty, Florist, FoodTruck, Hotel, Other, Press, Restaurant, Service) |
| `accepted_values` on `device_type` | Only integers 1–5 |
| `accepted_values` on `status` | Only `accepted`, `refused`, `cancelled` |
| `not_null` on all other columns | Ensures no silent nulls propagate downstream |
| `dbt_expectations.expect_column_values_to_be_between` on `amount` | Every transaction amount is strictly greater than zero |

**Generic tests — intermediate layer**

| Test | What it checks |
|---|---|
| `unique` + `not_null` on `transaction_id` | No duplicates introduced by the incremental join |
| `not_null` on key columns | `device_id`, `store_id`, `amount`, `status`, `transacted_at`, `device_type`, `store_country`, `store_typology` |
| `accepted_values` on `status` | Status values are still valid after the join |

**Generic tests — mart layer**

| Test | What it checks |
|---|---|
| `unique` + `not_null` on PKs | Each mart's grain is clean (one row per store, product, typology/country, device type) |
| `not_null` on all output columns | No nulls in any field exposed to end users |
| `dbt_utils.expression_is_true >= 0` on financial columns | `total_transacted_amount`, `total_revenue`, `avg_transaction_amount`, `transaction_pct` are non-negative |
| `accepted_values` on `device_type` | Device type mart only contains types 1–5 |

**Singular tests**

| Test | What it checks |
|---|---|
| `assert_mart_has_rows` | Every mart returns at least one row — catches silent pipeline failures |
| `assert_all_device_types_present` | All five device types (1–5) appear in the device type mart with at least one transaction each — catches silent join failures or gaps in upstream data |

---

## Project structure

```
senior-ae-challenge/
├── data/                          Source xlsx files
├── ingestion/
│   └── load_to_duckdb.py          Ingestion script
├── transform/
│   ├── dbt_project.yml
│   ├── packages.yml
│   ├── profiles.yml               Local DuckDB connection
│   ├── macros/                        (empty — reserved for future custom macros)
│   ├── models/
│   │   ├── staging/               Views — typed, renamed source data
│   │   ├── intermediate/          Incremental table — enriched transactions
│   │   └── marts/                 Tables — one per business question
│   ├── snapshots/                 SCD Type 4 for stores and devices
│   └── tests/                     Singular data quality tests
├── requirements.txt
└── README.md
```
