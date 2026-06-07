/* =============================================================================
   99_teardown.sql  —  Remove everything this lab created
   -----------------------------------------------------------------------------
   Suspends and drops the alerts, then drops the database and warehouse. Dropping
   the database removes all tables, views, the ML model objects, and procedures.
============================================================================= */

USE ROLE ACCOUNTADMIN;
USE DATABASE LLM_OBS;
USE SCHEMA   TELEMETRY;

-- Alerts (ignore errors if 06 was never run)
ALTER ALERT IF EXISTS alert_daily_budget SUSPEND;
ALTER ALERT IF EXISTS alert_cost_anomaly SUSPEND;

DROP DATABASE  IF EXISTS LLM_OBS;
DROP WAREHOUSE IF EXISTS LLM_OBS_WH;

SELECT 'Teardown complete. LLM_OBS and LLM_OBS_WH removed.' AS status;
