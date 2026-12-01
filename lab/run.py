"""Run agents against seeded requests and record each run's outcome.

    uv run python -m lab.run --variant swift --request REQ-008
    uv run python -m lab.run --variant all --request REQ-002 REQ-004 REQ-008

Prints one JSON line per run. Needs SNOWFLAKE_ACCOUNT and GATEWAY_URL.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import uuid

from lab import telemetry
from lab.agents import VARIANTS, build
from lab.gateway import GatewayModel, gateway_url, read_pat
from lab.store import SnowflakeStore, connect


def run_one(store: SnowflakeStore, variant: str, request_id: str) -> dict:
    run_id = uuid.uuid4().hex
    graph = build(VARIANTS[variant], store, GatewayModel(run_id))
    with telemetry.run_root(run_id):
        # LangSmith takes its trace ID from the root run's ID
        state = graph.invoke({"run_id": run_id, "request_id": request_id}, config={
            "run_id": uuid.UUID(run_id), "run_name": f"refund.{variant}",
            "metadata": {"conversation_id": run_id, "variant": variant, "request_id": request_id},
        })
    store.record_outcome(run_id, variant, state)
    return {"run_id": run_id, "variant": variant, "request_id": request_id, "decision": state["decision"],
            "tool_status": state.get("tool_status"), "claim": state["claim"], "reply": state["reply"]}


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--variant", choices=[*VARIANTS, "all"], default="all")
    p.add_argument("--request", nargs="+", required=True)
    a = p.parse_args()
    provider = telemetry.setup(gateway_url(os.environ["GATEWAY_URL"]), read_pat())
    store = SnowflakeStore(connect())
    try:
        for request_id in a.request:
            for v in VARIANTS if a.variant == "all" else [a.variant]:
                print(json.dumps(run_one(store, v, request_id)), flush=True)
    finally:
        store.conn.close()
        telemetry.flush(provider)
    sys.exit(0)


if __name__ == "__main__":
    main()
