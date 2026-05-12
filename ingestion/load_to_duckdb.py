#!/usr/bin/env python3
"""
Ingestion script — loads the three xlsx files into DuckDB as raw tables.

Run from the project root:
    python ingestion/load_to_duckdb.py

Overview of what happens:
    1. We read each xlsx file using openpyxl.
    2. We write the data to a temporary CSV file on disk.
    3. DuckDB reads that CSV and creates a table from it.
    4. We delete the temp CSV.

Why go through a CSV at all?
    DuckDB cannot read Python lists or dicts directly without pandas or
    PyArrow — both of which we are not allowed to use. But DuckDB has a
    very powerful built-in CSV reader that automatically figures out whether
    a column is an integer, a decimal, a timestamp, or text by scanning the
    file. Writing to CSV first and letting DuckDB's reader handle types is
    far cleaner than us manually inspecting every cell and guessing the type
    ourselves.

Loading strategy:
    Dimensions (stores, devices) — full refresh on every run.
        We always want the current state of these tables. History of what
        changed over time is tracked separately by dbt snapshots (SCD Type 4).

    Facts (transactions) — append-only.
        We only insert rows that do not already exist. We never delete or
        overwrite historical transactions.
"""

import argparse
import csv
import io
import os
import sys
import tempfile
from datetime import date, datetime
from pathlib import Path

import duckdb
import openpyxl

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

PROJECT_ROOT = Path(__file__).parent.parent
DATA_DIR     = PROJECT_ROOT / "data"
DEFAULT_DB   = PROJECT_ROOT / "warehouse.duckdb"

DIMENSION_TABLES = {
    "stores":  DATA_DIR / "stores.xlsx",
    "devices": DATA_DIR / "devices.xlsx",
}

FACT_TABLES = {
    "transactions": DATA_DIR / "transactions.xlsx",
}


# ---------------------------------------------------------------------------
# Step 1 — Read the xlsx file
# ---------------------------------------------------------------------------

def value_to_string(value):
    """
    Converts one cell value from Excel into a plain string for the CSV file.

    A CSV file holds everything as text, so we need to convert whatever
    Python type openpyxl gives us. The rules are simple:

    - If the cell is empty we return None. csv.writer turns that into a blank
      field, and DuckDB reads a blank field as NULL.

    - If the cell holds a date or datetime we format it as a standard string
      like "2023-05-01 14:30:00". DuckDB's auto-detect recognises this format
      and stores it as a proper TIMESTAMP column — no manual casting needed.

    - Everything else (numbers, text) just becomes a plain string. DuckDB
      will figure out from the full column whether it is an integer, a
      decimal, or text when it scans the CSV.
    """
    if value is None:
        return None
    if isinstance(value, datetime):
        return value.strftime("%Y-%m-%d %H:%M:%S")
    if isinstance(value, date):
        return value.strftime("%Y-%m-%d")
    return str(value)


def read_xlsx(path: Path):
    """
    Opens an xlsx file and returns two things:
        headers   — a list of column names taken from the first row
        data_rows — every other row as a list of Python values

    The important flag here is data_only=True. Excel files can store either
    a formula or the last result of that formula in each cell. data_only=True
    tells openpyxl to give us the result, not the formula. For example, the
    customer_id column uses =RANDBETWEEN(1,50) in the spreadsheet — we get
    back the actual number (e.g. 7), not the formula string.
    """
    wb = openpyxl.load_workbook(path, data_only=True, read_only=True)
    ws = wb.active
    all_rows = list(ws.iter_rows(values_only=True))
    wb.close()

    if not all_rows:
        raise ValueError(f"No data found in {path}")

    headers   = [str(h).lower().strip() if h else f"col_{i}" for i, h in enumerate(all_rows[0])]
    data_rows = [list(r) for r in all_rows[1:]]
    return headers, data_rows


# ---------------------------------------------------------------------------
# Step 2 — Write to a temporary CSV
# ---------------------------------------------------------------------------

def to_temp_csv(headers: list, data_rows: list) -> str:
    """
    Writes the data into a temporary CSV file and returns its file path.

    Why a file on disk and not an in-memory buffer?
        DuckDB's read_csv function expects a file path — it cannot read from
        a Python string or buffer directly. So we have to materialise the CSV
        as an actual file, even if just briefly.

    The caller is responsible for deleting the file when done. We always do
    this inside a try/finally block in the load functions below so the temp
    file is cleaned up even if something goes wrong.
    """
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(headers)
    for row in data_rows:
        writer.writerow([value_to_string(v) for v in row])

    with tempfile.NamedTemporaryFile(
        mode="w", suffix=".csv", delete=False, encoding="utf-8", newline=""
    ) as f:
        f.write(buf.getvalue())
        return f.name


# ---------------------------------------------------------------------------
# Step 3a — Load a dimension table (full refresh)
# ---------------------------------------------------------------------------

