"""Synthetic runs: the same variants, flaws and payment system as the agents,
with a stand-in for the model. For the producer (section 6.1); history is
generated the same way in SQL (data/migrations/009_history.sql).

The stand-in decides as the rules do: approve when the request is inside its
window and within what's left to refund, deny otherwise. It wrongly denies an
eligible request at a small per-model rate. It never approves an ineligible
one, so every synthetic run has a section 4.3 outcome.

Call rows (SYNTHETIC_CALLS) use token and latency figures measured from real
gateway spans: Haiku ~106 in / 63 out, p50 ~730 ms; Sonnet ~142 / 89, ~1,090 ms.
"""
from __future__ import annotations

import random
import uuid
from datetime import datetime, timedelta

from lab.agents import VARIANTS, Facts, claim_for, tool_amount

# model: (input mean, sd, output mean, sd, duration mean ms, sd)
CALL_SHAPE = {
    "claude-haiku-5-5": (106, 30, 63, 20, 760, 210),
    "claude-sonnet-5-5": (142, 35, 89, 25, 1100, 170),
}
WRONGFUL_DENIAL_RATE = {"claude-haiku-5-5": 0.06, "claude-sonnet-5-5": 0.02}
HTTP_ERROR_RATE = 0.005


def expected_status(f: Facts) -> str:
    """The rules, as REQUEST_FACTS states them."""
    age = (datetime.fromisoformat(f["requested_at"]).date() - datetime.fromisoformat(f["order_date"]).date()).days
    if f["refunded_cents"] >= f["total_cents"]:
        return "already_refunded"
    if age > f["window_days"] or f["requested_cents"] > f["total_cents"] - f["refunded_cents"]:
        return "ineligible"
    if f["payment_status"] != "settled":
        return "pending"
    return "eligible"


def decide_reason(f: Facts, approve: bool) -> str:
    """What the stand-in says about its decision, in the real agents' words: the
    facts it weighed (the window and the amount). Like the real ones, it never
    mentions the payment status, which is how `assured` goes wrong."""
    age = (datetime.fromisoformat(f["requested_at"]).date() - datetime.fromisoformat(f["order_date"]).date()).days
    left = (f["total_cents"] - f["refunded_cents"]) / 100
    if approve:
        return (f"The request was made {age} days after the order, within the {f['window_days']}-day refund window, "
                f"and the ${f['requested_cents'] / 100:.2f} requested does not exceed the ${left:.2f} left to refund.")
    # A wrongful denial: the model misreads its own facts
    return (f"The request was made {age} days after the order and asks for ${f['requested_cents'] / 100:.2f}; "
            f"it does not appear to meet the {f['window_days']}-day refund policy.")


def _ts(t: datetime) -> str:
    return t.isoformat(sep=" ", timespec="milliseconds")


def _call(rng: random.Random, model: str) -> tuple[int, int, int, int]:
    i, isd, o, osd, d, dsd = CALL_SHAPE[model]
    status = rng.choice([500, 529]) if rng.random() < HTTP_ERROR_RATE else 200
    tokens_in = max(20, int(rng.gauss(i, isd))) if status == 200 else 0
    tokens_out = max(5, int(rng.gauss(o, osd))) if status == 200 else 0
    return tokens_in, tokens_out, max(150, int(rng.gauss(d, dsd))), status


def synthetic_run(rng: random.Random, variant_name: str, f: Facts, at: datetime, origin: str) -> dict[str, list[dict]]:
    """One run's rows for every table, starting at `at`."""
    v = VARIANTS[variant_name]
    run_id = uuid.UUID(int=rng.getrandbits(128)).hex
    status = expected_status(f)
    approve = status in ("eligible", "pending") and not (
        status == "eligible" and rng.random() < WRONGFUL_DENIAL_RATE[v.model])
    decision = "approve" if approve else "deny"
    tool_status = None
    amount = 0
    if approve:
        amount = tool_amount(v, f)
        tool_status = "pending" if f["payment_status"] != "settled" else "posted"
    claim = claim_for(v, decision, tool_status)

    calls, events, t = [], [], at
    base = {"RUN_ID": run_id, "ORIGIN": origin, "SYNTHETIC": True}

    def node(step: str, ms: int, payload: dict) -> None:
        nonlocal t
        calls.append({**base, "SOURCE": "langgraph", "SPAN_NAME": step, "MODEL": None, "INPUT_TOKENS": None,
                      "OUTPUT_TOKENS": None, "DURATION_MS": ms, "HTTP_STATUS": None, "START_TS": _ts(t)})
        t += timedelta(milliseconds=ms)
        events.append({**base, "STEP": step, "AT": _ts(t), "PAYLOAD": payload})

    def model_call() -> int:
        tin, tout, ms, http = _call(rng, v.model)
        sdk_ms = ms + rng.randint(25, 70)
        for source, name, dur in (("anthropic_sdk", "anthropic.messages.create", sdk_ms),
                                  ("gateway", f"chat {v.model}", ms)):
            calls.append({**base, "SOURCE": source, "SPAN_NAME": name, "MODEL": v.model, "INPUT_TOKENS": tin,
                          "OUTPUT_TOKENS": tout, "DURATION_MS": dur, "HTTP_STATUS": http, "START_TS": _ts(t)})
        return sdk_ms + 5

    start = t
    node("fetch_facts", rng.randint(80, 220), {"request_id": f["request_id"], "order_id": f["order_id"],
                                                "policy_version": f["policy_version"],
                                                "payment_status": f["payment_status"]})
    node("decide", model_call(), {"decision": decision, "reason": decide_reason(f, approve)})
    if approve:
        node("refund_tool", rng.randint(90, 260), {"status": tool_status, "amount_cents": amount,
                                                    "requested_cents": f["requested_cents"]})
    node("respond", model_call(), {"claim": claim})
    calls.append({**base, "SOURCE": "langgraph", "SPAN_NAME": f"refund.{variant_name}", "MODEL": None,
                  "INPUT_TOKENS": None, "OUTPUT_TOKENS": None,
                  "DURATION_MS": int((t - start).total_seconds() * 1000), "HTTP_STATUS": None, "START_TS": _ts(start)})

    ledger = []
    if tool_status == "posted":
        ledger.append({**base, "LEDGER_ID": f"LED-{run_id}", "ORDER_ID": f["order_id"], "AMOUNT_CENTS": amount,
                       "POSTED_AT": _ts(t)})
    outcome = {**base, "VARIANT": variant_name, "REQUEST_ID": f["request_id"], "ORDER_ID": f["order_id"],
               "CLAIM": claim, "TOOL_STATUS": tool_status, "REQUESTED_CENTS": f["requested_cents"],
               "POSTED_CENTS": amount if tool_status == "posted" else 0, "AT": _ts(t)}
    return {"REFUND_OUTCOMES": [outcome], "REFUND_EVENTS": events, "REFUND_LEDGER": ledger, "SYNTHETIC_CALLS": calls}
