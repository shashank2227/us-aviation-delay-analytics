"""
Sprint 3 Pipeline:
  1. Executes sql/02_build_star_schema.sql to build & index the 7M-row Star Schema.
  2. Fetches real 2025 daily weather (Open-Meteo Historical Archive API) for the
     Top 20 busiest US hub airports and loads dim_airport_weather.
  3. Runs a fused SQL audit comparing Carrier Reliability & Clear vs. Severe Weather Delays.
"""

import getpass
import json
import os
import time
import urllib.parse
import urllib.request
from pathlib import Path
import psycopg2
from psycopg2.extras import execute_values

BASE_DIR = Path(__file__).resolve().parent.parent
STAR_SQL_PATH = BASE_DIR / "sql" / "02_build_star_schema.sql"
OPEN_METEO_URL = "https://archive-api.open-meteo.com/v1/archive"


def get_connection():
    password = os.getenv("PG_PASSWORD") or getpass.getpass("PostgreSQL password (postgres): ")
    return psycopg2.connect(
        host=os.getenv("PG_HOST", "localhost"),
        port=os.getenv("PG_PORT", "5432"),
        dbname=os.getenv("PG_DB", "aviation_ops_db"),
        user=os.getenv("PG_USER", "postgres"),
        password=password,
    )


def map_wmo_code(code) -> str:
    if code is None:
        return "Unknown"
    c = int(code)
    if c <= 3:
        return "Clear / Partly Cloudy"
    if c in (45, 48):
        return "Fog"
    if 51 <= c <= 67 or 80 <= c <= 82:
        return "Rain / Showers"
    if 71 <= c <= 77 or c in (85, 86):
        return "Snow / Blizzard"
    if c >= 95:
        return "Thunderstorm"
    return "Other"


