/* =============================================================================
   04_metrics_views.sql  —  BI-ready reporting views + ML input series
   -----------------------------------------------------------------------------
   Clean, documented, wide views that Sigma / Tableau / Power BI can connect to
   directly (see ../bi/reporting_views.md), and the single-series hourly views the
   anomaly detector (05) trains and scores on.

   Metrics: cost (daily/hourly), latency percentiles, error rate, model mix,
   blended cost per 1K tokens, and a one-row KPI summary for the dashboard header.
============================================================================= */

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

-- Daily cost & volume by source/app/model -------------------------------------
CREATE OR REPLACE VIEW VW_COST_DAILY AS
SELECT
    usage_hour::DATE        AS usage_date,
    source, app_name, model,
    SUM(calls)              AS calls,
    SUM(total_tokens)       AS total_tokens,
    SUM(cost_usd)           AS cost_usd
FROM VW_LLM_TELEMETRY
GROUP BY 1,2,3,4;

-- Latency percentiles (generic events only — Cortex carries no latency) --------
CREATE OR REPLACE VIEW VW_LATENCY_PERCENTILES AS
SELECT
    DATE_TRUNC('hour', event_ts)                                   AS usage_hour,
    app_name, model,
    COUNT(*)                                                       AS calls,
    ROUND(PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY latency_ms))AS p50_ms,
    ROUND(PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY latency_ms))AS p90_ms,
    ROUND(PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY latency_ms))AS p99_ms,
    ROUND(AVG(latency_ms))                                         AS avg_ms
FROM LLM_EVENTS
WHERE status = 'success'
GROUP BY 1,2,3;

-- Error rate by day / app -----------------------------------------------------
CREATE OR REPLACE VIEW VW_ERROR_RATE AS
SELECT
    event_ts::DATE                                          AS usage_date,
    app_name,
    COUNT(*)                                                AS calls,
    SUM(IFF(status='error',1,0))                            AS errors,
    ROUND(100.0 * SUM(IFF(status='error',1,0)) / COUNT(*), 2) AS error_pct
FROM LLM_EVENTS
GROUP BY 1,2;

-- Model mix: share of spend & tokens ------------------------------------------
CREATE OR REPLACE VIEW VW_MODEL_MIX AS
SELECT
    model,
    SUM(total_tokens)                                           AS total_tokens,
    SUM(cost_usd)                                               AS cost_usd,
    ROUND(100.0 * SUM(cost_usd)    / NULLIF(SUM(SUM(cost_usd))    OVER (),0), 2) AS pct_of_cost,
    ROUND(100.0 * SUM(total_tokens)/ NULLIF(SUM(SUM(total_tokens))OVER (),0), 2) AS pct_of_tokens
FROM VW_LLM_TELEMETRY
GROUP BY model;

-- Blended cost per 1K tokens by model -----------------------------------------
CREATE OR REPLACE VIEW VW_COST_PER_1K AS
SELECT
    model,
    SUM(total_tokens)                                           AS total_tokens,
    SUM(cost_usd)                                               AS cost_usd,
    ROUND(SUM(cost_usd) / NULLIF(SUM(total_tokens),0) * 1000, 4) AS cost_per_1k_tokens
FROM VW_LLM_TELEMETRY
GROUP BY model;

-- One-row KPI summary for the dashboard header --------------------------------
CREATE OR REPLACE VIEW VW_KPI_SUMMARY AS
SELECT
    ROUND(SUM(IFF(usage_hour::DATE = CURRENT_DATE(), cost_usd, 0)), 2)            AS cost_today,
    ROUND(SUM(IFF(usage_hour >= DATEADD('day',-7,CURRENT_TIMESTAMP()), cost_usd,0)),2) AS cost_7d,
    SUM(total_tokens)                                                             AS tokens_total,
    (SELECT ROUND(100.0*SUM(IFF(status='error',1,0))/NULLIF(COUNT(*),0),2) FROM LLM_EVENTS
       WHERE event_ts >= DATEADD('day',-7,CURRENT_TIMESTAMP()))                   AS error_pct_7d,
    (SELECT ROUND(PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY latency_ms)) FROM LLM_EVENTS
       WHERE status='success' AND event_ts >= DATEADD('day',-7,CURRENT_TIMESTAMP())) AS p90_ms_7d
FROM VW_LLM_TELEMETRY;

-- ---------------------------------------------------------------------------
-- Single-series hourly inputs for SNOWFLAKE.ML.ANOMALY_DETECTION (05)
-- ---------------------------------------------------------------------------

-- Total cost per hour across everything.
CREATE OR REPLACE VIEW VW_HOURLY_COST AS
SELECT usage_hour AS ts, SUM(cost_usd) AS total_cost
FROM VW_LLM_TELEMETRY
GROUP BY usage_hour;

-- p90 latency per hour (generic events).
CREATE OR REPLACE VIEW VW_HOURLY_LATENCY AS
SELECT DATE_TRUNC('hour', event_ts) AS ts,
       PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY latency_ms) AS p90_latency
FROM LLM_EVENTS
WHERE status='success'
GROUP BY 1;

-- Quick peek.
SELECT * FROM VW_KPI_SUMMARY;
SELECT * FROM VW_COST_PER_1K ORDER BY cost_usd DESC;
