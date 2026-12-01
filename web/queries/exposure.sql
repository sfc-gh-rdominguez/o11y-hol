-- The agent owner's trend: per UTC day and failure type, how many cases and
-- how much money the agent put at stake (owed under the policy, less posted),
-- and how much support ops has closed.
-- Every origin, so the history gives it depth; synthetic runs are labeled in the UI.
-- Binds: days
SELECT o.AT::DATE AS DAY, o.OUTCOME,
       COUNT(*) AS CASES,
       SUM(ABS(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) - o.LEDGER_POSTED_CENTS)) AS AT_STAKE_CENTS,
       COUNT(d.RUN_ID) AS RESOLVED
FROM RUN_OUTCOMES o
LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID
WHERE o.AT >= DATEADD('day', -?, SYSDATE()::DATE)
  AND o.OUTCOME IN ('false_success', 'over_refund', 'wrongful_denial')
GROUP BY 1, 2
ORDER BY 1, 2
