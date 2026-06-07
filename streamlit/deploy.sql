/* =============================================================================
   deploy.sql  —  Deploy the Streamlit-in-Snowflake app from SQL/CLI
   -----------------------------------------------------------------------------
   Alternative to the Snowsight UI. Run after sql/00–05. From the repo root:

     snow sql -c <conn> --query "CREATE STAGE IF NOT EXISTS LLM_OBS.TELEMETRY.STREAMLIT_STAGE;"
     snow sql -c <conn> --query "PUT 'file://streamlit/observability_app.py' \
        @LLM_OBS.TELEMETRY.STREAMLIT_STAGE OVERWRITE=TRUE AUTO_COMPRESS=FALSE;"
     snow sql -c <conn> -f streamlit/deploy.sql

   Open it in Snowsight: Projects → Streamlit → "LLM Observability".
============================================================================= */

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

CREATE STAGE IF NOT EXISTS STREAMLIT_STAGE;
-- (PUT the file with the CLI command above; PUT can't run inside a worksheet.)

CREATE OR REPLACE STREAMLIT OBSERVABILITY_APP
  ROOT_LOCATION   = '@LLM_OBS.TELEMETRY.STREAMLIT_STAGE'
  MAIN_FILE       = 'observability_app.py'
  QUERY_WAREHOUSE = 'LLM_OBS_WH'
  TITLE           = 'LLM Observability';

SHOW STREAMLITS IN SCHEMA LLM_OBS.TELEMETRY;
