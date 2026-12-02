```markdown
# US Aviation Delay & Operational Bottleneck Analytics (2025)

An end-to-end aviation operations analytics platform built on **PostgreSQL**, **Python**, and **Tableau**. The pipeline ingests ~7 million 2025 US Bureau of Transportation Statistics (BTS) flight records (~1.4 GB), enriches the Top 20 busiest US hubs with daily meteorological observations from the **Open-Meteo Historical Weather API**, models a B-Tree indexed Star Schema and four analytical marts, and delivers a 3-dashboard interactive Tableau suite.

[![Tableau](https://img.shields.io/badge/Tableau-Packaged_Workbook_(.twbx)-E97627?style=for-the-badge&logo=tableau&logoColor=white)](tableau/us_aviation_delay_analytics.twbx)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-Star_Schema_%26_Marts-336791?style=for-the-badge&logo=postgresql&logoColor=white)](sql/)
[![Python](https://img.shields.io/badge/Python-ETL_%26_API_Ingestion-3776AB?style=for-the-badge&logo=python&logoColor=white)](python/)

---

## Dashboard Architecture

### 1. Carrier Reliability & Root-Cause Breakdown
* **Headline KPIs:** Total Flights, Arrival Delay %, Cancellation %, Controllable Delay Share %, and Avg Schedule Padding (min).
* **Visuals & Interactivity:** Schedule Padding vs. Arrival Delay Scatter Plot, Dynamic 2025 Monthly Trend (`Select Metric` parameter switching across rates and padding minutes with a fleet average reference line), and 100% Stacked Delay Root-Cause Share by Airline. Cross-filtered by `Season`, `Carrier Tier`, and direct chart selection.

![Carrier Reliability Dashboard](assets/dashboard_1_reliability.png)

### 2. Hub Weather Resilience
* **Headline KPIs:** Hub Departures, Clear-Sky Delay %, Severe-Weather Delay %, and Weather Delay Lift.
* **Visuals & Interactivity:** Geographic Hub Weather Map, Clear-Sky vs. Severe-Weather Dumbbell Comparison across the Top 20 US hubs, and Weather Category Impact breakdown (`Clear / Partly Cloudy`, `Rain / Showers`, `Snow / Blizzard`, `Fog`, `Thunderstorm`).

![Hub Weather Resilience Dashboard](assets/dashboard_2_weather_hubs.png)

### 3. Intraday Cascade & Route Bottlenecks
* **Headline KPIs:** Evening Cascade Lift and Weighted Avg Taxi-Out Time (min).
* **Visuals & Interactivity:** Intraday Arrival Delay & Late-Aircraft Propagation Curve (`05:00–23:00` highlighting the `16:00–20:00` peak cascade window), Top Bottleneck Routes ranking, and Ground Taxi-Out vs. Arrival Delay Scatter Plot across the 150 busiest US routes.

![Cascade and Route Bottlenecks Dashboard](assets/dashboard_3_cascade_routes.png)

---

## Key Operational Findings

* **Controllable Causes Drive 50%–95% of Delay Minutes:** Across all major US carriers, controllable operational factors (**Carrier** + **Late Aircraft** propagation) account for **50.4% to 95.1%** of total delay minutes—led by Hawaiian Airlines (**95.1%**), Frontier Airlines (**78.1%**), and Southwest Airlines (**77.5%**)—making turnaround discipline and schedule buffer design primary levers over external ATC or weather disruptions.
* **Severe Weather Multiplies Hub Delay Rates Up to 3.5x:** Clear-sky arrival delay rates cluster between **14% and 22%** across the Top 20 US hubs, whereas severe weather (precipitation ≥ 15 mm, snowfall ≥ 2 cm, or wind gusts ≥ 55 km/h) spikes **Atlanta (ATL)** delays from **18.1% to 63.5%**, followed by **DFW (~46%)** and **ORD (~43%)**. Sunbelt and West Coast hubs (**LAS, LAX, MCO, MIA, PHX, SFO**) recorded zero severe-weather days in 2025.
* **The Evening Delay Snowball (`16:00–20:00`):** Arrival delay rates nearly quadruple across the operating day—climbing from an **8.8%** morning trough at `05:00` to **32.5%** by `19:00`—as late-aircraft ripple share peaks at **~48%** during evening bank departures.
* **Seasonal Peaks & Ground Congestion:** Summer (`Jun–Jul`) and December holiday travel drive system-wide delay spikes across Legacy, Low-Cost/ULCC, and Regional carriers, while high-volume routes with average origin taxi-out times above 20 minutes experience persistent tarmac congestion bottlenecks.

---

## Data Architecture & SQL Modeling

1. **High-Throughput Staging (`sql/01_create_staging_table.sql`):** Streams 12 monthly BTS CSVs into an `UNLOGGED` PostgreSQL staging table (`stg_flights_raw`) via `COPY FROM STDIN`, bypassing WAL overhead for ~2x faster bulk ingestion.
2. **Indexed Star Schema (`sql/02_build_star_schema.sql`):** Cleans raw timestamps, computes `schedule_padding_min` (`crs_elapsed_time - actual_elapsed_time`) and controllable vs. uncontrollable delay splits, builds `fact_flights` alongside `dim_date`, `dim_airlines`, `dim_airports`, and `dim_airport_weather`, and applies B-Tree indexes on date, airline, origin, and destination keys.
3. **Analytical Marts (`sql/03_analytics_marts.sql`):** Aggregates ~7 million flight records into four grain-specific marts using CTEs and window functions (`RANK()` and 3-month rolling averages):

| Mart Table | Grain | Analytical Purpose |
| :--- | :--- | :--- |
| `mart_monthly_carrier_kpi` | Carrier × Month × Season | Powers Dashboard 1 KPIs, monthly trend lines, rolling 3-month delay metrics, and root-cause shares |
| `mart_hub_weather_daily` | Origin Hub × Date × Weather Regime | Fuses hub departures with Open-Meteo daily observations to quantify clear-sky vs. severe-weather lift |
| `mart_hourly_delay_cascade` | Departure Hour × Carrier × Season × Day Type | Measures intraday delay accumulation and late-aircraft ripple propagation (`05:00–23:00`) |
| `mart_route_bottlenecks` | Origin–Destination Route (Top 150, ≥3,000 flights) | Ranks high-volume routes by arrival delay severity, origin taxi-out congestion, and controllable delay hours |

---

## Data Sources

Raw datasets are excluded from version control due to size (~1.4 GB), while processed extracts are packaged inside `tableau/us_aviation_delay_analytics.twbx`:

* **Flight Operations:** [US Bureau of Transportation Statistics (BTS) Airline On-Time Performance Database](https://www.transtats.bts.gov/) — 12 monthly files covering January–December 2025.
* **Hub Weather:** [Open-Meteo Historical Weather API](https://open-meteo.com/en/docs/historical-weather-api) — automated daily weather observations pulled via Python for the Top 20 busiest US hub airports.

---

## Repository Structure

```text
us-aviation-delay-analytics/
├── assets/
│   ├── dashboard_1_reliability.png
│   ├── dashboard_2_weather_hubs.png
│   └── dashboard_3_cascade_routes.png
├── python/
│   ├── 01_load_bts_to_postgres.py       # Bulk streams raw BTS CSVs into PostgreSQL via COPY
│   ├── 02_build_star_and_weather.py     # Builds Star Schema + ingests 2025 Open-Meteo hub weather
│   └── 03_export_tableau_marts.py       # Builds 4 analytical marts & exports CSV extracts
├── sql/
│   ├── 01_create_staging_table.sql      # UNLOGGED staging DDL
│   ├── 02_build_star_schema.sql         # Fact/Dimension transformations & B-Tree indexes
│   └── 03_analytics_marts.sql           # CTE & window-function analytical marts
├── tableau/
│   └── us_aviation_delay_analytics.twbx # Self-contained Tableau workbook with packaged extracts
├── .gitignore
├── requirements.txt
└── README.md

