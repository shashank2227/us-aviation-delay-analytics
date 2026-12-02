-- Sprint 3: Transform UNLOGGED raw staging data into a durable, indexed Star Schema

DROP TABLE IF EXISTS fact_flights, dim_airport_weather, dim_airports, dim_airlines, dim_date CASCADE;

-- 1. Date Dimension (Full Calendar Year 2025)
CREATE TABLE dim_date AS
SELECT
    d::DATE                                                AS flight_date,
    EXTRACT(YEAR FROM d)::SMALLINT                         AS year,
    EXTRACT(QUARTER FROM d)::SMALLINT                      AS quarter,
    EXTRACT(MONTH FROM d)::SMALLINT                        AS month_num,
    TO_CHAR(d, 'Mon')                                      AS month_short,
    TO_CHAR(d, 'YYYY-MM')                                  AS year_month,
    EXTRACT(ISODOW FROM d)::SMALLINT                       AS day_of_week,
    TO_CHAR(d, 'Dy')                                       AS day_short,
    CASE WHEN EXTRACT(ISODOW FROM d) IN (6, 7) THEN 1 ELSE 0 END AS is_weekend,
    CASE
        WHEN EXTRACT(MONTH FROM d) IN (12, 1, 2) THEN 'Winter'
        WHEN EXTRACT(MONTH FROM d) IN (3, 4, 5)  THEN 'Spring'
        WHEN EXTRACT(MONTH FROM d) IN (6, 7, 8)  THEN 'Summer'
        ELSE 'Fall'
    END                                                    AS season
FROM generate_series('2025-01-01'::DATE, '2025-12-31'::DATE, '1 day'::INTERVAL) AS d;

ALTER TABLE dim_date ADD PRIMARY KEY (flight_date);


-- 2. Airline Dimension (Maps BTS IATA codes to official names & carrier business model)
CREATE TABLE dim_airlines AS
SELECT DISTINCT
    TRIM(reporting_airline) AS airline_code,
    CASE TRIM(reporting_airline)
        WHEN 'AA' THEN 'American Airlines'
        WHEN 'DL' THEN 'Delta Air Lines'
        WHEN 'UA' THEN 'United Airlines'
        WHEN 'WN' THEN 'Southwest Airlines'
        WHEN 'AS' THEN 'Alaska Airlines'
        WHEN 'B6' THEN 'JetBlue Airways'
        WHEN 'NK' THEN 'Spirit Airlines'
        WHEN 'F9' THEN 'Frontier Airlines'
        WHEN 'G4' THEN 'Allegiant Air'
        WHEN 'HA' THEN 'Hawaiian Airlines'
        WHEN 'OO' THEN 'SkyWest Airlines'
        WHEN 'YX' THEN 'Republic Airways'
        WHEN 'MQ' THEN 'Envoy Air'
        WHEN 'OH' THEN 'PSA Airlines'
        WHEN '9E' THEN 'Endeavor Air'
        WHEN 'YV' THEN 'Mesa Airlines'
        WHEN 'QX' THEN 'Horizon Air'
        ELSE TRIM(reporting_airline)
    END AS airline_name,
    CASE TRIM(reporting_airline)
        WHEN 'AA' THEN 'Legacy Network'
        WHEN 'DL' THEN 'Legacy Network'
        WHEN 'UA' THEN 'Legacy Network'
        WHEN 'AS' THEN 'Legacy Network'
        WHEN 'HA' THEN 'Legacy Network'
        WHEN 'WN' THEN 'Low-Cost / ULCC'
        WHEN 'B6' THEN 'Low-Cost / ULCC'
        WHEN 'NK' THEN 'Low-Cost / ULCC'
        WHEN 'F9' THEN 'Low-Cost / ULCC'
        WHEN 'G4' THEN 'Low-Cost / ULCC'
        ELSE 'Regional Partner'
    END AS carrier_tier
FROM stg_flights_raw
WHERE reporting_airline IS NOT NULL;

