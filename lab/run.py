"""Run agents against seeded requests; stream each run's outcome and events.

    uv run python -m lab.run --variant swift --request REQ-008
    uv run python -m lab.run --variant all --request REQ-002 REQ-004 REQ-008
    uv run python -m lab.run --sample 10 --workers 10   # every category, 10 x 3
    uv run python -m lab.run --all --workers 6          # every seeded request, 60 x 3

Prints one JSON line per run. Outcomes and step events go to REFUND_OUTCOMES
and REFUND_EVENTS through Snowpipe Streaming. Needs SNOWFLAKE_ACCOUNT and
GATEWAY_URL.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor

from lab import scenario, telemetry
from lab.agents import VARIANTS, build
from lab.gateway import GatewayModel, gateway_url, read_pat
from lab.store import SnowflakeStore, connect, outcome_row
from lab.stream import Streams

_local = threading.local()
_stores: list[SnowflakeStore] = []


def _store() -> SnowflakeStore:
    # A connection per worker thread
    if not hasattr(_local, "store"):
        _local.store = SnowflakeStore(connect())
        _stores.append(_local.store)
    return _local.store


def run_one(streams: Streams, variant: str, request_id: str) -> dict:
    run_id = uuid.uuid4().hex
    graph = build(VARIANTS[variant], _store(), GatewayModel(run_id))
    with telemetry.run_root(run_id):
        # LangSmith takes its trace ID from the root run's ID
        state = graph.invoke({"run_id": run_id, "request_id": request_id}, config={
            "run_id": uuid.UUID(run_id), "run_name": f"refund.{variant}",
            "metadata": {"conversation_id": run_id, "variant": variant, "request_id": request_id},
        })
    streams.append("REFUND_EVENTS", [{**e, "RUN_ID": run_id, "ORIGIN": "agent", "SYNTHETIC": True}
                                     for e in state["events"]])
    streams.append("REFUND_OUTCOMES", [outcome_row(run_id, variant, state)])
    return {"run_id": run_id, "variant": variant, "request_id": request_id, "decision": state["decision"],
            "tool_status": state.get("tool_status"), "claim": state["claim"], "reply": state["reply"]}


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--variant", choices=[*VARIANTS, "all"], default="all")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--request", nargs="+")
    g.add_argument("--all", action="store_true", help="every seeded request")
    g.add_argument("--sample", type=int, help="this many requests, spread across every category")
    p.add_argument("--workers", type=int, default=1)
    a = p.parse_args()

    provider = telemetry.setup(gateway_url(os.environ["GATEWAY_URL"]), read_pat())
    streams = Streams(["REFUND_EVENTS", "REFUND_OUTCOMES"], name="agents")
    requests = _store().request_ids() if a.all else scenario.sample(a.sample) if a.sample else a.request
    jobs = [(v, r) for r in requests for v in (VARIANTS if a.variant == "all" else [a.variant])]
    failed = 0
    try:
        with ThreadPoolExecutor(max_workers=a.workers) as pool:
            for fut in [pool.submit(run_one, streams, v, r) for v, r in jobs]:
                try:
                    print(json.dumps(fut.result()), flush=True)
                except Exception as e:  # keep going; the check counts what landed
                    failed += 1
                    print(json.dumps({"error": f"{type(e).__name__}: {e}"}), file=sys.stderr, flush=True)
    finally:
        streams.close()
        telemetry.flush(provider)
        for s in _stores:
            s.conn.close()
    print(json.dumps({"runs": len(jobs) - failed, "failed": failed}), file=sys.stderr)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