def fetch_airport_weather_2025(airport_code: str, lat: float, lon: float) -> list[tuple]:
    """Pulls full-year 2025 daily weather for one hub airport from Open-Meteo."""
    params = urllib.parse.urlencode({
        "latitude": lat,
        "longitude": lon,
        "start_date": "2025-01-01",
        "end_date": "2025-12-31",
        "daily": ",".join([
            "weather_code",
            "temperature_2m_max",
            "temperature_2m_min",
            "precipitation_sum",
            "snowfall_sum",
            "wind_speed_10m_max",
            "wind_gusts_10m_max",
        ]),
        "timezone": "auto",
    })
    req = urllib.request.Request(
        f"{OPEN_METEO_URL}?{params}",
        headers={"User-Agent": "US-Aviation-Analytics-Portfolio/1.0"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        payload = json.loads(resp.read().decode("utf-8"))

    daily = payload["daily"]
    rows = []
    for i, dt in enumerate(daily["time"]):
        wcode = daily["weather_code"][i]
        precip = daily["precipitation_sum"][i] or 0.0
        snow = daily["snowfall_sum"][i] or 0.0
        gust = daily["wind_gusts_10m_max"][i] or 0.0
        # Severe operational weather threshold: heavy rain >=15mm, snow >=2cm, or gusts >=55 km/h
        is_severe = 1 if (precip >= 15.0 or snow >= 2.0 or gust >= 55.0) else 0

        rows.append((
            airport_code,
            dt,
            wcode,
            map_wmo_code(wcode),
            daily["temperature_2m_max"][i],
            daily["temperature_2m_min"][i],
            precip,
            snow,
            daily["wind_speed_10m_max"][i],
            gust,
            is_severe,
        ))
    return rows


def main():
    conn = get_connection()
    try:
        with conn.cursor() as cur:
            # 1. Build Star Schema & B-Tree Indexes
            print("Step 1/3: Building durable Star Schema & B-Tree indexes across 7M flights...")
            t0 = time.perf_counter()
            cur.execute(STAR_SQL_PATH.read_text(encoding="utf-8"))
            conn.commit()
            print(f"Star Schema built & indexed in {time.perf_counter() - t0:.2f}s\n")

            # 2. Identify Top 20 busiest origin hubs with coordinates
            cur.execute("""
                SELECT a.airport_code, a.city_name, a.latitude, a.longitude, COUNT(*) AS departures
                FROM fact_flights f
                JOIN dim_airports a ON f.origin_airport = a.airport_code
                WHERE a.latitude IS NOT NULL
                GROUP BY a.airport_code, a.city_name, a.latitude, a.longitude
                ORDER BY departures DESC
                LIMIT 20;
            """)
            top_hubs = cur.fetchall()
            print(f"Step 2/3: Fetching 2025 daily weather from Open-Meteo for Top {len(top_hubs)} US hubs...")

            all_weather_rows = []
            for idx, (code, city, lat, lon, deps) in enumerate(top_hubs, start=1):
                hub_rows = fetch_airport_weather_2025(code, float(lat), float(lon))
                all_weather_rows.extend(hub_rows)
                severe_days = sum(r[-1] for r in hub_rows)
                print(f"[{idx:02d}/20] {code} ({city:<22}) -> {len(hub_rows)} days | {severe_days:3d} severe weather days")
                time.sleep(0.25)  # Polite pacing for public API

            execute_values(
                cur,
                """
                INSERT INTO dim_airport_weather (
                    airport_code, weather_date, weather_code, weather_category,
                    temp_max_c, temp_min_c, precip_mm, snowfall_cm,
                    wind_max_kmh, wind_gust_max_kmh, is_severe_weather
                ) VALUES %s
                """,
                all_weather_rows,
            )
            cur.execute("ANALYZE dim_airport_weather;")
            conn.commit()
            print(f"\nLoaded {len(all_weather_rows):,} daily hub weather records into dim_airport_weather.\n")

            # 3. Fused Warehouse Audit
            print("Step 3/3: Running Fused Aviation + Weather Diagnostics...\n")

            cur.execute("""
                SELECT
                    a.airline_code,
                    a.airline_name,
                    COUNT(*) AS total_flights,
                    ROUND(100.0 * SUM(f.is_arr_del15) / NULLIF(COUNT(*) - SUM(f.is_cancelled), 0), 2) AS arr_delay_pct,
                    ROUND(100.0 * SUM(f.is_cancelled) / COUNT(*), 2) AS cancel_pct,
                    ROUND(AVG(f.schedule_padding_min), 2) AS avg_padding_min
                FROM fact_flights f
                JOIN dim_airlines a ON f.airline_code = a.airline_code
                GROUP BY a.airline_code, a.airline_name
                ORDER BY total_flights DESC;
            """)
            print("=== 2025 AIRLINE RELIABILITY & SCHEDULE PADDING (ALL 14 CARRIERS) ===")
            print(f"{'Code':<5} {'Airline':<22} {'Flights':>10} {'Del15%':>8} {'Canc%':>7} {'AvgPad(m)':>10}")
            for row in cur.fetchall():
                print(f"{row[0]:<5} {row[1]:<22} {row[2]:>10,} {row[3]:>7.2f}% {row[4]:>6.2f}% {row[5]:>10.2f}")

            cur.execute("""
                SELECT
                    CASE WHEN w.is_severe_weather = 1 THEN 'Severe Weather Day' ELSE 'Normal / Clear Day' END AS day_type,
                    COUNT(*) AS hub_flights,
                    ROUND(100.0 * SUM(f.is_arr_del15) / NULLIF(COUNT(*) - SUM(f.is_cancelled), 0), 2) AS delay_rate_pct,
                    ROUND(100.0 * SUM(f.is_cancelled) / COUNT(*), 2) AS cancel_rate_pct,
                    ROUND(AVG(CASE WHEN f.is_arr_del15 = 1 THEN f.controllable_delay_min END), 1) AS avg_controllable_min,
                    ROUND(AVG(CASE WHEN f.is_arr_del15 = 1 THEN f.uncontrollable_delay_min END), 1) AS avg_uncontrollable_min
                FROM fact_flights f
                JOIN dim_airport_weather w
                  ON f.origin_airport = w.airport_code
                 AND f.flight_date = w.weather_date
                GROUP BY 1
                ORDER BY 1;
            """)
            print("\n=== TOP 20 HUBS: FUSED OPEN-METEO WEATHER VS. DELAY DIAGNOSTICS ===")
            print(f"{'Day Condition':<20} {'Flights':>10} {'Del15%':>8} {'Canc%':>7} {'Ctrl(m)':>9} {'Unctrl(m)':>10}")
            for row in cur.fetchall():
                print(f"{row[0]:<20} {row[1]:>10,} {row[2]:>7.2f}% {row[3]:>6.2f}% {row[4]:>9.1f} {row[5]:>10.1f}")

    finally:
        conn.close()


if __name__ == "__main__":
    main()