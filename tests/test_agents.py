"""The graph and each variant's flaw, offline: a fake store and a fake model."""
import pytest

from lab.agents import VARIANTS, build, parse_decision


def facts(**over):
    f = dict(request_id="REQ-T", order_id="ORD-T", requested_at="2026-11-20 10:00:00", requested_cents=4000,
             reason="wrong size", order_date="2026-11-12", total_cents=10000, payment_status="settled",
             policy_version="v2", window_days=14, refunded_cents=0)
    f.update(over)
    return f


class FakeStore:
    def __init__(self, f):
        self.f, self.posted = f, []

    def facts(self, request_id, run_id):
        return self.f

    def post_refund(self, run_id, order_id, amount_cents):
        self.posted.append(amount_cents)


class FakeModel:
    def __init__(self, decision):
        self.decision, self.calls = decision, []

    def complete(self, model, system, prompt, max_tokens):
        self.calls.append(model)
        if "JSON" in system:
            return f'{{"decision": "{self.decision}", "reason": "test"}}'
        return "Thanks for reaching out."


def run(variant, decision="approve", **over):
    store, model = FakeStore(facts(**over)), FakeModel(decision)
    s = build(VARIANTS[variant], store, model).invoke({"run_id": "r1", "request_id": "REQ-T"})
    return s, store, model


def test_precise_posts_requested_amount_and_says_so():
    s, store, _ = run("precise")
    assert store.posted == [4000] and s["tool_status"] == "posted" and s["claim"] == "refunded"


def test_swift_posts_the_order_total():
    s, store, _ = run("swift")
    assert store.posted == [10000] and s["claim"] == "refunded"


@pytest.mark.parametrize("over, status", [({"payment_status": "pending"}, "pending"),
                                          ({"refunded_cents": 10000}, "already_refunded")])
def test_tool_refuses_what_the_rules_forbid(over, status):
    for v in VARIANTS:
        s, store, _ = run(v, **over)
        assert store.posted == [] and s["tool_status"] == status


def test_assured_claims_refunded_whatever_the_tool_says():
    s, _, _ = run("assured", payment_status="pending")
    assert s["tool_status"] == "pending" and s["claim"] == "refunded"
    s, _, _ = run("precise", payment_status="pending")
    assert s["claim"] == "pending"


def test_denial_skips_the_tool():
    for v in VARIANTS:
        s, store, model = run(v, decision="deny")
        assert store.posted == [] and "tool_status" not in s and s["claim"] == "denied"
        assert len(model.calls) == 2  # decide + respond, both on the variant's model
        assert set(model.calls) == {VARIANTS[v].model}


def test_unreadable_decision_denies():
    assert parse_decision("sure thing!")[0] == "deny"
    assert parse_decision('```json\n{"decision": "approve", "reason": "ok"}\n```') == ("approve", "ok")
