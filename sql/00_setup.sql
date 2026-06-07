/* =============================================================================
   00_setup.sql  —  LLM Observability & Monitoring on Snowflake
   -----------------------------------------------------------------------------
   Warehouse, database, schema, and the pricing/config the rest of the project
   reads. Run first, top to bottom, in a Snowsight worksheet.

   TWO DATA SOURCES (both optional-independent):
     - GENERIC events  (01) : any LLM app — Claude API, OpenAI, in-house — logs
                              token/cost/latency rows. Needs NO special privileges
                              and powers the whole demo, including the ML anomaly
                              detection.
     - SNOWFLAKE CORTEX (02): pulled from SNOWFLAKE.ACCOUNT_USAGE. Requires a role
                              with ACCOUNT_USAGE access (ACCOUNTADMIN or IMPORTED
                              PRIVILEGES on SNOWFLAKE). Skip it if you lack that.

   ML anomaly detection (05) uses SNOWFLAKE.ML.ANOMALY_DETECTION — available on
   most editions; no Cortex region requirement.
============================================================================= */

USE ROLE ACCOUNTADMIN;   -- only needed so 02 can read ACCOUNT_USAGE; switch later if you skip 02

CREATE WAREHOUSE IF NOT EXISTS LLM_OBS_WH
  WAREHOUSE_SIZE = 'XSMALL'
  AUTO_SUSPEND = 60 AUTO_RESUME = TRUE INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Compute for the LLM observability lab';

CREATE DATABASE IF NOT EXISTS LLM_OBS
  COMMENT = 'LLM observability & monitoring: token / cost / latency + anomaly detection';
CREATE SCHEMA IF NOT EXISTS LLM_OBS.TELEMETRY
  COMMENT = 'Raw events, Cortex usage, unified telemetry, metrics, anomalies';

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

-- ---------------------------------------------------------------------------
-- Config: one row, easy to tweak.
--   credit_price_usd  -> $ per Snowflake credit (your contract rate) for costing
--                        Cortex TOKEN_CREDITS. Default is list-ish; set yours.
--   daily_budget_usd  -> used by the budget alert (06) and dashboard threshold.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS CONFIG (
    credit_price_usd  NUMBER(10,4),
    daily_budget_usd  NUMBER(12,2)
);
DELETE FROM CONFIG;
INSERT INTO CONFIG (credit_price_usd, daily_budget_usd) VALUES (2.00, 50.00);

-- ---------------------------------------------------------------------------
-- Pricing for GENERIC (non-Cortex) API events, in USD per 1K tokens, by model.
-- Lets us compute cost_usd for app-logged events that only carry token counts.
-- Edit to match your providers' current rates.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS MODEL_PRICING (
    model              STRING,
    input_per_1k_usd   NUMBER(10,5),
    output_per_1k_usd  NUMBER(10,5)
);
DELETE FROM MODEL_PRICING;
INSERT INTO MODEL_PRICING (model, input_per_1k_usd, output_per_1k_usd) VALUES
    ('claude-opus-4',     0.01500, 0.07500),
    ('claude-sonnet-4',   0.00300, 0.01500),
    ('claude-haiku-4',    0.00080, 0.00400),
    ('gpt-4o',            0.00250, 0.01000),
    ('gpt-4o-mini',       0.00015, 0.00060);

SELECT 'Setup complete.' AS status,
       (SELECT credit_price_usd FROM CONFIG) AS credit_price_usd,
       (SELECT daily_budget_usd FROM CONFIG) AS daily_budget_usd;
