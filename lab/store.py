"""The business systems, as the agent sees them: Snowflake, as TRACE_LAB_SVC."""
from __future__ import annotations

import os
import pathlib
from datetime import datetime

import snowflake.connector

from lab.agents import Facts

FACTS_SQL = """
SELECT r.REQUEST_ID, r.ORDER_ID, r.REQUESTED_AT, r.REQUESTED_CENTS, r.REASON,
       o.ORDER_DATE, o.TOTAL_CENTS, p.STATUS AS PAYMENT_STATUS,
       pv.VERSION AS POLICY_VERSION, pv.WINDOW_DAYS,
       (SELECT COALESCE(SUM(l.AMOUNT_CENTS), 0) FROM REFUND_LEDGER l
         WHERE l.ORDER_ID = r.ORDER_ID AND (l.RUN_ID IS NULL OR l.RUN_ID = %(run_id)s)) AS REFUNDED_CENTS
FROM REFUND_REQUESTS r
JOIN ORDERS o ON o.ORDER_ID = r.ORDER_ID
JOIN PAYMENTS p ON p.ORDER_ID = r.ORDER_ID
-- The version in force when the request was made
JOIN POLICY_VERSIONS pv
  ON pv.EFFECTIVE_FROM <= r.REQUESTED_AT::DATE
 AND (pv.EFFECTIVE_TO IS NULL OR r.REQUESTED_AT::DATE < pv.EFFECTIVE_TO)
WHERE r.REQUEST_ID = %(request_id)s
"""


def connect():
    pat = pathlib.Path(os.environ.get("PAT_FILE", "keys/trace_lab.pat")).read_text().strip()
    return snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"], user="TRACE_LAB_SVC", password=pat,
        role="TRACE_LAB_APP_RL", warehouse="TRACE_LAB_WH", database="REFUND_TRACE_LAB", schema="OUTCOMES",
        enable_server_session_keep_alive_auto_detection=False,
    )


class SnowflakeStore:
    def __init__(self, conn):
        self.conn = conn

    def facts(self, request_id: str, run_id: str) -> Facts:
        cur = self.conn.cursor(snowflake.connector.DictCursor)
        row = cur.execute(FACTS_SQL, {"request_id": request_id, "run_id": run_id}).fetchone()
        if row is None:
            raise LookupError(f"no request {request_id} (seeded? policy in force?)")
        return Facts(
            request_id=row["REQUEST_ID"], order_id=row["ORDER_ID"], requested_at=str(row["REQUESTED_AT"]),
            requested_cents=row["REQUESTED_CENTS"], reason=row["REASON"], order_date=str(row["ORDER_DATE"]),
            total_cents=row["TOTAL_CENTS"], payment_status=row["PAYMENT_STATUS"],
            policy_version=row["POLICY_VERSION"], window_days=row["WINDOW_DAYS"],
            refunded_cents=row["REFUNDED_CENTS"],
        )

    def post_refund(self, run_id: str, order_id: str, amount_cents: int) -> None:
        self.conn.cursor().execute(
            "INSERT INTO REFUND_LEDGER (LEDGER_ID, ORDER_ID, RUN_ID, AMOUNT_CENTS, POSTED_AT) "
            "VALUES (%(id)s, %(order)s, %(run)s, %(amount)s, %(at)s)",
            {"id": f"LED-{run_id}", "order": order_id, "run": run_id, "amount": amount_cents,
             "at": datetime.now().isoformat(sep=" ", timespec="seconds")})

    def request_ids(self) -> list[str]:
        return [r[0] for r in self.conn.cursor().execute(
            "SELECT REQUEST_ID FROM REFUND_REQUESTS ORDER BY REQUEST_ID").fetchall()]


def outcome_row(run_id: str, variant: str, state: dict, origin: str = "agent") -> dict:
    """The run's REFUND_OUTCOMES row: what the agent claimed, and what its tool said."""
    f = state["facts"]
    posted = state.get("tool_amount_cents", 0) if state.get("tool_status") == "posted" else 0
    return {"RUN_ID": run_id, "VARIANT": variant, "REQUEST_ID": f["request_id"], "ORDER_ID": f["order_id"],
            "CLAIM": state["claim"], "TOOL_STATUS": state.get("tool_status"),
            "REQUESTED_CENTS": f["requested_cents"], "POSTED_CENTS": posted,
            "AT": datetime.now().isoformat(sep=" ", timespec="milliseconds"), "ORIGIN": origin, "SYNTHETIC": True}
