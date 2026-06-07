/* =============================================================================
   06_alerts.sql  —  Budget + anomaly alerts (OPTIONAL)
   -----------------------------------------------------------------------------
   Two Snowflake ALERT objects that run on a schedule and append to ALERT_LOG:
     * budget breach  — today's spend exceeds CONFIG.daily_budget_usd
     * cost anomaly   — a new cost anomaly was flagged in the last 2 hours

   Alerts are created SUSPENDED; RESUME them to activate (they need a role with
   EXECUTE ALERT, e.g. ACCOUNTADMIN, and consume a little serverless compute).
   Wiring email is a one-line swap to a NOTIFICATION INTEGRATION — see the
   commented example at the bottom. The ALERT_LOG table works with no email setup.
============================================================================= */

USE ROLE ACCOUNTADMIN;   -- creating/resuming/executing alerts needs EXECUTE ALERT
USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

CREATE TABLE IF NOT EXISTS ALERT_LOG (
    alerted_at  TIMESTAMP_NTZ,
    alert_type  STRING,
    detail      STRING
);

-- --------------------------------------------------------------------------
-- Budget breach alert
-- --------------------------------------------------------------------------
CREATE OR REPLACE ALERT alert_daily_budget
  WAREHOUSE = LLM_OBS_WH
  SCHEDULE  = '60 MINUTE'
  IF (EXISTS (
      SELECT 1
      FROM   VW_LLM_TELEMETRY
      WHERE  usage_hour::DATE = CURRENT_DATE()
      HAVING SUM(cost_usd) > (SELECT daily_budget_usd FROM CONFIG)
  ))
  THEN
    INSERT INTO ALERT_LOG (alerted_at, alert_type, detail)
    SELECT CURRENT_TIMESTAMP(), 'BUDGET_BREACH',
           'Today spend $' || ROUND(SUM(cost_usd),2)
           || ' exceeds budget $' || (SELECT daily_budget_usd FROM CONFIG)
    FROM VW_LLM_TELEMETRY
    WHERE usage_hour::DATE = CURRENT_DATE();

-- --------------------------------------------------------------------------
-- Cost anomaly alert (reads the model output from 05)
-- --------------------------------------------------------------------------
CREATE OR REPLACE ALERT alert_cost_anomaly
  WAREHOUSE = LLM_OBS_WH
  SCHEDULE  = '60 MINUTE'
  IF (EXISTS (
      SELECT 1 FROM VW_ANOMALIES
      WHERE metric='cost' AND is_anomaly
        AND ts >= DATEADD('hour', -2, CURRENT_TIMESTAMP())
  ))
  THEN
    INSERT INTO ALERT_LOG (alerted_at, alert_type, detail)
    SELECT CURRENT_TIMESTAMP(), 'COST_ANOMALY',
           'Cost anomaly at ' || ts || ': actual $' || actual
           || ' vs forecast $' || forecast || ' (upper $' || upper_bound || ')'
    FROM VW_ANOMALIES
    WHERE metric='cost' AND is_anomaly
      AND ts >= DATEADD('hour', -2, CURRENT_TIMESTAMP())
    ORDER BY ts DESC LIMIT 1;

-- Activate them (comment out to leave suspended):
ALTER ALERT alert_daily_budget RESUME;
ALTER ALERT alert_cost_anomaly RESUME;

-- Fire once now to test without waiting for the schedule:
EXECUTE ALERT alert_daily_budget;
EXECUTE ALERT alert_cost_anomaly;

SELECT * FROM ALERT_LOG ORDER BY alerted_at DESC;

/* -- Optional: email instead of (or in addition to) ALERT_LOG --------------
   CREATE OR REPLACE NOTIFICATION INTEGRATION llm_obs_email
     TYPE = EMAIL ENABLED = TRUE
     ALLOWED_RECIPIENTS = ('you@example.com');

   -- then swap the THEN body for:
   --   CALL SYSTEM$SEND_EMAIL('llm_obs_email','you@example.com',
   --        'LLM cost anomaly', 'A cost anomaly was detected. Check VW_ANOMALIES.');
*/
