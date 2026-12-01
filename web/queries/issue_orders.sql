-- One issue's open cases, grouped by customer order: the producer replays the
-- same few dozen orders, so an issue is a handful of customers, each with
-- several runs. Per order: its runs, the money at stake across them, and the
-- run to open: the latest real agent run if there is one (its spans are real),
-- else the latest. Orders with real runs first, then money at stake. A page at
-- a time; ORDERS and RUNS are the issue's totals.
-- Binds: signature, limit, offset
SELECT f.ORDER_ID, ANY_VALUE(f.REQUEST_ID) AS REQUEST_ID,
       COUNT(*) AS RUNS, COUNT_IF(f.ORIGIN = 'agent') AS REAL_RUNS,
       SUM(f.AT_STAKE_CENTS) AS AT_STAKE_CENTS,
       ANY_VALUE(f.REQUESTED_CENTS) AS REQUESTED_CENTS, ANY_VALUE(f.OWED_CENTS) AS OWED_CENTS,
       MAX_BY(f.LEDGER_POSTED_CENTS, f.AT) AS LEDGER_POSTED_CENTS,
       MAX_BY(f.FINDING, f.AT) AS FINDING,
       MAX_BY(f.RUN_ID, IFF(f.ORIGIN = 'agent', '1', '0') || TO_VARCHAR(f.AT, 'YYYYMMDDHH24MISSFF3')) AS OPEN_RUN_ID,
       MIN(f.AT) AS FIRST_AT, MAX(f.AT) AS LAST_AT, DATEDIFF('minute', MAX(f.AT), SYSDATE()) AS AGE_MIN,
       COUNT(*) OVER () AS ORDERS, SUM(COUNT(*)) OVER () AS TOTAL_RUNS
FROM CASE_FACTS f
WHERE f.SIGNATURE = ?
  AND f.AT >= DATEADD('hour', -24, SYSDATE())
  AND f.ORIGIN IN ('agent', 'producer')
  AND f.ACTION IS NULL
GROUP BY f.ORDER_ID
ORDER BY REAL_RUNS > 0 DESC, AT_STAKE_CENTS DESC, f.ORDER_ID
LIMIT ? OFFSET ?