```

---

## How to Run

### Option A: Explore the Dashboards Immediately (No Database Required)

1. Clone the repository:
```bash
git clone [https://github.com/shashank2227/us-aviation-delay-analytics.git](https://github.com/shashank2227/us-aviation-delay-analytics.git)

```


2. Open `tableau/us_aviation_delay_analytics.twbx` in **Tableau Desktop** or **Tableau Public**—all four mart extracts are embedded inside the packaged workbook.

### Option B: Reproduce the PostgreSQL + Python Pipeline

1. Install the PostgreSQL adapter:
```bash
pip install -r requirements.txt

```


2. Place the 12 monthly 2025 BTS CSV files (`flight_delays_2025_01.csv` … `flight_delays_2025_12.csv`) inside `data/raw/` and create a local PostgreSQL database named `aviation_ops_db`.
3. Run the three-stage ETL pipeline in order (scripts prompt for your PostgreSQL password or read `PG_PASSWORD` from the environment):
```bash
python python/01_load_bts_to_postgres.py
python python/02_build_star_and_weather.py
python python/03_export_tableau_marts.py

```



---

## Author

**Shashank Sinha** — Data Analytics & BI Portfolio
[![LinkedIn](https://img.shields.io/badge/LinkedIn-0A66C2?style=for-the-badge&logo=linkedin&logoColor=white)](https://www.linkedin.com/in/shashank-sinha-428535198)
[![Gmail](https://img.shields.io/badge/Gmail-EA4335?style=for-the-badge&logo=gmail&logoColor=white)](mailto:shashank2227@gmail.com)

```

```