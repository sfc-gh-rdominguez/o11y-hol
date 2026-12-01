-- The queue's header: open cases and money at stake over the same 24 hours
-- and population as queue.sql, and what support ops resolved today (UTC).
-- Binds: none
WITH open AS (
  SELECT COUNT(*) AS OPEN_CASES,
         SUM(ABS(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) - o.LEDGER_POSTED_CENTS)) AS AT_STAKE_CENTS,
         COUNT_IF(o.ORIGIN = 'agent') AS OPEN_REAL
  FROM RUN_OUTCOMES o
  LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID
  WHERE o.AT >= DATEADD('hour', -24, SYSDATE())
    AND o.ORIGIN IN ('agent', 'producer')
    AND o.OUTCOME IN ('false_success', 'over_refund', 'wrongful_denial')
    AND d.RUN_ID IS NULL
),
today AS (
  SELECT COUNT(*) AS RESOLVED_TODAY,
         COALESCE(SUM(IFF(CORRECTION_CENTS > 0, CORRECTION_CENTS, 0)), 0) AS REFUNDED_CENTS,
         COALESCE(SUM(IFF(CORRECTION_CENTS < 0, -CORRECTION_CENTS, 0)), 0) AS REVERSED_CENTS
  FROM CASE_DECISIONS
  WHERE DECIDED_AT >= SYSDATE()::DATE
)
SELECT * FROM open, today
