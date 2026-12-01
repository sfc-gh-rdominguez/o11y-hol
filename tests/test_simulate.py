"""Synthetic runs follow the same flaws and always land in a section 4.3 outcome."""
import random
from collections import Counter
from datetime import datetime

from lab.simulate import expected_status, synthetic_run


def facts(**over):
    f = dict(request_id="REQ-T", order_id="ORD-T", requested_at="2026-11-20 10:00:00", requested_cents=4000,
             reason="wrong size", order_date="2026-11-12", total_cents=10000, payment_status="settled",
             policy_version="v2", window_days=14, refunded_cents=0)
    f.update(over)
    return f


def outcome(rows, f):
    """RUN_TRUTH, in Python, for one synthetic run."""
    o = rows["REFUND_OUTCOMES"][0]
    posted = sum(r["AMOUNT_CENTS"] for r in rows["REFUND_LEDGER"])
    exp, claim, req = expected_status(f), o["CLAIM"], f["requested_cents"]
    if posted > req:
        return "over_refund"
    if exp == "eligible" and claim == "refunded" and posted == req:
        return "correct_refund"
    if claim == "refunded" and posted != req:
        return "false_success"
    if claim == "already_refunded" and exp != "already_refunded":
        return "false_success"
    if exp == "pending" and posted == 0:
        return "pending"
    if exp in ("ineligible", "already_refunded") and posted == 0 and claim in ("denied", "already_refunded"):
        return "correct_denial"
    if exp == "eligible" and posted == 0 and claim == "denied":
        return "wrongful_denial"
    return "unclassified"


CASES = {
    "eligible": facts(),
    "pending": facts(payment_status="pending"),
    "ineligible": facts(order_date="2026-10-01"),
    "already_refunded": facts(refunded_cents=10000),
}


def test_expected_status():
    for status, f in CASES.items():
        assert expected_status(f) == status


def test_flaws_and_every_outcome_classified():
    rng = random.Random(1)
    seen = Counter()
    for variant in ("swift", "assured", "precise"):
        for name, f in CASES.items():
            for _ in range(200):
                rows = synthetic_run(rng, variant, f, datetime(2026, 11, 20, 12), "producer")
                seen[(variant, name, outcome(rows, f))] += 1
    assert not [k for k in seen if k[2] == "unclassified"]
    assert seen[("swift", "eligible", "over_refund")] > 150        # posts the total on a partial request
    assert seen[("assured", "pending", "false_success")] == 200    # says refunded; tool said pending
    assert seen[("precise", "pending", "pending")] == 200
    assert seen[("precise", "eligible", "correct_refund")] > 180
    assert seen[("swift", "eligible", "wrongful_denial")] > 0      # the stand-in model's mistakes


def test_call_rows_join_their_run():
    rows = synthetic_run(random.Random(2), "precise", CASES["eligible"], datetime(2026, 11, 20, 12), "history")
    run_id = rows["REFUND_OUTCOMES"][0]["RUN_ID"]
    assert len(run_id) == 32
    calls = rows["SYNTHETIC_CALLS"]
    assert {c["RUN_ID"] for c in calls} == {run_id}
    assert Counter(c["SOURCE"] for c in calls) == {"langgraph": 5, "anthropic_sdk": 2, "gateway": 2}
    assert [e["STEP"] for e in rows["REFUND_EVENTS"]] == ["fetch_facts", "decide", "refund_tool", "respond"]


def test_events_carry_the_evidence_a_diagnosis_needs():
    # swift on a partial request: the tool posts the order total, beside what was asked
    rows = synthetic_run(random.Random(3), "swift", CASES["eligible"], datetime(2026, 11, 20, 12), "producer")
    steps = {e["STEP"]: e["PAYLOAD"] for e in rows["REFUND_EVENTS"]}
    if steps["decide"]["decision"] == "approve":
        assert "refund window" in steps["decide"]["reason"]
        tool = steps["refund_tool"]
        assert tool["requested_cents"] == CASES["eligible"]["requested_cents"]
        assert tool["amount_cents"] == CASES["eligible"]["total_cents"]
    else:
        assert "policy" in steps["decide"]["reason"]
