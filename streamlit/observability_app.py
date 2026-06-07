# =============================================================================
# observability_app.py  —  Streamlit-in-Snowflake LLM observability dashboard
# -----------------------------------------------------------------------------
# Run sql/00-05 first (06 optional). Then in Snowsight: Projects > Streamlit >
# + Streamlit App, on database LLM_OBS / schema TELEMETRY / warehouse LLM_OBS_WH,
# and paste this in. Uses only packages bundled with SiS (streamlit, snowpark,
# pandas, altair).
#
# Tabs: Overview · Cost · Latency · Anomalies · Errors
# =============================================================================
import streamlit as st
import altair as alt
from snowflake.snowpark.context import get_active_session

st.set_page_config(page_title="LLM Observability", layout="wide")
session = get_active_session()

st.title("📊 LLM Observability & Monitoring")
st.caption("Token · cost · latency across Cortex + app telemetry, with ML anomaly detection.")

@st.cache_data(ttl=300)
def q(sql: str):
    return session.sql(sql).to_pandas()

tab_ov, tab_cost, tab_lat, tab_anom, tab_err = st.tabs(
    ["🏠 Overview", "💸 Cost", "⏱️ Latency", "🚨 Anomalies", "❌ Errors"]
)

# ----------------------------------------------------------------- Overview ---
with tab_ov:
    k = q("SELECT * FROM LLM_OBS.TELEMETRY.VW_KPI_SUMMARY").iloc[0]
    c1, c2, c3, c4, c5 = st.columns(5)
    c1.metric("Cost today",     f"${k['COST_TODAY']:,.2f}")
    c2.metric("Cost (7d)",      f"${k['COST_7D']:,.2f}")
    c3.metric("Tokens (total)", f"{int(k['TOKENS_TOTAL']):,}")
    c4.metric("Error % (7d)",   f"{k['ERROR_PCT_7D']:.2f}%")
    c5.metric("p90 latency 7d", f"{int(k['P90_MS_7D'])} ms")

    st.subheader("Daily cost by source")
    daily = q("""
        SELECT usage_date, source, SUM(cost_usd) AS cost_usd
        FROM LLM_OBS.TELEMETRY.VW_COST_DAILY
        GROUP BY 1,2 ORDER BY 1
    """)
    if not daily.empty:
        chart = alt.Chart(daily).mark_bar().encode(
            x="USAGE_DATE:T", y="COST_USD:Q", color="SOURCE:N",
            tooltip=["USAGE_DATE","SOURCE","COST_USD"])
        st.altair_chart(chart, use_container_width=True)

# --------------------------------------------------------------------- Cost ---
with tab_cost:
    st.subheader("Cost & token mix by model")
    mix = q("SELECT * FROM LLM_OBS.TELEMETRY.VW_MODEL_MIX ORDER BY cost_usd DESC")
    st.dataframe(mix, use_container_width=True, hide_index=True)

    st.subheader("Blended cost per 1K tokens")
    per1k = q("SELECT * FROM LLM_OBS.TELEMETRY.VW_COST_PER_1K ORDER BY cost_per_1k_tokens DESC")
    st.altair_chart(
        alt.Chart(per1k).mark_bar().encode(
            x="COST_PER_1K_TOKENS:Q", y=alt.Y("MODEL:N", sort="-x"),
            tooltip=["MODEL","COST_PER_1K_TOKENS"]),
        use_container_width=True)

    st.subheader("Daily cost by app")
    by_app = q("""
        SELECT usage_date, app_name, SUM(cost_usd) cost_usd
        FROM LLM_OBS.TELEMETRY.VW_COST_DAILY GROUP BY 1,2 ORDER BY 1
    """)
    st.altair_chart(
        alt.Chart(by_app).mark_line(point=True).encode(
            x="USAGE_DATE:T", y="COST_USD:Q", color="APP_NAME:N",
            tooltip=["USAGE_DATE","APP_NAME","COST_USD"]),
        use_container_width=True)

# ------------------------------------------------------------------ Latency ---
with tab_lat:
    st.subheader("Latency percentiles by hour")
    lat = q("""
        SELECT usage_hour, SUM(calls) calls,
               MAX(p50_ms) p50_ms, MAX(p90_ms) p90_ms, MAX(p99_ms) p99_ms
        FROM LLM_OBS.TELEMETRY.VW_LATENCY_PERCENTILES
        GROUP BY 1 ORDER BY 1
    """)
    if not lat.empty:
        melted = lat.melt(id_vars=["USAGE_HOUR"], value_vars=["P50_MS","P90_MS","P99_MS"],
                          var_name="percentile", value_name="ms")
        st.altair_chart(
            alt.Chart(melted).mark_line().encode(
                x="USAGE_HOUR:T", y="ms:Q", color="percentile:N",
                tooltip=["USAGE_HOUR","percentile","ms"]),
            use_container_width=True)
        st.dataframe(lat.tail(48), use_container_width=True, hide_index=True)

# ---------------------------------------------------------------- Anomalies ---
with tab_anom:
    st.subheader("ML anomaly detection (SNOWFLAKE.ML.ANOMALY_DETECTION)")
    metric = st.radio("Metric", ["cost", "latency"], horizontal=True)
    a = q(f"""
        SELECT ts, actual, forecast, lower_bound, upper_bound, is_anomaly, is_high, distance
        FROM LLM_OBS.TELEMETRY.VW_ANOMALIES
        WHERE metric = '{metric}' ORDER BY ts
    """)
    if a.empty:
        st.info("No anomaly output yet — run sql/05_anomaly_detection.sql first.")
    else:
        band = alt.Chart(a).mark_area(opacity=0.15).encode(
            x="TS:T", y="LOWER_BOUND:Q", y2="UPPER_BOUND:Q")
        line = alt.Chart(a).mark_line(color="#4477dd").encode(x="TS:T", y="ACTUAL:Q")
        pts = alt.Chart(a[a["IS_HIGH"]]).mark_point(
            color="red", size=90, filled=True).encode(
            x="TS:T", y="ACTUAL:Q", tooltip=["TS","ACTUAL","FORECAST","DISTANCE"])
        st.altair_chart(band + line + pts, use_container_width=True)
        st.metric("Spike anomalies flagged", int(a["IS_HIGH"].sum()))
        st.dataframe(a[a["IS_HIGH"]], use_container_width=True, hide_index=True)

# ------------------------------------------------------------------- Errors ---
with tab_err:
    st.subheader("Error rate by day / app")
    err = q("SELECT * FROM LLM_OBS.TELEMETRY.VW_ERROR_RATE ORDER BY usage_date")
    if not err.empty:
        st.altair_chart(
            alt.Chart(err).mark_line(point=True).encode(
                x="USAGE_DATE:T", y="ERROR_PCT:Q", color="APP_NAME:N",
                tooltip=["USAGE_DATE","APP_NAME","ERROR_PCT","ERRORS","CALLS"]),
            use_container_width=True)
        st.dataframe(err, use_container_width=True, hide_index=True)
