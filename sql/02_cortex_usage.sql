/* =============================================================================
   02_cortex_usage.sql  —  Ingest Snowflake Cortex usage (OPTIONAL)
   -----------------------------------------------------------------------------
   Pulls token + credit usage for native Cortex AI functions from ACCOUNT_USAGE
   and costs it using CONFIG.credit_price_usd. This is how you observe spend from
   the Cortex calls in project #1 (the AI data catalog), or any Cortex usage on
   the account.

   REQUIRES a role with SNOWFLAKE.ACCOUNT_USAGE access (ACCOUNTADMIN or IMPORTED
   PRIVILEGES on the SNOWFLAKE db). ACCOUNT_USAGE has latency (usage appears after
   the query completes, hourly-binned). If you can't / don't want to use it, SKIP
   this script — the generic event pipeline (01) powers everything downstream.

   Source view: SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AISQL_USAGE_HISTORY
   (replaces the older, no-longer-updated CORTEX_FUNCTIONS_USAGE_HISTORY).
   Note: this source has NO per-call latency — latency observability comes from
   the app-logged generic events.
============================================================================= */

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

CREATE TABLE IF NOT EXISTS CORTEX_USAGE (
    usage_hour     TIMESTAMP_NTZ,
    function_name  STRING,
    model_name     STRING,
    tokens         NUMBER,
    token_credits  NUMBER(18,6),
    cost_usd       NUMBER(18,6),
    warehouse_id   STRING,
    loaded_at      TIMESTAMP_NTZ
);

-- Refresh: replace what we have with the latest 30 days from ACCOUNT_USAGE.
DELETE FROM CORTEX_USAGE;

INSERT INTO CORTEX_USAGE
SELECT
    CONVERT_TIMEZONE('UTC', usage_time)::TIMESTAMP_NTZ      AS usage_hour,
    function_name,
    model_name,
    tokens,
    token_credits,
    ROUND(token_credits * (SELECT credit_price_usd FROM CONFIG), 6) AS cost_usd,
    warehouse_id,
    CURRENT_TIMESTAMP()
FROM SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AISQL_USAGE_HISTORY
WHERE usage_time >= DATEADD('day', -30, CURRENT_TIMESTAMP());

SELECT 'Cortex usage rows ingested: ' || COUNT(*) AS status,
       ROUND(COALESCE(SUM(cost_usd),0),2) AS cortex_cost_usd_30d
FROM CORTEX_USAGE;
