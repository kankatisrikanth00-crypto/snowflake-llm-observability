#!/usr/bin/env python3
"""
generate_charts.py  —  Render README charts from the LIVE project data.

Pulls from LLM_OBS.TELEMETRY via the Snowflake CLI (connection 'srikanth') and
writes PNGs to docs/screenshots/. Re-run after the pipeline changes.

    SNOWFLAKE_HOME=~/.snowflake PATH=~/Library/Python/3.9/bin:$PATH \
        python3 docs/generate_charts.py
"""
import io
import json
import os
import subprocess

import pandas as pd
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

OUT = os.path.join(os.path.dirname(__file__), "screenshots")
os.makedirs(OUT, exist_ok=True)
plt.style.use("seaborn-v0_8-darkgrid")
ACCENT, WARN = "#4477dd", "#e4572e"


def q(sql: str) -> pd.DataFrame:
    # snow may exit non-zero on a warehouse-resume notice while still emitting
    # valid JSON on stdout, so parse stdout rather than trusting the return code.
    r = subprocess.run(
        ["snow", "sql", "-c", "srikanth", "--format", "json", "--query", sql],
        capture_output=True, text=True)
    out = r.stdout
    if "[" not in out:
        raise RuntimeError(f"no JSON from snow (rc={r.returncode}): {r.stderr[:300]}")
    data = json.loads(out[out.index("["):])           # trim any preamble
    df = pd.DataFrame(data)
    df.columns = [c.upper() for c in df.columns]
    return df


def save(fig, name):
    path = os.path.join(OUT, name)
    fig.tight_layout()
    fig.savefig(path, dpi=130, bbox_inches="tight")
    plt.close(fig)
    print("wrote", path)


# 1) Daily cost ---------------------------------------------------------------
d = q("SELECT TO_VARCHAR(usage_date) usage_date, SUM(cost_usd)::FLOAT cost "
      "FROM LLM_OBS.TELEMETRY.VW_COST_DAILY GROUP BY 1 ORDER BY 1")
d["USAGE_DATE"] = pd.to_datetime(d["USAGE_DATE"])
fig, ax = plt.subplots(figsize=(10, 4))
ax.bar(d["USAGE_DATE"], d["COST"].astype(float), color=ACCENT)
ax.set_title("Daily LLM cost (USD)"); ax.set_ylabel("cost $"); ax.set_xlabel("")
save(fig, "01_daily_cost.png")

# 2) Anomaly detection (cost) — the showcase ----------------------------------
a = q("SELECT TO_VARCHAR(ts) ts, actual::FLOAT actual, forecast::FLOAT forecast, "
      "lower_bound::FLOAT lower_bound, upper_bound::FLOAT upper_bound, is_high "
      "FROM LLM_OBS.TELEMETRY.VW_ANOMALIES WHERE metric='cost' ORDER BY ts")
a["TS"] = pd.to_datetime(a["TS"])
for c in ["ACTUAL", "FORECAST", "LOWER_BOUND", "UPPER_BOUND"]:
    a[c] = a[c].astype(float)
fig, ax = plt.subplots(figsize=(10, 4))
ax.fill_between(a["TS"], a["LOWER_BOUND"], a["UPPER_BOUND"], color=ACCENT,
                alpha=0.15, label="expected band (99%)")
ax.plot(a["TS"], a["FORECAST"], color=ACCENT, lw=1, ls="--", label="forecast")
ax.plot(a["TS"], a["ACTUAL"], color="#222", lw=1.5, label="actual cost")
hi = a[a["IS_HIGH"] == True]  # noqa: E712
ax.scatter(hi["TS"], hi["ACTUAL"], color=WARN, s=70, zorder=5, label="anomaly")
ax.set_title("ML anomaly detection — hourly cost (SNOWFLAKE.ML.ANOMALY_DETECTION)")
ax.set_ylabel("cost $/hr"); ax.legend(loc="upper left", fontsize=8)
save(fig, "02_anomaly_cost.png")

# 3) Latency percentiles ------------------------------------------------------
l = q("SELECT TO_VARCHAR(usage_hour) usage_hour, MAX(p50_ms)::FLOAT p50, "
      "MAX(p90_ms)::FLOAT p90, MAX(p99_ms)::FLOAT p99 "
      "FROM LLM_OBS.TELEMETRY.VW_LATENCY_PERCENTILES GROUP BY 1 ORDER BY 1")
l["USAGE_HOUR"] = pd.to_datetime(l["USAGE_HOUR"])
fig, ax = plt.subplots(figsize=(10, 4))
for col, color in [("P50", "#7aa0e0"), ("P90", ACCENT), ("P99", WARN)]:
    ax.plot(l["USAGE_HOUR"], l[col].astype(float), label=col.lower(), lw=1.3, color=color)
ax.set_title("Latency percentiles by hour (ms)"); ax.set_ylabel("ms")
ax.legend(loc="upper left", fontsize=8)
save(fig, "03_latency_percentiles.png")

# 4) Blended cost per 1K tokens by model --------------------------------------
m = q("SELECT model, cost_per_1k_tokens::FLOAT cost_per_1k_tokens "
      "FROM LLM_OBS.TELEMETRY.VW_COST_PER_1K ORDER BY cost_per_1k_tokens DESC")
fig, ax = plt.subplots(figsize=(8, 4))
ax.barh(m["MODEL"], m["COST_PER_1K_TOKENS"].astype(float), color=ACCENT)
ax.invert_yaxis(); ax.set_title("Blended cost per 1K tokens by model")
ax.set_xlabel("USD / 1K tokens")
save(fig, "04_cost_per_1k.png")

print("done")
