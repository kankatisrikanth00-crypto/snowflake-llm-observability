/* =============================================================================
   01_event_log.sql  —  Generic LLM event log + logging proc + simulated history
   -----------------------------------------------------------------------------
   LLM_EVENTS is the provider-agnostic telemetry table any app writes to (one row
   per LLM call). LOG_LLM_EVENT() is the helper an app calls; it computes cost_usd
   from MODEL_PRICING so callers only pass token counts.

   Then we generate ~21 days of realistic synthetic traffic so the dashboards and
   the ML anomaly detector have something to work with — with three anomalies
   deliberately injected into the most recent 7 days:
     * a COST spike   (runaway output tokens on chatbot-prod, 3 days ago)
     * a LATENCY spike (provider degradation, 2 days ago afternoon)
     * an ERROR burst  (5 days ago)
============================================================================= */

USE WAREHOUSE LLM_OBS_WH;
USE DATABASE  LLM_OBS;
USE SCHEMA    TELEMETRY;

CREATE TABLE IF NOT EXISTS LLM_EVENTS (
    event_id      STRING DEFAULT UUID_STRING(),
    event_ts      TIMESTAMP_NTZ,
    app_name      STRING,
    environment   STRING,
    model         STRING,
    operation     STRING,
    input_tokens  NUMBER,
    output_tokens NUMBER,
    total_tokens  NUMBER,
    latency_ms    NUMBER,
    status        STRING,            -- 'success' | 'error'
    error_type    STRING,
    user_id       STRING,
    request_id    STRING,
    cost_usd      NUMBER(14,6),
    metadata      VARIANT
);

-- ---------------------------------------------------------------------------
-- Logging helper: an app passes tokens + latency; we price and store it.
-- Example:
--   CALL LOG_LLM_EVENT('chatbot-prod','prod','claude-sonnet-4','chat',
--                      1200, 350, 1840, 'success', NULL, 'u_42',
--                      PARSE_JSON('{"feature":"support"}'));
-- ---------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE LOG_LLM_EVENT(
    app_name STRING, environment STRING, model STRING, operation STRING,
    input_tokens NUMBER, output_tokens NUMBER, latency_ms NUMBER,
    status STRING, error_type STRING, user_id STRING, metadata VARIANT)
RETURNS STRING
LANGUAGE SQL
AS
$$
BEGIN
    INSERT INTO LLM_OBS.TELEMETRY.LLM_EVENTS
        (event_ts, app_name, environment, model, operation, input_tokens,
         output_tokens, total_tokens, latency_ms, status, error_type, user_id,
         request_id, cost_usd, metadata)
    SELECT
        CURRENT_TIMESTAMP(), :app_name, :environment, :model, :operation,
        :input_tokens, :output_tokens, COALESCE(:input_tokens,0)+COALESCE(:output_tokens,0),
        :latency_ms, :status, :error_type, :user_id, UUID_STRING(),
        -- price from MODEL_PRICING; unknown model -> NULL cost (still logged)
        (SELECT ROUND(:input_tokens/1000.0*p.input_per_1k_usd
                    + :output_tokens/1000.0*p.output_per_1k_usd, 6)
         FROM LLM_OBS.TELEMETRY.MODEL_PRICING p WHERE p.model = :model),
        :metadata;
    RETURN 'logged';
END;
$$;

-- ---------------------------------------------------------------------------
-- Simulated 21-day history (≈6,000 events) with daily seasonality + anomalies.
-- ---------------------------------------------------------------------------
INSERT INTO LLM_EVENTS
    (event_ts, app_name, environment, model, operation, input_tokens,
     output_tokens, total_tokens, latency_ms, status, error_type, user_id,
     request_id, cost_usd, metadata)