ALTER TABLE dim_airlines ADD PRIMARY KEY (airline_code);


-- 3. Airport Dimension (All US airports + exact coordinates for Top 35 Hubs)
CREATE TABLE dim_airports AS
WITH all_airports AS (
    SELECT TRIM(origin) AS airport_code, origin_city_name AS city_name, origin_state AS state_code
    FROM stg_flights_raw
    UNION ALL
    SELECT TRIM(dest) AS airport_code, dest_city_name AS city_name, dest_state AS state_code
    FROM stg_flights_raw
),
deduped AS (
    SELECT
        airport_code,
        MAX(city_name)  AS city_name,
        MAX(state_code) AS state_code
    FROM all_airports
    WHERE airport_code IS NOT NULL
    GROUP BY airport_code
),
hub_coords(airport_code, latitude, longitude) AS (
    VALUES
        ('ATL', 33.6407, -84.4277), ('DFW', 32.8998, -97.0403), ('DEN', 39.8561, -104.6737),
        ('ORD', 41.9742, -87.9073), ('LAX', 33.9416, -118.4085), ('CLT', 35.2140, -80.9431),
        ('LAS', 36.0840, -115.1537), ('PHX', 33.4342, -112.0116), ('MCO', 28.4312, -81.3081),
        ('SEA', 47.4502, -122.3088), ('MIA', 25.7959, -80.2870), ('IAH', 29.9902, -95.3368),
        ('JFK', 40.6413, -73.7781), ('EWR', 40.6895, -74.1745), ('SFO', 37.6213, -122.3790),
        ('BOS', 42.3656, -71.0096), ('MSP', 44.8848, -93.2223), ('DTW', 42.2162, -83.3554),
        ('FLL', 26.0742, -80.1506), ('PHL', 39.8744, -75.2424), ('LGA', 40.7769, -73.8740),
        ('BWI', 39.1774, -76.6684), ('SLC', 40.7899, -111.9791), ('DCA', 38.8512, -77.0402),
        ('SAN', 32.7338, -117.1933), ('IAD', 38.9531, -77.4565), ('TPA', 27.9755, -82.5332),
        ('BNA', 36.1263, -86.6774), ('AUS', 30.1975, -97.6664), ('MDW', 41.7868, -87.7522),
        ('DAL', 32.8481, -96.8518), ('HNL', 21.3187, -157.9225), ('PDX', 45.5898, -122.5951),
        ('STL', 38.7487, -90.3700), ('RDU', 35.8801, -78.7880)
)
SELECT
    d.airport_code,
    d.city_name,
    d.state_code,
    c.latitude,
    c.longitude
FROM deduped d
LEFT JOIN hub_coords c ON d.airport_code = c.airport_code;

ALTER TABLE dim_airports ADD PRIMARY KEY (airport_code);


