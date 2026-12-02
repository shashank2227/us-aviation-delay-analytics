-- Showcases CTEs, Window Functions (RANK, rolling averages), and Multi-Table Weather Joins

DROP TABLE IF EXISTS
    mart_monthly_carrier_kpi,
    mart_hub_weather_daily,
    mart_hourly_delay_cascade,
    mart_route_bottlenecks;

-- ============================================================================
-- MART 1: Monthly Carrier Reliability, Delay Root Causes & Schedule Padding
-- Powers View 1 (Executive Reliability & Schedule Padding Scorecard)
-- ============================================================================
CREATE TABLE mart_monthly_carrier_kpi AS
WITH monthly_base AS (
    SELECT
        d.year_month,
        d.month_num,
        d.month_short,
        d.season,
        a.airline_code,
        a.airline_name,
        a.carrier_tier,
        COUNT(*)                                                    AS total_flights,
        SUM(f.is_cancelled)                                         AS cancelled_flights,
        SUM(f.is_diverted)                                          AS diverted_flights,
        COUNT(*) - SUM(f.is_cancelled)                              AS operated_flights,
        SUM(f.is_arr_del15)                                         AS delayed_15_flights,
        SUM(f.is_dep_del15)                                         AS dep_delayed_15_flights,
        ROUND(AVG(f.arr_delay), 2)                                  AS avg_arr_delay_min,
        ROUND(AVG(f.schedule_padding_min), 2)                       AS avg_schedule_padding_min,
        ROUND(AVG(f.taxi_out), 2)                                   AS avg_taxi_out_min,
        ROUND(SUM(f.carrier_delay), 1)                              AS carrier_delay_min,
        ROUND(SUM(f.late_aircraft_delay), 1)                        AS late_aircraft_delay_min,
        ROUND(SUM(f.weather_delay), 1)                              AS weather_delay_min,
        ROUND(SUM(f.nas_delay), 1)                                  AS nas_delay_min,
        ROUND(SUM(f.security_delay), 1)                             AS security_delay_min,
        ROUND(SUM(f.controllable_delay_min), 1)                     AS controllable_delay_min,
        ROUND(SUM(f.uncontrollable_delay_min), 1)                   AS uncontrollable_delay_min
    FROM fact_flights f
    JOIN dim_date d     ON f.flight_date = d.flight_date
    JOIN dim_airlines a ON f.airline_code = a.airline_code
    GROUP BY 1, 2, 3, 4, 5, 6, 7
)
SELECT
    *,
    ROUND(100.0 * delayed_15_flights / NULLIF(operated_flights, 0), 2) AS arr_delay_rate_pct,
    ROUND(100.0 * cancelled_flights / NULLIF(total_flights, 0), 2)     AS cancel_rate_pct,
    ROUND(
        100.0 * controllable_delay_min
        / NULLIF(controllable_delay_min + uncontrollable_delay_min, 0),
        2
    ) AS controllable_share_pct,
    -- Window Function: Monthly Reliability Rank (1 = lowest arrival delay rate)
    RANK() OVER (
        PARTITION BY year_month
        ORDER BY (100.0 * delayed_15_flights / NULLIF(operated_flights, 0)) ASC
    ) AS monthly_reliability_rank,
    -- Window Function: 3-Month Rolling Arrival Delay % per Carrier
    ROUND(
        AVG(100.0 * delayed_15_flights / NULLIF(operated_flights, 0)) OVER (
            PARTITION BY airline_code
            ORDER BY month_num
            ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
        ),
        2
    ) AS rolling_3m_delay_pct
FROM monthly_base;


-- ============================================================================
-- MART 2: Top 20 US Hubs Daily Operations Fused with Open-Meteo Weather
-- Powers View 2 (Hub Congestion Map & Weather Stress-Test Diagnostics)
-- ============================================================================
CREATE TABLE mart_hub_weather_daily AS
SELECT
    w.weather_date                                                  AS flight_date,
    d.month_num,
    d.month_short,
    d.season,
    d.day_short,
    d.is_weekend,
    w.airport_code,
    ap.city_name,
    ap.state_code,
    ap.latitude,
    ap.longitude,
    w.weather_category,
    w.is_severe_weather,
    CASE WHEN w.is_severe_weather = 1 THEN 'Severe Weather' ELSE 'Normal / Clear' END AS weather_regime,
    w.temp_max_c,
    w.temp_min_c,
    w.precip_mm,
    w.snowfall_cm,
    w.wind_max_kmh,
    w.wind_gust_max_kmh,
    COUNT(*)                                                        AS departures,
    SUM(f.is_cancelled)                                             AS cancelled_flights,
    COUNT(*) - SUM(f.is_cancelled)                                  AS operated_flights,
    SUM(f.is_dep_del15)                                             AS dep_delayed_15,
    SUM(f.is_arr_del15)                                             AS arr_delayed_15,
    ROUND(100.0 * SUM(f.is_arr_del15) / NULLIF(COUNT(*) - SUM(f.is_cancelled), 0), 2) AS arr_delay_rate_pct,
    ROUND(100.0 * SUM(f.is_cancelled) / NULLIF(COUNT(*), 0), 2)     AS cancel_rate_pct,
    ROUND(AVG(f.taxi_out), 2)                                       AS avg_taxi_out_min,
    ROUND(SUM(f.controllable_delay_min), 1)                         AS controllable_delay_min,
    ROUND(SUM(f.uncontrollable_delay_min), 1)                       AS uncontrollable_delay_min,
    ROUND(SUM(f.weather_delay), 1)                                  AS reported_weather_delay_min,
    ROUND(SUM(f.nas_delay), 1)                                      AS nas_delay_min