WITH base AS (
    SELECT
        DATEADD('second', -UNIFORM(0, 21*24*3600, RANDOM()), CURRENT_TIMESTAMP())::TIMESTAMP_NTZ AS event_ts,
        UNIFORM(1,100,RANDOM()) AS r_app,
        UNIFORM(1,100,RANDOM()) AS r_model,
        UNIFORM(1,100,RANDOM()) AS r_op,
        UNIFORM(200,2000,RANDOM()) AS in_tok,
        UNIFORM(80,1200,RANDOM())  AS out_tok,
        UNIFORM(1,1000,RANDOM())   AS r_err,
        UNIFORM(70,130,RANDOM())   AS lat_noise   -- % multiplier
    FROM TABLE(GENERATOR(ROWCOUNT => 6000))
),
shaped AS (
    SELECT
        event_ts,
        CASE WHEN r_app <= 55 THEN 'chatbot-prod'
             WHEN r_app <= 85 THEN 'rag-search'
             ELSE 'batch-summarizer' END                       AS app_name,
        CASE WHEN r_app <= 85 THEN 'prod' ELSE 'staging' END   AS environment,
        CASE WHEN r_model <= 45 THEN 'claude-sonnet-4'
             WHEN r_model <= 70 THEN 'claude-haiku-4'
             WHEN r_model <= 85 THEN 'claude-opus-4'
             WHEN r_model <= 95 THEN 'gpt-4o-mini'
             ELSE 'gpt-4o' END                                 AS model,
        CASE WHEN r_op <= 70 THEN 'chat'
             WHEN r_op <= 90 THEN 'completion'
             ELSE 'embedding' END                              AS operation,
        in_tok                                                 AS input_tokens,
        -- COST anomaly: runaway generation on chatbot-prod 3 days ago
        CASE WHEN DATE(event_ts) = DATEADD('day',-3,CURRENT_DATE())
                  AND r_app <= 55 THEN out_tok * 8
             ELSE out_tok END                                  AS output_tokens,
        -- daily seasonality bump, peak ~14:00
        (1 + 0.8 * EXP(-POWER((HOUR(event_ts)-14)/4.0, 2)))    AS day_factor,
        lat_noise, r_err
    FROM base
),
final AS (
    SELECT
        event_ts, app_name, environment, model, operation,
        input_tokens, output_tokens,
        input_tokens + output_tokens                           AS total_tokens,
        -- base latency scales with output size + seasonality + noise,
        -- then a LATENCY anomaly 2 days ago in the afternoon (provider blip)
        ROUND(
            (180 + output_tokens*0.7) * day_factor * (lat_noise/100.0)
            * CASE WHEN DATE(event_ts) = DATEADD('day',-2,CURRENT_DATE())
                        AND HOUR(event_ts) BETWEEN 12 AND 17 THEN 4 ELSE 1 END
        )                                                      AS latency_ms,
        -- ERROR burst 5 days ago, otherwise ~1.5% baseline error rate
        CASE WHEN DATE(event_ts) = DATEADD('day',-5,CURRENT_DATE()) AND r_err <= 300 THEN 'error'
             WHEN r_err <= 15 THEN 'error'
             ELSE 'success' END                                AS status,
        'u_' || UNIFORM(1,500,RANDOM())                        AS user_id
    FROM shaped
)
SELECT
    f.event_ts, f.app_name, f.environment, f.model, f.operation,
    f.input_tokens, f.output_tokens, f.total_tokens, f.latency_ms,
    f.status,
    CASE WHEN f.status = 'error'
         THEN ARRAY_CONSTRUCT('rate_limit','timeout','server_error','context_length')[UNIFORM(0,3,RANDOM())]::STRING
         END                                                   AS error_type,
    f.user_id, UUID_STRING(),
    ROUND(f.input_tokens/1000.0*p.input_per_1k_usd
        + f.output_tokens/1000.0*p.output_per_1k_usd, 6)       AS cost_usd,
    OBJECT_CONSTRUCT('simulated', TRUE)                        AS metadata
FROM final f
LEFT JOIN MODEL_PRICING p ON p.model = f.model;

SELECT 'Generated ' || COUNT(*) || ' simulated events over '
       || DATEDIFF('day', MIN(event_ts), MAX(event_ts)) || ' days.' AS status,
       ROUND(SUM(cost_usd),2) AS total_cost_usd
FROM LLM_EVENTS;
