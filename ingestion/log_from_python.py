"""
log_from_python.py  —  Instrument a real Claude API call and log telemetry.

Shows how any application feeds the generic event pipeline (LLM_EVENTS). The
pattern: time the call, pull token usage off the response, call LOG_LLM_EVENT.
Works the same for OpenAI or any provider — just map their usage fields.

Requires:  pip install anthropic snowflake-connector-python
Env vars:  ANTHROPIC_API_KEY, plus SNOWFLAKE_ACCOUNT / USER / PASSWORD (or use
           a connections.toml / key-pair; never hard-code secrets).
"""
import os
import time

import anthropic
import snowflake.connector


def get_snowflake():
    return snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        password=os.environ["SNOWFLAKE_PASSWORD"],
        warehouse="LLM_OBS_WH",
        database="LLM_OBS",
        schema="TELEMETRY",
    )


def log_event(cur, *, app, env, model, operation, in_tok, out_tok,
              latency_ms, status, error_type, user_id, metadata):
    """Call the LOG_LLM_EVENT stored procedure (it prices the row for us)."""
    cur.execute(
        "CALL LOG_LLM_EVENT(%s,%s,%s,%s,%s,%s,%s,%s,%s,%s, PARSE_JSON(%s))",
        (app, env, model, operation, in_tok, out_tok, latency_ms,
         status, error_type, user_id, metadata),
    )


def main():
    client = anthropic.Anthropic()           # reads ANTHROPIC_API_KEY
    model = "claude-sonnet-4-6"               # logged under your pricing key
    sf = get_snowflake()
    cur = sf.cursor()

    status, error_type, in_tok, out_tok = "success", None, 0, 0
    t0 = time.perf_counter()
    try:
        resp = client.messages.create(
            model=model,
            max_tokens=300,
            messages=[{"role": "user", "content": "Summarize Snowflake Cortex in two sentences."}],
        )
        in_tok = resp.usage.input_tokens
        out_tok = resp.usage.output_tokens
        print(resp.content[0].text)
    except Exception as e:                     # noqa: BLE001 — log failures too
        status, error_type = "error", type(e).__name__
        raise
    finally:
        latency_ms = int((time.perf_counter() - t0) * 1000)
        # Map the API model name to a pricing key in MODEL_PRICING:
        log_event(
            cur, app="demo-script", env="dev", model="claude-sonnet-4",
            operation="chat", in_tok=in_tok, out_tok=out_tok,
            latency_ms=latency_ms, status=status, error_type=error_type,
            user_id="local-dev", metadata='{"source":"log_from_python.py"}',
        )
        sf.commit()
        cur.close(); sf.close()
        print(f"Logged event: {in_tok}+{out_tok} tokens, {latency_ms} ms, {status}")


if __name__ == "__main__":
    main()
