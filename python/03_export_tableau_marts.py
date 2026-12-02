"""
Sprint 4 Exporter:
  1. Executes sql/03_analytics_marts.sql in PostgreSQL.
  2. Exports 4 compact, analysis-ready CSVs to data/marts/ for Tableau Public.
  3. Prints hourly delay propagation & worst high-volume route diagnostics.
"""

import getpass
import os
import time
from pathlib import Path
import psycopg2

BASE_DIR = Path(__file__).resolve().parent.parent
MARTS_SQL_PATH = BASE_DIR / "sql" / "03_analytics_marts.sql"
EXPORT_DIR = BASE_DIR / "data" / "marts"

MART_TABLES = [
    "mart_monthly_carrier_kpi",
    "mart_hub_weather_daily",
    "mart_hourly_delay_cascade",
    "mart_route_bottlenecks",
]


def get_connection():
    password = os.getenv("PG_PASSWORD") or getpass.getpass("PostgreSQL password (postgres): ")
    return psycopg2.connect(
        host=os.getenv("PG_HOST", "localhost"),
        port=os.getenv("PG_PORT", "5432"),
        dbname=os.getenv("PG_DB", "aviation_ops_db"),
        user=os.getenv("PG_USER", "postgres"),
        password=password,
    )


def main():
    EXPORT_DIR.mkdir(parents=True, exist_ok=True)
    conn = get_connection()
    try:
        with conn.cursor() as cur:
            print("Building 4 Tableau Analytics Marts in PostgreSQL...")
            t0 = time.perf_counter()
            cur.execute(MARTS_SQL_PATH.read_text(encoding="utf-8"))
            conn.commit()
            print(f"SQL Marts built in {time.perf_counter() - t0:.2f}s\n")

            print("Exporting CSVs to data/marts/ ...")
            for tbl in MART_TABLES:
                out_path = EXPORT_DIR / f"{tbl}.csv"
                with out_path.open("w", encoding="utf-8", newline="") as f:
                    cur.copy_expert(f"COPY {tbl} TO STDOUT WITH (FORMAT csv, HEADER true)", f)
                cur.execute(f"SELECT COUNT(*) FROM {tbl};")
                row_count = cur.fetchone()[0]
                size_kb = out_path.stat().st_size / 1024
                print(f"  -> {out_path.name:<32} | {row_count:6,} rows | {size_kb:7.1f} KB")

            # Quick diagnostic preview: Intra-Day Snowball Effect (6 AM vs 8 PM)
            cur.execute("""
                SELECT
                    dep_hour,
                    SUM(operated_flights) AS flights,
                    ROUND(100.0 * SUM(delayed_15_flights) / NULLIF(SUM(operated_flights), 0), 2) AS del15_pct,
                    ROUND(SUM(avg_late_aircraft_min * operated_flights) / NULLIF(SUM(operated_flights), 0), 2) AS avg_late_ac_min
                FROM mart_hourly_delay_cascade
                WHERE dep_hour IN (5, 6, 8, 12, 16, 19, 20, 21)
                GROUP BY dep_hour
                ORDER BY dep_hour;
            """)
            print("\n=== INTRA-DAY DELAY SNOWBALL (MORNING VS. EVENING CASCADE) ===")
            print(f"{'Hour':<6} {'Flights':>10} {'Del15%':>8} {'LateAircraft(m)':>16}")
            for hr, flt, pct, lac in cur.fetchall():
                print(f"{hr:02d}:00  {flt:>10,} {pct:>7.2f}% {lac:>16.2f}")

            # Quick diagnostic preview: Top 8 Most Delayed High-Volume Routes
            cur.execute("""
                SELECT route_code, total_flights, arr_delay_rate_pct, avg_origin_taxi_out_min, controllable_delay_hours
                FROM mart_route_bottlenecks
                ORDER BY arr_delay_rate_pct DESC
                LIMIT 8;
            """)
            print("\n=== TOP 8 WORST CONGESTED HIGH-VOLUME ROUTES ===")
            print(f"{'Route':<14} {'Flights':>9} {'Del15%':>8} {'TaxiOut(m)':>11} {'CtrlLoss(hrs)':>14}")
            for rt, flt, pct, taxi, hrs in cur.fetchall():
                print(f"{rt:<14} {flt:>9,} {pct:>7.2f}% {taxi:>11.2f} {hrs:>14,.1f}")

    finally:
        conn.close()


if __name__ == "__main__":
    main()