-- 4. Core Fact Table (Clean types + Operational Delay & Schedule Padding KPIs)
CREATE TABLE fact_flights AS
SELECT
    flight_date,
    TRIM(reporting_airline)                                         AS airline_code,
    TRIM(flight_number)                                             AS flight_number,
    TRIM(origin)                                                    AS origin_airport,
    TRIM(dest)                                                      AS dest_airport,
    CASE
        WHEN NULLIF(TRIM(crs_dep_time), '') IS NULL THEN NULL
        WHEN TRIM(crs_dep_time) = '2400' THEN 0
        ELSE LEAST(23, GREATEST(0, FLOOR(CAST(TRIM(crs_dep_time) AS NUMERIC) / 100)::INT))
    END::SMALLINT                                                   AS dep_hour,
    COALESCE(dep_delay, 0)::NUMERIC(8, 2)                           AS dep_delay,
    COALESCE(dep_delay_minutes, 0)::NUMERIC(8, 2)                   AS dep_delay_minutes,
    CASE WHEN COALESCE(dep_del15, 0) >= 1 THEN 1 ELSE 0 END::SMALLINT AS is_dep_del15,
    taxi_out,
    taxi_in,
    COALESCE(arr_delay, 0)::NUMERIC(8, 2)                           AS arr_delay,
    COALESCE(arr_delay_minutes, 0)::NUMERIC(8, 2)                   AS arr_delay_minutes,
    CASE WHEN COALESCE(arr_del15, 0) >= 1 THEN 1 ELSE 0 END::SMALLINT AS is_arr_del15,
    CASE WHEN COALESCE(cancelled, 0) >= 1 THEN 1 ELSE 0 END::SMALLINT AS is_cancelled,
    CASE NULLIF(TRIM(cancellation_code), '')
        WHEN 'A' THEN 'Carrier'
        WHEN 'B' THEN 'Weather'
        WHEN 'C' THEN 'National Air System'
        WHEN 'D' THEN 'Security'
        ELSE NULL
    END                                                             AS cancellation_reason,
    CASE WHEN COALESCE(diverted, 0) >= 1 THEN 1 ELSE 0 END::SMALLINT AS is_diverted,
    crs_elapsed_time,
    actual_elapsed_time,
    air_time,
    distance,
    -- Positive = completed faster than scheduled (schedule padding / recovery)
    CASE
        WHEN COALESCE(cancelled, 0) = 0 AND COALESCE(diverted, 0) = 0
             AND crs_elapsed_time IS NOT NULL AND actual_elapsed_time IS NOT NULL
        THEN (crs_elapsed_time - actual_elapsed_time)
        ELSE NULL
    END::NUMERIC(8, 2)                                              AS schedule_padding_min,
    COALESCE(carrier_delay, 0)::NUMERIC(8, 2)                       AS carrier_delay,
    COALESCE(weather_delay, 0)::NUMERIC(8, 2)                       AS weather_delay,
    COALESCE(nas_delay, 0)::NUMERIC(8, 2)                           AS nas_delay,
    COALESCE(security_delay, 0)::NUMERIC(8, 2)                      AS security_delay,
    COALESCE(late_aircraft_delay, 0)::NUMERIC(8, 2)                 AS late_aircraft_delay,
    -- Controllable (Carrier + Late Aircraft ripple) vs Uncontrollable (Weather + NAS + Security)
    (COALESCE(carrier_delay, 0) + COALESCE(late_aircraft_delay, 0))::NUMERIC(8, 2) AS controllable_delay_min,
    (COALESCE(weather_delay, 0) + COALESCE(nas_delay, 0) + COALESCE(security_delay, 0))::NUMERIC(8, 2) AS uncontrollable_delay_min
FROM stg_flights_raw;

-- 5. Post-Build Analytical B-Tree Indexes
CREATE INDEX idx_fact_flight_date  ON fact_flights (flight_date);
CREATE INDEX idx_fact_airline      ON fact_flights (airline_code);
CREATE INDEX idx_fact_origin_date  ON fact_flights (origin_airport, flight_date);
CREATE INDEX idx_fact_dest         ON fact_flights (dest_airport);

-- 6. Weather Dimension Table (Populated via Open-Meteo API in Python)
CREATE TABLE dim_airport_weather (
    airport_code       VARCHAR(5)    NOT NULL REFERENCES dim_airports(airport_code),
    weather_date       DATE          NOT NULL REFERENCES dim_date(flight_date),
    weather_code       SMALLINT,
    weather_category   VARCHAR(30),
    temp_max_c         NUMERIC(5, 1),
    temp_min_c         NUMERIC(5, 1),
    precip_mm          NUMERIC(6, 1),
    snowfall_cm        NUMERIC(6, 1),
    wind_max_kmh       NUMERIC(5, 1),
    wind_gust_max_kmh  NUMERIC(5, 1),
    is_severe_weather  SMALLINT      NOT NULL,
    PRIMARY KEY (airport_code, weather_date)
);

ANALYZE dim_date;
ANALYZE dim_airlines;
ANALYZE dim_airports;
ANALYZE fact_flights;