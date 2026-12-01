"""Background producer: synthetic runs streamed continuously (section 6.1).

    uv run python -m lab.producer --rate 0.65

Streams REFUND_OUTCOMES, REFUND_EVENTS, REFUND_LEDGER and SYNTHETIC_CALLS,
tagged ORIGIN = 'producer', at about --rate runs per second until stopped.
The default, 0.65, is the history's own rate (5M runs over 90 days), so today
looks like every other day instead of a spike, and the queue grows by about a
case every 12 seconds: live, but not noise
(SIGTERM or Ctrl-C). Runs in Docker via `just producer-up`; `just stop` ends it.
"""
from __future__ import annotations

import argparse
import random
import signal
import sys
import time

from lab.agents import VARIANTS, utcnow
from lab.simulate import synthetic_run
from lab.store import SnowflakeStore, connect
from lab.stream import Streams

TABLES = ["REFUND_OUTCOMES", "REFUND_EVENTS", "REFUND_LEDGER", "SYNTHETIC_CALLS"]


def main() -> None:
    p = argparse.ArgumentParser()
    # The history's rate: 5,000,000 runs / 90 days / 86,400 s ≈ 0.64 runs/s
    p.add_argument("--rate", type=float, default=0.65, help="runs per second")
    a = p.parse_args()

    store = SnowflakeStore(connect())
    # Facts without any run's own refunds: what every synthetic run starts from
    facts = [store.facts(r, run_id="producer") for r in store.request_ids()]
    store.conn.close()
    streams = Streams(TABLES, name="producer")
    rng = random.Random()
    stopping = False

    def stop(*_):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print(f"producer: {a.rate:g} runs/s across {len(facts)} requests; stop with `just stop`", flush=True)

    total, tick, owed = 0, time.monotonic(), 0.0
    while not stopping:
        now = time.monotonic()
        owed += (now - tick) * a.rate
        tick = now
        batch = {t: [] for t in TABLES}
        for _ in range(int(owed)):
            rows = synthetic_run(rng, rng.choice(list(VARIANTS)), rng.choice(facts), utcnow(), "producer")
            for t in TABLES:
                batch[t].extend(rows[t])
        owed -= int(owed)
        # The money first: an outcome must never land before its ledger row, or
        # RUN_OUTCOMES briefly sees "refunded, nothing posted" (false_success)
        for t in ("REFUND_LEDGER", "SYNTHETIC_CALLS", "REFUND_EVENTS"):
            streams.append(t, batch[t])
        if batch["REFUND_LEDGER"]:
            streams.wait_committed("REFUND_LEDGER")
        streams.append("REFUND_OUTCOMES", batch["REFUND_OUTCOMES"])
        total += len(batch["REFUND_OUTCOMES"])
        if total and total % 1000 < len(batch["REFUND_OUTCOMES"]):
            print(f"producer: {total} runs streamed", flush=True)
        time.sleep(1)

    streams.close()
    print(f"producer: stopped after {total} runs", flush=True)
    sys.exit(0)


if __name__ == "__main__":
    main()
