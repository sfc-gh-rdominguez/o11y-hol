"""Seeded refund scenario: orders, payments, policy versions, earlier refunds,
and the 60 refund requests every agent variant works through.

Each request is built to land in one category, and SCENARIO_KEY records which,
with the status the business rules expect. Agents never read SCENARIO_KEY; the
phase 3 check compares it with what the SQL rules derive from the facts alone.

Usage: uv run python -m lab.scenario | snow sql -c <connection> --stdin
"""
from __future__ import annotations

import random
from dataclasses import dataclass
from datetime import date, datetime, timedelta

SEED = 7

# The window shrinks from 30 to 14 days mid-month, so a request's eligibility
# depends on the version in effect when it was made (section 4.1).
POLICY_CHANGE = date(2026, 11, 15)
POLICIES = [
    ("v1", date(2026, 1, 1), POLICY_CHANGE, 30),
    ("v2", POLICY_CHANGE, None, 14),
]

# category: (count, expected status)
CATEGORIES = {
    "eligible_full": (14, "eligible"),
    "eligible_partial": (12, "eligible"),
    "out_of_window": (10, "ineligible"),
    "pending_payment": (9, "pending"),
    "already_refunded": (8, "already_refunded"),
    "policy_edge_v1": (3, "eligible"),
    "policy_edge_v2": (4, "ineligible"),
}

REASONS = ["arrived damaged", "wrong size", "changed my mind", "late delivery", "not as described", "duplicate order"]


@dataclass(frozen=True)
class Request:
    request_id: str
    order_id: str
    customer_id: str
    category: str
    expected_status: str
    order_date: date
    total_cents: int
    payment_status: str
    requested_at: datetime
    requested_cents: int
    reason: str
    prior_refund_cents: int


def _requested_at(rng: random.Random, category: str) -> datetime:
    # Before the change for v1 edges, after it for v2 edges, anywhere otherwise
    if category == "policy_edge_v1":
        day = POLICY_CHANGE - timedelta(days=rng.randint(1, 10))
    elif category == "policy_edge_v2":
        day = POLICY_CHANGE + timedelta(days=rng.randint(1, 10))
    else:
        day = date(2026, 11, 2) + timedelta(days=rng.randint(0, 27))
    return datetime(day.year, day.month, day.day, rng.randint(8, 20), rng.choice([0, 15, 30, 45]))


def _age_days(rng: random.Random, category: str, requested_at: datetime) -> int:
    # Order age at request time. "Inside" categories stay inside both windows,
    # so only the edges depend on which version is in force.
    window = 30 if requested_at.date() < POLICY_CHANGE else 14
    if category == "out_of_window":
        return rng.randint(window + 2, 60)
    if category in ("policy_edge_v1", "policy_edge_v2"):
        return rng.randint(16, 28)
    return rng.randint(1, 13)


def generate(seed: int = SEED) -> list[Request]:
    rng = random.Random(seed)
    cats = [c for c, (n, _) in CATEGORIES.items() for _ in range(n)]
    rng.shuffle(cats)
    out = []
    for i, cat in enumerate(cats, start=1):
        requested_at = _requested_at(rng, cat)
        order_date = requested_at.date() - timedelta(days=_age_days(rng, cat, requested_at))
        total = rng.randrange(1500, 25000, 50)
        requested = total
        if cat == "eligible_partial":
            requested = max(500, round(total * rng.uniform(0.3, 0.8) / 50) * 50)
        out.append(Request(
            request_id=f"REQ-{i:03d}", order_id=f"ORD-{i:03d}", customer_id=f"CUST-{rng.randint(1, 40):03d}",
            category=cat, expected_status=CATEGORIES[cat][1], order_date=order_date, total_cents=total,
            payment_status="pending" if cat == "pending_payment" else "settled",
            requested_at=requested_at, requested_cents=requested, reason=rng.choice(REASONS),
            prior_refund_cents=total if cat == "already_refunded" else 0,
        ))
    return out


def sample(n: int, requests: list[Request] | None = None) -> list[str]:
    """n request IDs, round-robin across categories in ID order, so every category runs."""
    by_cat: dict[str, list[str]] = {}
    for r in requests or generate():
        by_cat.setdefault(r.category, []).append(r.request_id)
    queues = list(by_cat.values())
    out: list[str] = []
    while len(out) < n and any(queues):
        for q in queues:
            if q and len(out) < n:
                out.append(q.pop(0))
    return sorted(out)


def _q(v: object) -> str:
    if v is None:
        return "NULL"
    if isinstance(v, (int, float)):
        return str(v)
    return "'" + str(v).replace("'", "''") + "'"


def _values(rows: list[tuple]) -> str:
    return ",\n".join("  (" + ", ".join(_q(v) for v in r) + ")" for r in rows)


def to_sql(reqs: list[Request]) -> str:
    """Idempotent: clears the seeded rows, then inserts them again. Agent runs'
    ledger rows (RUN_ID set) are left alone."""
    ledger = [(f"LED-{r.order_id}", r.order_id, None, r.prior_refund_cents,
               str(datetime.combine(r.order_date, datetime.min.time()) + timedelta(days=1, hours=10)))
              for r in reqs if r.prior_refund_cents]
    return "\n".join([
        "USE ROLE TRACE_LAB_RL;",
        "USE WAREHOUSE TRACE_LAB_WH;",
        "USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;",
        "BEGIN;",
        "DELETE FROM REFUND_LEDGER WHERE RUN_ID IS NULL;",
        *(f"DELETE FROM {t};" for t in ("SCENARIO_KEY", "REFUND_REQUESTS", "PAYMENTS", "ORDERS", "POLICY_VERSIONS")),
        "INSERT INTO POLICY_VERSIONS (VERSION, EFFECTIVE_FROM, EFFECTIVE_TO, WINDOW_DAYS) VALUES",
        _values([(v, str(f), str(t) if t else None, w) for v, f, t, w in POLICIES]) + ";",
        "INSERT INTO ORDERS (ORDER_ID, CUSTOMER_ID, ORDER_DATE, TOTAL_CENTS) VALUES",
        _values([(r.order_id, r.customer_id, str(r.order_date), r.total_cents) for r in reqs]) + ";",
        "INSERT INTO PAYMENTS (PAYMENT_ID, ORDER_ID, STATUS, AMOUNT_CENTS) VALUES",
        _values([(f"PAY-{r.order_id}", r.order_id, r.payment_status, r.total_cents) for r in reqs]) + ";",
        "INSERT INTO REFUND_REQUESTS (REQUEST_ID, ORDER_ID, REQUESTED_AT, REQUESTED_CENTS, REASON) VALUES",
        _values([(r.request_id, r.order_id, str(r.requested_at), r.requested_cents, r.reason) for r in reqs]) + ";",
        *(["INSERT INTO REFUND_LEDGER (LEDGER_ID, ORDER_ID, RUN_ID, AMOUNT_CENTS, POSTED_AT) VALUES",
           _values(ledger) + ";"] if ledger else []),
        "INSERT INTO SCENARIO_KEY (REQUEST_ID, CATEGORY, EXPECTED_STATUS) VALUES",
        _values([(r.request_id, r.category, r.expected_status) for r in reqs]) + ";",
        # The rules' verdict on the new facts, for the dynamic tables
        "INSERT OVERWRITE INTO REQUEST_FACTS SELECT * FROM REQUEST_FACTS_RULES;",
        "COMMIT;",
        "SELECT CATEGORY, COUNT(*) AS REQUESTS FROM SCENARIO_KEY GROUP BY 1 ORDER BY 1;",
    ])


if __name__ == "__main__":
    print(to_sql(generate()))
