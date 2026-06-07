/* =============================================================================
   03_unified_telemetry.sql  —  One hourly fact across both sources
   -----------------------------------------------------------------------------
   VW_LLM_TELEMETRY normalizes the per-call generic events and the hourly Cortex
   usage into a single hourly-grained fact (source, hour, app, model, ...). This
   is the spine the metrics views (04), the ML anomaly detector (05), and the BI
   tools all read from.

   If you skipped 02 (Cortex), the view simply returns only the 'generic' rows —
   the LEFT side still works because CORTEX_USAGE is created empty in 02; if the
   table doesn't exist yet, create it empty first (commented helper below).
============================================================================= */

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

-- Safety net so this view compiles even if 02 was skipped entirely.
CREATE TABLE IF NOT EXISTS CORTEX_USAGE (
    usage_hour TIMESTAMP_NTZ, function_name STRING, model_name STRING,
    tokens NUMBER, token_credits NUMBER(18,6), cost_usd NUMBER(18,6),
    warehouse_id STRING, loaded_at TIMESTAMP_NTZ
);

CREATE OR REPLACE VIEW VW_LLM_TELEMETRY AS
-- Generic app events, rolled up to the hour
SELECT
    'generic'                                AS source,
    DATE_TRUNC('hour', event_ts)             AS usage_hour,
    app_name,
    environment,
    model,
    operation,
    COUNT(*)                                 AS calls,
    SUM(total_tokens)                        AS total_tokens,
    SUM(cost_usd)                            AS cost_usd,
    SUM(IFF(status='error',1,0))             AS errors,
    AVG(latency_ms)                          AS avg_latency_ms
FROM LLM_EVENTS
GROUP BY 2,3,4,5,6   -- position 1 (source) is a constant, not grouped

UNION ALL

-- Snowflake Cortex usage (no per-call latency / call count / errors available)
SELECT
    'cortex'                                 AS source,
    DATE_TRUNC('hour', usage_hour)           AS usage_hour,
    'snowflake-cortex'                       AS app_name,
    NULL                                     AS environment,
    model_name                               AS model,
    function_name                            AS operation,
    NULL                                     AS calls,
    tokens                                   AS total_tokens,
    cost_usd,
    NULL                                     AS errors,
    NULL                                     AS avg_latency_ms
FROM CORTEX_USAGE;

-- Sanity check.
SELECT source, COUNT(*) AS hourly_rows,
       ROUND(SUM(cost_usd),2) AS cost_usd,
       SUM(total_tokens)      AS tokens
FROM VW_LLM_TELEMETRY
GROUP BY source;
