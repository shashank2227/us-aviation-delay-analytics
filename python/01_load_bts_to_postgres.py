"""
Automated Bulk Loader: 2025 US BTS Flight On-Time Performance -> PostgreSQL
Uses psycopg2 copy_expert (COPY FROM STDIN) to stream 12 monthly CSVs (~1.4 GB)
into an UNLOGGED staging table with per-file timing and row-count validation.
"""

import getpass
import os
import time
from pathlib import Path
import psycopg2

BASE_DIR = Path(__file__).resolve().parent.parent
DDL_PATH = BASE_DIR / "sql" / "01_create_staging_table.sql"
RAW_DATA_DIR = BASE_DIR / "data" / "raw"


def get_connection():
    """Connects to local PostgreSQL using env vars with interactive password fallback."""
    password = os.getenv("PG_PASSWORD") or getpass.getpass("PostgreSQL password (postgres): ")
    return psycopg2.connect(
        host=os.getenv("PG_HOST", "localhost"),
        port=os.getenv("PG_PORT", "5432"),
        dbname=os.getenv("PG_DB", "aviation_ops_db"),
        user=os.getenv("PG_USER", "postgres"),
        password=password,
    )


def main():
    csv_files = sorted(RAW_DATA_DIR.glob("flight_delays_2025_*.csv"))
    if not csv_files:
        raise FileNotFoundError(f"No CSV files found in {RAW_DATA_DIR}")

    print(f"Found {len(csv_files)} monthly CSV files. Connecting to PostgreSQL...")
    conn = get_connection()
    overall_start = time.perf_counter()

    try:
        with conn.cursor() as cur:
            # 1. Recreate clean staging table from SQL DDL
            cur.execute(DDL_PATH.read_text(encoding="utf-8"))
            conn.commit()
            print("Created clean UNLOGGED staging table: stg_flights_raw\n")

            # 2. Stream each monthly CSV using native COPY
            copy_sql = "COPY stg_flights_raw FROM STDIN WITH (FORMAT csv, HEADER true)"
            for idx, csv_path in enumerate(csv_files, start=1):
                t0 = time.perf_counter()
                with csv_path.open("r", encoding="utf-8") as f:
                    cur.copy_expert(copy_sql, f)
                conn.commit()
                elapsed = time.perf_counter() - t0
                print(f"[{idx:02d}/{len(csv_files)}] Loaded {csv_path.name:<28} in {elapsed:5.2f}s")

            # 3. Post-load audit summary
            print("\nRunning post-load audit...")
            cur.execute("""
                SELECT
                    COUNT(*) AS total_flights,
                    MIN(flight_date) AS min_date,
                    MAX(flight_date) AS max_date,
                    COUNT(DISTINCT reporting_airline) AS airlines,
                    COUNT(DISTINCT origin) AS origin_airports,
                    SUM(CASE WHEN cancelled = 1 THEN 1 ELSE 0 END) AS cancelled_flights,
                    SUM(CASE WHEN arr_del15 = 1 THEN 1 ELSE 0 END) AS delayed_15plus_flights
                FROM stg_flights_raw;
            """)
            stats = cur.fetchone()
            total_time = time.perf_counter() - overall_start

            print("\n=== 2025 BTS INGESTION SUMMARY ===")
            print(f"Total Rows Loaded:        {stats[0]:,}")
            print(f"Date Range:               {stats[1]} to {stats[2]}")
            print(f"Distinct Airlines:        {stats[3]}")
            print(f"Distinct Origin Airports: {stats[4]}")
            print(f"Cancelled Flights:        {stats[5]:,}")
            print(f"Arrival Delays (>=15m):   {stats[6]:,}")
            print(f"Total Pipeline Runtime:   {total_time:.2f}s")

    finally:
        conn.close()


if __name__ == "__main__":
    main()