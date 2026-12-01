-- One case: what the customer was told, what the ledger shows, what the
-- rules expected, the run's trace aggregates, and its decision once resolved.
-- Binds: run_id
SELECT o.RUN_ID, o.VARIANT, o.ORIGIN, o.AT, o.REQUEST_ID, o.ORDER_ID, o.CLAIM, o.TOOL_STATUS, o.EXPECTED_STATUS,
       o.POLICY_VERSION, o.PAYMENT_STATUS, o.REQUESTED_CENTS, o.LEDGER_POSTED_CENTS, o.OUTCOME,
       IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) AS OWED_CENTS,
       ABS(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) - o.LEDGER_POSTED_CENTS) AS AT_STAKE_CENTS,
       CASE SIGN(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) - o.LEDGER_POSTED_CENTS) WHEN 1 THEN 'refund' WHEN -1 THEN 'reverse' ELSE 'notify' END AS FIX,
       o.MODEL, o.MODEL_CALLS, o.STEPS, o.INPUT_TOKENS, o.OUTPUT_TOKENS, o.MODEL_MS, o.RUN_MS, o.COST_USD,
       o.HAS_GATEWAY, o.HAS_ANTHROPIC_SDK, o.HAS_LANGGRAPH,
       d.ACTION, d.CORRECTION_CENTS, d.NOTE, d.DECIDED_BY, d.DECIDED_AT
FROM RUN_OUTCOMES o
LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID
WHERE o.RUN_ID = ?
