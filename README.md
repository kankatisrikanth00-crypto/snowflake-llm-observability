# LLM Observability & Monitoring (Snowflake)

A full **LLM observability platform built on Snowflake** — token, cost, and
latency monitoring across both Snowflake Cortex usage *and* any external LLM app
(Claude API, OpenAI, in-house), with **ML-based anomaly detection**, alerting, a
Streamlit dashboard, and BI-ready reporting views.

LLM cost/latency observability is the hottest enterprise-AI operations problem
right now. This puts a production-shaped monitoring layer on top of it — the kind
of cost-governance work that turns "we spent $X on AI" into "here's the per-model
unit economics, here's the anomaly that doubled spend on Tuesday, and here's the
alert that caught it."

## What it does

```mermaid
flowchart LR
    subgraph SRC["Telemetry sources"]
        APP["Any LLM app<br/>Claude / OpenAI / in-house<br/>→ LOG_LLM_EVENT()"]
        CORTEX["Snowflake Cortex usage<br/>ACCOUNT_USAGE"]
    end
    APP --> EV[LLM_EVENTS]
    CORTEX --> CU[CORTEX_USAGE]
    EV --> UNI[VW_LLM_TELEMETRY<br/>unified hourly fact]
    CU --> UNI
    UNI --> MET["Metrics views<br/>cost · latency p50/90/99 · errors · $/1K"]
    UNI --> ML["SNOWFLAKE.ML.ANOMALY_DETECTION<br/>cost & latency"]
    ML --> AL["Alerts → ALERT_LOG / email"]
    MET --> BI["Streamlit + Sigma / Tableau / Power BI"]
    ML --> BI
```

- **Two sources, one fact.** A provider-agnostic event log (`LLM_EVENTS` +
  `LOG_LLM_EVENT()` proc) for any app, plus Snowflake Cortex usage from
  `ACCOUNT_USAGE`, unified into one hourly fact (`VW_LLM_TELEMETRY`).
- **Costing.** Generic events priced from a `MODEL_PRICING` table ($/1K tokens);
  Cortex priced from credits × your contract rate. Output: cost trends, model mix,
  blended **cost per 1K tokens**.
- **Latency & reliability.** p50/p90/p99 latency and error-rate views.
- **ML anomaly detection.** `SNOWFLAKE.ML.ANOMALY_DETECTION` trained on a clean
  history window and scored on recent data, for both cost and latency.
- **Alerting.** Snowflake `ALERT` objects for budget breach and cost anomalies →
  `ALERT_LOG` (email optional).
- **Dashboards.** A Streamlit-in-Snowflake app *and* documented BI-ready views.

The included generator seeds ~21 days of realistic traffic with **three injected
anomalies** (a cost spike, a latency spike, an error burst) so every layer has
something to show on first run.

## Live results

Generated from the running pipeline on real data (`docs/generate_charts.py`).

**ML anomaly detection** flags the injected cost incident — three hours spiking
above the model's 99% expected band, while normal hours stay inside it:

![Anomaly detection — hourly cost](docs/screenshots/02_anomaly_cost.png)

**Latency percentiles** show normal daily seasonality plus the incident spike to ~10s:

![Latency percentiles](docs/screenshots/03_latency_percentiles.png)

**Daily cost** and **blended cost per 1K tokens by model**:

![Daily cost](docs/screenshots/01_daily_cost.png)
![Cost per 1K tokens](docs/screenshots/04_cost_per_1k.png)

> Regenerate after changing the pipeline:
> `SNOWFLAKE_HOME=~/.snowflake PATH=~/Library/Python/3.9/bin:$PATH python3 docs/generate_charts.py`

## Repository layout

```
snowflake-llm-observability/
├── sql/
│   ├── 00_setup.sql            warehouse, DB, schema, pricing + budget config
│   ├── 01_event_log.sql        LLM_EVENTS + LOG_LLM_EVENT() + simulated history
│   ├── 02_cortex_usage.sql     ingest ACCOUNT_USAGE.CORTEX_AISQL_USAGE_HISTORY (optional)
│   ├── 03_unified_telemetry.sql VW_LLM_TELEMETRY (both sources, hourly)
│   ├── 04_metrics_views.sql    cost / latency / error / mix / $-per-1K + ML inputs
│   ├── 05_anomaly_detection.sql SNOWFLAKE.ML.ANOMALY_DETECTION (cost & latency)
│   ├── 06_alerts.sql           budget + anomaly ALERTs → ALERT_LOG (optional)
│   └── 99_teardown.sql         drop everything
├── streamlit/observability_app.py   Streamlit-in-Snowflake dashboard
├── ingestion/log_from_python.py     instrument a real Claude API call → LOG_LLM_EVENT
├── bi/reporting_views.md            connect Sigma / Tableau / Power BI
└── docs/screenshots/
```

## Prerequisites

- Any Snowflake account. `SNOWFLAKE.ML.ANOMALY_DETECTION` is available on most
  editions and needs no special region.
- For the **optional** Cortex ingestion (`02`): a role with
  `SNOWFLAKE.ACCOUNT_USAGE` access. Everything else — including the ML anomaly
  detection — runs purely on the generic event pipeline, so you can skip `02`.

## Run it

In a Snowsight worksheet, run in order:

```
00_setup → 01_event_log → 02_cortex_usage (optional) → 03_unified_telemetry
   → 04_metrics_views → 05_anomaly_detection → 06_alerts (optional)
```

Each script ends with a `SELECT` showing its result. `05` prints the anomalies it
caught; expect the injected cost spike (~3 days ago) and latency spike (~2 days
ago) to show up. Tear down with `99_teardown.sql`.

### Dashboard
After the SQL, create a Streamlit app in Snowsight (Projects → Streamlit →
**+ Streamlit App**) on `LLM_OBS` / `TELEMETRY` / `LLM_OBS_WH` and paste in
[`streamlit/observability_app.py`](streamlit/observability_app.py).

### Feed it real traffic
[`ingestion/log_from_python.py`](ingestion/log_from_python.py) shows how an app
times a Claude API call, reads token usage off the response, and calls
`LOG_LLM_EVENT` — the same pattern works for any provider.

### BI tools
See [`bi/reporting_views.md`](bi/reporting_views.md) to wire the reporting views
into Sigma, Tableau, or Power BI.

## Cost notes

- One `XSMALL` warehouse, auto-suspending after 60s.
- `SNOWFLAKE.ML.ANOMALY_DETECTION` training/scoring uses serverless compute —
  pennies on this data volume.
- `ALERT`s (06) consume a little serverless compute on their schedule; they're
  created here but you can leave them suspended.
- Run `99_teardown.sql` when finished.

## Design notes

- **Why two sources unified:** real orgs run Cortex *and* external APIs; cost
  governance has to see both. `VW_LLM_TELEMETRY` is the single grain everything
  else builds on.
- **Clean train / recent detect:** the ML model trains on history older than 8
  days (pre-anomaly) and scores the last 8 days, so injected spikes read as true
  positives rather than being learned as normal.
- **Gap-filled series:** the hourly series is densified against a time spine
  (0-fill) because the forecaster expects a regular, gap-free frequency.
- **Cortex has no per-call latency** in `ACCOUNT_USAGE` — latency observability
  comes from app-logged events; cost observability spans both sources.