def load_dimension(conn, path: Path, table: str, schema: str = "raw") -> int:
    """
    Drops the existing table and rebuilds it entirely from the xlsx file.

    We do a full refresh for dimension tables (stores, devices) because these
    are small reference tables and we always want them to reflect the current
    state of the source. If a store changes its typology or a device moves to
    a different store, the next ingestion run should show the updated values.

    History is not lost — it is captured by dbt snapshots (SCD Type 4) which
    run after this script and compare the new raw state against what was stored
    previously. The ingestion layer is only responsible for delivering a clean,
    current-state snapshot.

    sample_size=-1 tells DuckDB to scan the entire file before deciding on
    column types. Without this, it samples only the first few rows — which can
    lead to wrong type inference if, for example, the first rows look like
    integers but later rows contain decimals.
    """
    print(f"  Reading {path.name} ...")
    headers, rows = read_xlsx(path)
    tmp = to_temp_csv(headers, rows)
    try:
        conn.execute(f"DROP TABLE IF EXISTS {schema}.{table}")
        conn.execute(f"""
            CREATE TABLE {schema}.{table} AS
            SELECT * FROM read_csv(
                '{tmp}',
                header       = true,
                auto_detect  = true,
                null_padding = true,
                sample_size  = -1
            )
        """)
    finally:
        os.unlink(tmp)

    # Query the actual row count from DuckDB rather than using len(rows).
    # openpyxl can return trailing empty rows from xlsx files that DuckDB
    # correctly skips — reporting len(rows) would show an inflated number.
    return conn.execute(f"SELECT COUNT(*) FROM {schema}.{table}").fetchone()[0]


# ---------------------------------------------------------------------------
# Step 3b — Load a fact table (append-only)
# ---------------------------------------------------------------------------

def load_fact(conn, path: Path, table: str, schema: str = "raw") -> dict:
    """
    Inserts only new rows from the xlsx into the table. Existing rows are
    never modified or deleted.

    Why append-only?
        Transactions represent things that happened in the real world —
        payments that were made. Once a transaction is recorded it should
        never disappear from the database, even if the source xlsx is
        regenerated or trimmed. Appending protects that history.

    How deduplication works:
        We load the full xlsx into a temporary staging table first. Then we
        insert into the real table only the rows whose `id` does not already
        exist there. The staging table is dropped at the end regardless of
        success or failure.

    First run vs. subsequent runs:
        On the very first run the real table does not exist yet, so we simply
        rename the staging table to become it — no need for the INSERT step.
    """
    print(f"  Reading {path.name} ...")
    headers, rows = read_xlsx(path)
    tmp     = to_temp_csv(headers, rows)
    staging = f"{schema}.{table}_staging"

    try:
        conn.execute(f"DROP TABLE IF EXISTS {staging}")
        conn.execute(f"""
            CREATE TABLE {staging} AS
            SELECT * FROM read_csv(
                '{tmp}',
                header       = true,
                auto_detect  = true,
                null_padding = true,
                sample_size  = -1
            )
        """)

        table_exists = conn.execute(f"""
            SELECT COUNT(*) FROM information_schema.tables
            WHERE table_schema = '{schema}' AND table_name = '{table}'
        """).fetchone()[0]

        if not table_exists:
            conn.execute(f"ALTER TABLE {staging} RENAME TO {table}")
            return {"inserted": len(rows), "skipped": 0}

        new_count = conn.execute(f"""
            SELECT COUNT(*)
            FROM   {staging} s
            WHERE  s.id NOT IN (SELECT id FROM {schema}.{table})
        """).fetchone()[0]

        conn.execute(f"""
            INSERT INTO {schema}.{table}
            SELECT s.*
            FROM   {staging} s
            WHERE  s.id NOT IN (SELECT id FROM {schema}.{table})
        """)

        return {"inserted": new_count, "skipped": len(rows) - new_count}

    finally:
        os.unlink(tmp)
        conn.execute(f"DROP TABLE IF EXISTS {staging}")


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description="Load xlsx sources into DuckDB raw schema")
    parser.add_argument(
        "--db-path",
        default=str(DEFAULT_DB),
        help=f"Path to the DuckDB database file (default: {DEFAULT_DB})",
    )
    args = parser.parse_args()
    db   = Path(args.db_path).resolve()

    print(f"Database: {db}\n")
    conn = duckdb.connect(str(db))
    conn.execute("CREATE SCHEMA IF NOT EXISTS raw")

    # Dimensions — full refresh
    print("=== Dimensions (full refresh) ===")
    for name, path in DIMENSION_TABLES.items():
        if not path.exists():
            print(f"ERROR: {path} not found", file=sys.stderr)
            sys.exit(1)
        print(f"\nLoading '{name}':")
        n = load_dimension(conn, path, name)
        print(f"  {n:,} rows → raw.{name}")

    # Facts — append-only
    print("\n=== Facts (append-only) ===")
    for name, path in FACT_TABLES.items():
        if not path.exists():
            print(f"ERROR: {path} not found", file=sys.stderr)
            sys.exit(1)
        print(f"\nLoading '{name}':")
        result = load_fact(conn, path, name)
        print(f"  {result['inserted']:,} new rows inserted, "
              f"{result['skipped']:,} duplicates skipped → raw.{name}")

    # Summary
    print(f"\n{'─' * 50}\nRaw schema summary:")
    for name in list(DIMENSION_TABLES) + list(FACT_TABLES):
        n_rows = conn.execute(f"SELECT COUNT(*) FROM raw.{name}").fetchone()[0]
        n_cols = conn.execute(
            f"SELECT COUNT(*) FROM information_schema.columns "
            f"WHERE table_schema='raw' AND table_name='{name}'"
        ).fetchone()[0]
        print(f"  raw.{name}: {n_rows:,} rows, {n_cols} columns")

    conn.close()


if __name__ == "__main__":
    main()
