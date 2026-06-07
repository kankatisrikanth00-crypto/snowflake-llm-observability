/* =============================================================================
   05_anomaly_detection.sql  —  SNOWFLAKE.ML.ANOMALY_DETECTION on cost & latency
   -----------------------------------------------------------------------------
   Trains an unsupervised anomaly model on a CLEAN history window, then scores the
   RECENT window — so the cost spike, latency spike, and (indirectly) the busy
   hours injected in 01 surface as flagged anomalies.

   Approach per metric:
     1. Build a DENSE hourly series (gap-filled with 0 via a time spine) — ML
        forecasting wants a regular, gap-free frequency.
     2. Split: train on hours older than 8 days, detect on the last 8 days
        (excluding the current partial hour).
     3. CREATE SNOWFLAKE.ML.ANOMALY_DETECTION (unsupervised: no LABEL_COLNAME).
     4. <model>!DETECT_ANOMALIES with a 0.99 prediction interval.

   DETECT_ANOMALIES returns: SERIES, TS, Y, FORECAST, LOWER_BOUND, UPPER_BOUND,
   IS_ANOMALY, PERCENTILE, DISTANCE.
============================================================================= */

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

-- ============================ COST =========================================

-- Dense hourly cost series (gap-filled) over the last 21 complete hours-days.
CREATE OR REPLACE VIEW COST_SERIES AS
WITH spine AS (
    SELECT DATEADD('hour', -SEQ4(), DATE_TRUNC('hour', CURRENT_TIMESTAMP()))::TIMESTAMP_NTZ AS ts
    FROM TABLE(GENERATOR(ROWCOUNT => 21*24))
)
SELECT s.ts, COALESCE(c.total_cost, 0)::FLOAT AS total_cost
FROM spine s
LEFT JOIN VW_HOURLY_COST c ON c.ts = s.ts;

CREATE OR REPLACE VIEW COST_TRAIN AS
SELECT ts, total_cost FROM COST_SERIES
WHERE ts <  DATEADD('day', -2, DATE_TRUNC('hour', CURRENT_TIMESTAMP()));

CREATE OR REPLACE VIEW COST_DETECT AS
SELECT ts, total_cost FROM COST_SERIES
WHERE ts >= DATEADD('day', -2, DATE_TRUNC('hour', CURRENT_TIMESTAMP()))
  AND ts <  DATE_TRUNC('hour', CURRENT_TIMESTAMP());   -- drop partial current hour

CREATE OR REPLACE SNOWFLAKE.ML.ANOMALY_DETECTION cost_anomaly_model(
    INPUT_DATA        => TABLE(COST_TRAIN),
    TIMESTAMP_COLNAME => 'TS',
    TARGET_COLNAME    => 'TOTAL_COST',
    LABEL_COLNAME     => ''           -- unsupervised
);

CREATE OR REPLACE TABLE COST_ANOMALIES AS
SELECT * FROM TABLE(
    cost_anomaly_model!DETECT_ANOMALIES(
        INPUT_DATA        => TABLE(COST_DETECT),
        TIMESTAMP_COLNAME => 'TS',
        TARGET_COLNAME    => 'TOTAL_COST',
        CONFIG_OBJECT     => OBJECT_CONSTRUCT('prediction_interval', 0.99)
    )
);

-- ============================ LATENCY ======================================

CREATE OR REPLACE VIEW LATENCY_SERIES AS
WITH spine AS (
    SELECT DATEADD('hour', -SEQ4(), DATE_TRUNC('hour', CURRENT_TIMESTAMP()))::TIMESTAMP_NTZ AS ts
    FROM TABLE(GENERATOR(ROWCOUNT => 21*24))
)
SELECT s.ts, COALESCE(l.p90_latency, 0)::FLOAT AS p90_latency
FROM spine s
LEFT JOIN VW_HOURLY_LATENCY l ON l.ts = s.ts;

CREATE OR REPLACE VIEW LATENCY_TRAIN AS
SELECT ts, p90_latency FROM LATENCY_SERIES
WHERE ts <  DATEADD('day', -2, DATE_TRUNC('hour', CURRENT_TIMESTAMP()));

CREATE OR REPLACE VIEW LATENCY_DETECT AS
SELECT ts, p90_latency FROM LATENCY_SERIES
WHERE ts >= DATEADD('day', -2, DATE_TRUNC('hour', CURRENT_TIMESTAMP()))
  AND ts <  DATE_TRUNC('hour', CURRENT_TIMESTAMP());   -- drop partial current hour

CREATE OR REPLACE SNOWFLAKE.ML.ANOMALY_DETECTION latency_anomaly_model(
    INPUT_DATA        => TABLE(LATENCY_TRAIN),
    TIMESTAMP_COLNAME => 'TS',
    TARGET_COLNAME    => 'P90_LATENCY',
    LABEL_COLNAME     => ''           -- unsupervised
);

CREATE OR REPLACE TABLE LATENCY_ANOMALIES AS
SELECT * FROM TABLE(
    latency_anomaly_model!DETECT_ANOMALIES(
        INPUT_DATA        => TABLE(LATENCY_DETECT),
        TIMESTAMP_COLNAME => 'TS',
        TARGET_COLNAME    => 'P90_LATENCY',
        CONFIG_OBJECT     => OBJECT_CONSTRUCT('prediction_interval', 0.99)
    )
);

-- ============================ UNIFIED ======================================
-- One view the dashboard and alerts read: every scored hour, anomalies first.
-- is_high = a SPIKE (actual above the upper bound). For cost/latency monitoring
-- we alert on spikes, not dips — and this also drops the few "anomalously low"
-- points the autoregressive forecaster emits in the hours just after a spike.
CREATE OR REPLACE VIEW VW_ANOMALIES AS
SELECT 'cost'    AS metric, ts, ROUND(y,4) AS actual, ROUND(forecast,4) AS forecast,
       ROUND(lower_bound,4) AS lower_bound, ROUND(upper_bound,4) AS upper_bound,
       is_anomaly, (is_anomaly AND y > upper_bound) AS is_high, ROUND(distance,2) AS distance
FROM COST_ANOMALIES
UNION ALL
SELECT 'latency' AS metric, ts, ROUND(y,1), ROUND(forecast,1),
       ROUND(lower_bound,1), ROUND(upper_bound,1), is_anomaly,
       (is_anomaly AND y > upper_bound) AS is_high, ROUND(distance,2)
FROM LATENCY_ANOMALIES;

-- What did we catch? (spikes only)
SELECT metric, ts, actual, forecast, upper_bound, distance
FROM   VW_ANOMALIES
WHERE  is_high
ORDER  BY metric, ts;
