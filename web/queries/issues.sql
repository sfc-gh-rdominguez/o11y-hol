-- Support ops' queue, as issues: the last 24 hours of live runs whose claim and
-- the ledger disagree, grouped by cause (CASE_FACTS.SIGNATURE: variant,
-- outcome, fix, finding). Issues with real agent runs first (they carry real
-- gateway spans, so they demo best), then money at stake. With the cached
-- diagnosis's root cause, when there is one.
--
-- Resolving clears an issue's open cases, but the agent keeps making the
-- mistake until someone fixes it, so new cases arrive. Each issue says when
-- it was last resolved, by whom, how many cases that took, and how many have
-- arrived since. Only issues with open cases are listed.
-- Binds: none
WITH live AS (
  SELECT f.*, MAX(f.DECIDED_AT) OVER (PARTITION BY f.SIGNATURE) AS LAST_RESOLVED_AT
  FROM CASE_FACTS f
  WHERE f.AT >= DATEADD('hour', -24, SYSDATE())
    AND f.ORIGIN IN ('agent', 'producer')
)
SELECT l.SIGNATURE, ANY_VALUE(l.VARIANT) AS VARIANT, ANY_VALUE(l.MODEL) AS MODEL, ANY_VALUE(l.OUTCOME) AS OUTCOME,
       ANY_VALUE(l.FIX) AS FIX, ANY_VALUE(l.FINDING_KEY) AS FINDING_KEY,
       MAX_BY(IFF(l.ACTION IS NULL, l.FINDING, NULL), l.AT) AS LATEST_FINDING,
       COUNT_IF(l.ACTION IS NULL) AS CASES,
       COUNT_IF(l.ACTION IS NULL AND l.ORIGIN = 'agent') AS REAL_CASES,
       SUM(IFF(l.ACTION IS NULL, l.AT_STAKE_CENTS, 0)) AS AT_STAKE_CENTS,
       MIN(IFF(l.ACTION IS NULL, l.AT, NULL)) AS FIRST_AT, MAX(IFF(l.ACTION IS NULL, l.AT, NULL)) AS LAST_AT,
       ANY_VALUE(l.LAST_RESOLVED_AT) AS LAST_RESOLVED_AT,
       MAX_BY(l.DECIDED_BY, l.DECIDED_AT) AS LAST_RESOLVED_BY,
       COUNT_IF(l.DECIDED_AT = l.LAST_RESOLVED_AT) AS LAST_RESOLVED_CASES,
       COUNT_IF(l.ACTION IS NULL AND l.AT > l.LAST_RESOLVED_AT) AS NEW_SINCE,
       ANY_VALUE(g.DIAGNOSIS:root_cause::STRING) AS ROOT_CAUSE
FROM live l
-- PROMPT_VERSION as in DIAGNOSE_ISSUE (016)
LEFT JOIN ISSUE_DIAGNOSES g ON g.SIGNATURE = l.SIGNATURE AND g.PROMPT_VERSION = 2
GROUP BY l.SIGNATURE
HAVING COUNT_IF(l.ACTION IS NULL) > 0
ORDER BY REAL_CASES > 0 DESC, AT_STAKE_CENTS DESC, CASES DESC
