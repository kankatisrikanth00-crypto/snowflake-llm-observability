# BI integration — connecting Sigma / Tableau / Power BI

All reporting views live in `LLM_OBS.TELEMETRY` and are pre-aggregated, so a BI
tool can connect to them directly without modeling raw events. Point your tool at
warehouse `LLM_OBS_WH`, database `LLM_OBS`, schema `TELEMETRY`.

## Views to connect

| View | Grain | Use it for |
|------|-------|-----------|
| `VW_LLM_TELEMETRY` | hour × source × app × model | the spine — build custom charts |
| `VW_COST_DAILY` | day × source × app × model | cost & volume trends, drill-down |
| `VW_LATENCY_PERCENTILES` | hour × app × model | p50/p90/p99 latency lines |
| `VW_ERROR_RATE` | day × app | reliability / SLO dashboards |
| `VW_MODEL_MIX` | model | spend & token share (pie / bar) |
| `VW_COST_PER_1K` | model | unit-economics comparison |
| `VW_KPI_SUMMARY` | one row | scorecard tiles (today / 7d) |
| `VW_ANOMALIES` | metric × hour | overlay actual vs forecast band, flag points |

## Suggested dashboard layout (any tool)

1. **Scorecard row** — `VW_KPI_SUMMARY`: cost today, cost 7d, tokens, error %, p90 latency.
2. **Cost trend** — `VW_COST_DAILY` stacked by `source` then `app_name`.
3. **Model unit economics** — `VW_COST_PER_1K` bar; `VW_MODEL_MIX` share.
4. **Latency** — `VW_LATENCY_PERCENTILES` p50/p90/p99 lines, filter by app.
5. **Reliability** — `VW_ERROR_RATE` error % over time.
6. **Anomalies** — `VW_ANOMALIES`: actual line + `lower_bound`/`upper_bound` band,
   red markers where `is_anomaly = TRUE`.

## Sigma / Tableau / Power BI specifics

- **Sigma**: add a Snowflake connection, then create a workbook element on each
  view. `VW_*` views are already grouped, so use "no aggregation" and chart the
  columns directly.
- **Tableau**: connect live (not extract) so anomaly results stay current; or
  schedule an extract refresh after `05` re-runs.
- **Power BI**: use DirectQuery against the views for live tiles; Import mode is
  fine for the daily/aggregated ones.

Grant a read role first, e.g.:

```sql
GRANT USAGE ON DATABASE LLM_OBS TO ROLE <bi_role>;
GRANT USAGE ON SCHEMA LLM_OBS.TELEMETRY TO ROLE <bi_role>;
GRANT SELECT ON ALL VIEWS IN SCHEMA LLM_OBS.TELEMETRY TO ROLE <bi_role>;
GRANT USAGE ON WAREHOUSE LLM_OBS_WH TO ROLE <bi_role>;
```