FROM fact_flights f
JOIN dim_airport_weather w
  ON f.origin_airport = w.airport_code
 AND f.flight_date = w.weather_date
JOIN dim_airports ap ON w.airport_code = ap.airport_code
JOIN dim_date d      ON w.weather_date = d.flight_date
GROUP BY
    w.weather_date, d.month_num, d.month_short, d.season, d.day_short, d.is_weekend,
    w.airport_code, ap.city_name, ap.state_code, ap.latitude, ap.longitude,
    w.weather_category, w.is_severe_weather, w.temp_max_c, w.temp_min_c,
    w.precip_mm, w.snowfall_cm, w.wind_max_kmh, w.wind_gust_max_kmh;


-- ============================================================================
-- MART 3: Hourly Delay Propagation ("The Snowball Effect") by Airline & Season
-- Powers View 3 (Intra-Day Cascade Curve & Late-Aircraft Ripple Diagnostics)
-- ============================================================================
CREATE TABLE mart_hourly_delay_cascade AS
SELECT
    f.dep_hour,
    a.airline_code,
    a.airline_name,
    a.carrier_tier,
    d.season,
    CASE WHEN d.is_weekend = 1 THEN 'Weekend' ELSE 'Weekday' END    AS day_type,
    COUNT(*)                                                        AS total_flights,
    COUNT(*) - SUM(f.is_cancelled)                                  AS operated_flights,
    SUM(f.is_arr_del15)                                             AS delayed_15_flights,
    ROUND(100.0 * SUM(f.is_arr_del15) / NULLIF(COUNT(*) - SUM(f.is_cancelled), 0), 2) AS arr_delay_rate_pct,
    ROUND(AVG(f.dep_delay_minutes), 2)                              AS avg_dep_delay_min,
    ROUND(AVG(f.arr_delay_minutes), 2)                              AS avg_arr_delay_min,
    ROUND(AVG(f.late_aircraft_delay), 2)                            AS avg_late_aircraft_min,
    ROUND(AVG(f.carrier_delay), 2)                                  AS avg_carrier_delay_min,
    ROUND(AVG(f.taxi_out), 2)                                       AS avg_taxi_out_min
FROM fact_flights f
JOIN dim_airlines a ON f.airline_code = a.airline_code
JOIN dim_date d     ON f.flight_date = d.flight_date
WHERE f.dep_hour IS NOT NULL
GROUP BY 1, 2, 3, 4, 5, 6;


-- ============================================================================
-- MART 4: Top 150 Busiest US Routes — Congestion, Padding & Controllable Loss
-- Powers View 3 (Route Watchlist Table & Tarmac Bottleneck Quadrant)
-- ============================================================================
CREATE TABLE mart_route_bottlenecks AS
WITH route_stats AS (
    SELECT
        f.origin_airport || ' -> ' || f.dest_airport                AS route_code,
        f.origin_airport,
        o.city_name                                                 AS origin_city,
        f.dest_airport,
        dst.city_name                                               AS dest_city,
        ROUND(AVG(f.distance), 0)                                   AS distance_miles,
        COUNT(*)                                                    AS total_flights,
        COUNT(*) - SUM(f.is_cancelled)                              AS operated_flights,
        SUM(f.is_cancelled)                                         AS cancelled_flights,
        SUM(f.is_arr_del15)                                         AS delayed_15_flights,
        ROUND(100.0 * SUM(f.is_arr_del15) / NULLIF(COUNT(*) - SUM(f.is_cancelled), 0), 2) AS arr_delay_rate_pct,
        ROUND(100.0 * SUM(f.is_cancelled) / NULLIF(COUNT(*), 0), 2) AS cancel_rate_pct,
        ROUND(AVG(f.arr_delay_minutes), 2)                          AS avg_arr_delay_min,
        ROUND(AVG(f.taxi_out), 2)                                   AS avg_origin_taxi_out_min,
        ROUND(AVG(f.schedule_padding_min), 2)                       AS avg_schedule_padding_min,
        ROUND(SUM(f.controllable_delay_min) / 60.0, 1)              AS controllable_delay_hours,
        ROUND(SUM(f.uncontrollable_delay_min) / 60.0, 1)            AS uncontrollable_delay_hours
    FROM fact_flights f
    JOIN dim_airports o   ON f.origin_airport = o.airport_code
    JOIN dim_airports dst ON f.dest_airport = dst.airport_code
    GROUP BY 1, 2, 3, 4, 5
),
ranked AS (
    SELECT
        *,
        RANK() OVER (ORDER BY total_flights DESC)                   AS volume_rank,
        RANK() OVER (ORDER BY arr_delay_rate_pct DESC)              AS delay_severity_rank
    FROM route_stats
    WHERE total_flights >= 3000
)
SELECT *
FROM ranked
WHERE volume_rank <= 150
ORDER BY volume_rank;