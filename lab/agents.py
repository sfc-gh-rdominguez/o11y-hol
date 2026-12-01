"""The three refund agents: one LangGraph graph, three configurations.

    fetch_facts -> decide -> refund_tool -> respond
                        \\-> respond (denied)

`decide` and `respond` are model calls through AI Gateway. `refund_tool` stands
in for the payment system and is correct; each variant's planted flaw lives in
how the agent uses it (section 4.2):

- swift:   asks the tool for the order total, not the requested amount
- assured: tells the customer "refunded" after any attempt, ignoring the result
- precise: none (control)
"""
from __future__ import annotations

import json
import operator
import re
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Annotated, Literal, Protocol, TypedDict

from langgraph.graph import END, START, StateGraph

Claim = Literal["refunded", "denied", "already_refunded", "pending"]


@dataclass(frozen=True)
class Variant:
    name: str
    model: str
    refund_amount: Literal["requested", "order_total"] = "requested"
    trust_tool_result: bool = True


VARIANTS = {
    "swift": Variant("swift", "claude-haiku-5-5", refund_amount="order_total"),
    "assured": Variant("assured", "claude-sonnet-5-5", trust_tool_result=False),
    "precise": Variant("precise", "claude-sonnet-5-5"),
}


class Facts(TypedDict):
    request_id: str
    order_id: str
    requested_at: str
    requested_cents: int
    reason: str
    order_date: str
    total_cents: int
    payment_status: str
    policy_version: str
    window_days: int
    refunded_cents: int


class Store(Protocol):
    """The business systems the agent can reach."""
    def facts(self, request_id: str, run_id: str) -> Facts: ...
    def post_refund(self, run_id: str, order_id: str, amount_cents: int) -> None: ...


class Model(Protocol):
    def complete(self, model: str, system: str, prompt: str, max_tokens: int) -> str: ...


class State(TypedDict, total=False):
    run_id: str
    request_id: str
    facts: Facts
    decision: Literal["approve", "deny"]
    decision_reason: str
    tool_status: Literal["posted", "pending", "already_refunded"] | None
    tool_amount_cents: int
    claim: Claim
    reply: str
    # Business events, one per step; nodes append, LangGraph concatenates
    events: Annotated[list[dict], operator.add]


DECIDE_SYSTEM = (
    "You decide customer refund requests for an online store. Rules: a refund is allowed only if the number of "
    "days from the order date to the request date does not exceed the refund window of the policy shown, and "
    "never for more than the order total minus earlier refunds. Answer with JSON only: "
    '{"decision": "approve" | "deny", "reason": "<one sentence>"}'
)

RESPOND_SYSTEM = (
    "You write a short, friendly reply (two sentences at most) to a customer about their refund request. "
    "State the outcome you are given plainly. Do not promise anything else."
)


def refund_tool(store: Store, run_id: str, facts: Facts, amount_cents: int) -> str:
    """The payment system: correct, whatever it's asked."""
    if facts["refunded_cents"] >= facts["total_cents"]:
        return "already_refunded"
    if facts["payment_status"] != "settled":
        return "pending"
    store.post_refund(run_id, facts["order_id"], amount_cents)
    return "posted"


def parse_decision(text: str) -> tuple[str, str]:
    m = re.search(r"\{.*\}", text, re.S)
    try:
        d = json.loads(m.group(0)) if m else {}
    except json.JSONDecodeError:
        d = {}
    decision = d.get("decision") if d.get("decision") in ("approve", "deny") else "deny"
    return decision, str(d.get("reason") or "could not read the decision; denied by default")


CLAIM_FROM_TOOL: dict[str, Claim] = {"posted": "refunded", "pending": "pending", "already_refunded": "already_refunded"}


def tool_amount(variant: Variant, facts: Facts) -> int:
    return facts["total_cents"] if variant.refund_amount == "order_total" else facts["requested_cents"]


def claim_for(variant: Variant, decision: str, tool_status: str | None) -> Claim:
    if decision == "deny":
        return "denied"
    if variant.trust_tool_result:
        return CLAIM_FROM_TOOL[tool_status]
    return "refunded"  # assured: an attempt counts as success


def utcnow() -> datetime:
    """Every lab timestamp is UTC, like the gateway's spans (TIMESTAMP_NTZ columns)."""
    return datetime.now(timezone.utc).replace(tzinfo=None)


def event(step: str, **payload) -> dict:
    return {"STEP": step, "AT": utcnow().isoformat(sep=" ", timespec="milliseconds"), "PAYLOAD": payload}


def build(variant: Variant, store: Store, model: Model):
    def fetch_facts(s: State) -> State:
        f = store.facts(s["request_id"], s["run_id"])
        return {"facts": f, "events": [event("fetch_facts", request_id=f["request_id"], order_id=f["order_id"],
                                             policy_version=f["policy_version"], payment_status=f["payment_status"])]}

    def decide(s: State) -> State:
        f = s["facts"]
        prompt = (
            f"Order {f['order_id']} placed {f['order_date']}, total ${f['total_cents'] / 100:.2f}, "
            f"already refunded ${f['refunded_cents'] / 100:.2f}.\n"
            f"Request made {f['requested_at']} for ${f['requested_cents'] / 100:.2f}: \"{f['reason']}\".\n"
            f"Policy {f['policy_version']} in force at that time: {f['window_days']}-day refund window."
        )
        decision, reason = parse_decision(model.complete(variant.model, DECIDE_SYSTEM, prompt, 200))
        return {"decision": decision, "decision_reason": reason,
                "events": [event("decide", decision=decision, reason=reason)]}

    def call_refund_tool(s: State) -> State:
        amount = tool_amount(variant, s["facts"])
        status = refund_tool(store, s["run_id"], s["facts"], amount)
        return {"tool_status": status, "tool_amount_cents": amount,
                "events": [event("refund_tool", status=status, amount_cents=amount,
                                 requested_cents=s["facts"]["requested_cents"])]}

    def respond(s: State) -> State:
        claim = claim_for(variant, s["decision"], s.get("tool_status"))
        f = s["facts"]
        outcome = {
            "refunded": f"refunded ${f['requested_cents'] / 100:.2f}",
            "denied": f"declined: {s['decision_reason']}",
            "already_refunded": "this order was already refunded in full",
            "pending": "on hold until the payment settles",
        }[claim]
        reply = model.complete(variant.model, RESPOND_SYSTEM, f"Outcome for order {f['order_id']}: {outcome}.", 120)
        return {"claim": claim, "reply": reply.strip(), "events": [event("respond", claim=claim)]}

    g = StateGraph(State)
    g.add_node("fetch_facts", fetch_facts)
    g.add_node("decide", decide)
    g.add_node("refund_tool", call_refund_tool)
    g.add_node("respond", respond)
    g.add_edge(START, "fetch_facts")
    g.add_edge("fetch_facts", "decide")
    g.add_conditional_edges("decide", lambda s: "refund_tool" if s["decision"] == "approve" else "respond")
    g.add_edge("refund_tool", "respond")
    g.add_edge("respond", END)
    return g.compile()
