-- The queue's header: open cases, issues and money at stake over the same 24
-- hours and population as issues.sql, and what support ops resolved today (UTC).
-- Binds: none
WITH open AS (
  SELECT COUNT(*) AS OPEN_CASES, COUNT(DISTINCT SIGNATURE) AS ISSUES,
         SUM(AT_STAKE_CENTS) AS AT_STAKE_CENTS
  FROM CASE_FACTS
  WHERE AT >= DATEADD('hour', -24, SYSDATE())
    AND ORIGIN IN ('agent', 'producer')
    AND ACTION IS NULL
),
today AS (
  SELECT COUNT(*) AS RESOLVED_TODAY,
         COALESCE(SUM(IFF(CORRECTION_CENTS > 0, CORRECTION_CENTS, 0)), 0) AS REFUNDED_CENTS,
         COALESCE(SUM(IFF(CORRECTION_CENTS < 0, -CORRECTION_CENTS, 0)), 0) AS REVERSED_CENTS
  FROM CASE_DECISIONS
  WHERE DECIDED_AT >= SYSDATE()::DATE
)
SELECT * FROM open, today
