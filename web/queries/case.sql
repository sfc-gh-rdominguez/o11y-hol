-- One case: the facts side by side (CASE_FACTS: what the customer was told,
-- what the ledger shows, what the policy owes, the finding, its issue), the
-- run's trace aggregates, and its decision once resolved.
-- Binds: run_id
SELECT f.RUN_ID, f.VARIANT, f.ORIGIN, f.AT, f.REQUEST_ID, f.ORDER_ID, f.CLAIM, f.TOOL_STATUS, f.OUTCOME,
       f.EXPECTED_STATUS, f.POLICY_VERSION, f.PAYMENT_STATUS, f.WINDOW_DAYS, f.AGE_DAYS,
       f.REQUESTED_CENTS, f.TOTAL_CENTS, f.PRIOR_REFUNDED_CENTS, f.LEDGER_POSTED_CENTS, f.OWED_CENTS, f.AT_STAKE_CENTS,
       f.FIX, f.FINDING_KEY, f.FINDING, f.SIGNATURE,
       f.ACTION, f.CORRECTION_CENTS, f.NOTE, f.DECIDED_BY, f.DECIDED_AT,
       o.MODEL, o.MODEL_CALLS, o.STEPS, o.INPUT_TOKENS, o.OUTPUT_TOKENS, o.RUN_MS, o.COST_USD
FROM CASE_FACTS f
JOIN RUN_OUTCOMES o ON o.RUN_ID = f.RUN_ID
WHERE f.RUN_ID = ?
