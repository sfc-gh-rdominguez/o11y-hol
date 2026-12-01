-- Support ops' queue: open cases from the last 24 hours. Real agent runs
-- first, then most money at stake, then oldest. The producer replays a few
-- dozen seeded requests, so without this its copies would fill the queue. A case is a run whose claim and the ledger disagree;
-- it leaves the queue once CASE_DECISIONS has a row for it. Money at stake is
-- what's owed under the policy (the request when eligible, else nothing) less
-- what was posted; FIX is the one correction that settles it (RESOLVE_CASE).
-- Live runs only: real agent runs and the producer's (synthetic, flagged).
-- Binds: outcome ('' for all three)
SELECT o.RUN_ID, o.ORIGIN, o.VARIANT, o.AT, o.REQUEST_ID, o.ORDER_ID, o.CLAIM, o.OUTCOME,
       o.REQUESTED_CENTS, o.LEDGER_POSTED_CENTS,
       IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) AS OWED_CENTS,
       ABS(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) - o.LEDGER_POSTED_CENTS) AS AT_STAKE_CENTS,
       CASE SIGN(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) - o.LEDGER_POSTED_CENTS) WHEN 1 THEN 'refund' WHEN -1 THEN 'reverse' ELSE 'notify' END AS FIX,
       DATEDIFF('minute', o.AT, SYSDATE()) AS AGE_MIN
FROM RUN_OUTCOMES o
LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID
WHERE o.AT >= DATEADD('hour', -24, SYSDATE())
  AND o.ORIGIN IN ('agent', 'producer')
  AND o.OUTCOME IN ('false_success', 'over_refund', 'wrongful_denial')
  AND (? = '' OR o.OUTCOME = ?)
  AND d.RUN_ID IS NULL
ORDER BY o.ORIGIN = 'agent' DESC, AT_STAKE_CENTS DESC, o.AT
LIMIT 50
