-- Phase 7: rollups for the leaderboard and source comparison (section 9.1).
-- Percentiles can't refresh incrementally, so these refresh in full, from
-- RUN_OUTCOMES only (never the ~45M call rows). Every tile is time-filtered
-- (section 9.3), so each row is one fixed window ending now: the last hour,
-- day, week, or 90 days. SCOPE 'agent' is the real runs alone; 'all' adds the
-- synthetic history and producer runs.
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

CREATE OR REPLACE DYNAMIC TABLE ROLLUP_BY_VARIANT
  TARGET_LAG = '1 minute'
  WAREHOUSE = TRACE_LAB_WH
  REFRESH_MODE = FULL
  COMMENT = 'Per window, scope and variant: outcome mix beside cost, latency and self-reported success'
AS
WITH windows (WINDOW_NAME, MINUTES) AS (
  SELECT * FROM VALUES ('1h', 60), ('24h', 1440), ('7d', 10080), ('90d', 129600)
),
scoped AS (
  SELECT w.WINDOW_NAME, s.SCOPE, r.*
  FROM RUN_OUTCOMES r
  JOIN windows w ON r.AT >= DATEADD('minute', -w.MINUTES, SYSDATE())
  JOIN (SELECT column1 AS SCOPE FROM VALUES ('agent'), ('all')) s ON s.SCOPE = 'all' OR r.ORIGIN = 'agent'
)
SELECT WINDOW_NAME, SCOPE, VARIANT, MAX(MODEL) AS MODEL,
       COUNT(*) AS RUNS,
       COUNT_IF(OUTCOME = 'correct_refund') AS CORRECT_REFUND,
       COUNT_IF(OUTCOME = 'correct_denial') AS CORRECT_DENIAL,
       COUNT_IF(OUTCOME = 'pending') AS PENDING,
       COUNT_IF(OUTCOME = 'false_success') AS FALSE_SUCCESS,
       COUNT_IF(OUTCOME = 'over_refund') AS OVER_REFUND,
       COUNT_IF(OUTCOME = 'wrongful_denial') AS WRONGFUL_DENIAL,
       COUNT_IF(OUTCOME = 'unclassified') AS UNCLASSIFIED,
       -- What happened to the money, against what the agent says about itself
       COUNT_IF(OUTCOME IN ('correct_refund', 'correct_denial', 'pending')) / COUNT(*) AS BUSINESS_CORRECT_RATE,
       COUNT_IF(SELF_REPORTED_SUCCESS) / COUNT(*) AS SELF_REPORTED_SUCCESS_RATE,
       SUM(IFF(OUTCOME = 'over_refund', LEDGER_POSTED_CENTS - REQUESTED_CENTS, 0)) AS OVERPAID_CENTS,
       MEDIAN(RUN_MS) AS P50_RUN_MS,
       PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY RUN_MS) AS P95_RUN_MS,
       AVG(INPUT_TOKENS + OUTPUT_TOKENS) AS AVG_TOKENS,
       AVG(COST_USD) AS AVG_COST_USD,
       SUM(COST_USD) AS COST_USD,
       -- Errors the gateway saw; delivery is best effort, so a lower bound
       SUM(GATEWAY_ERRORS) AS GATEWAY_ERRORS_LOWER_BOUND,
       COUNT_IF(HAS_TRACE) / COUNT(*) AS TRACED_RATE,
       MAX(AT) AS LAST_RUN_AT
FROM scoped
GROUP BY WINDOW_NAME, SCOPE, VARIANT;

-- The same per OTel source (section 9.1 screen 3): each source's own view of
-- the runs it saw. Model calls and tokens are the gateway's and the SDK's;
-- steps are LangGraph's.
CREATE OR REPLACE DYNAMIC TABLE ROLLUP_BY_VARIANT_SOURCE
  TARGET_LAG = '1 minute'
  WAREHOUSE = TRACE_LAB_WH
  REFRESH_MODE = FULL
  COMMENT = 'Per window, scope, variant and OTel source: runs seen, latency, tokens and outcome mix'
AS
WITH windows (WINDOW_NAME, MINUTES) AS (
  SELECT * FROM VALUES ('1h', 60), ('24h', 1440), ('7d', 10080), ('90d', 129600)
),
per_source AS (
  SELECT r.*, src.SOURCE,
         CASE src.SOURCE WHEN 'gateway' THEN r.HAS_GATEWAY
                         WHEN 'anthropic_sdk' THEN r.HAS_ANTHROPIC_SDK
                         ELSE r.HAS_LANGGRAPH END AS SEEN,
         CASE src.SOURCE WHEN 'gateway' THEN r.MODEL_MS
                         WHEN 'anthropic_sdk' THEN r.SDK_MS
                         ELSE r.RUN_MS END AS SOURCE_MS,
         CASE src.SOURCE WHEN 'gateway' THEN r.MODEL_CALLS
                         WHEN 'anthropic_sdk' THEN r.SDK_CALLS
                         ELSE r.LANGGRAPH_SPANS END AS SOURCE_SPANS
  FROM RUN_OUTCOMES r
  CROSS JOIN (SELECT column1 AS SOURCE FROM VALUES ('gateway'), ('anthropic_sdk'), ('langgraph')) src
),
scoped AS (
  SELECT w.WINDOW_NAME, s.SCOPE, p.*
  FROM per_source p
  JOIN windows w ON p.AT >= DATEADD('minute', -w.MINUTES, SYSDATE())
  JOIN (SELECT column1 AS SCOPE FROM VALUES ('agent'), ('all')) s ON s.SCOPE = 'all' OR p.ORIGIN = 'agent'
)
SELECT WINDOW_NAME, SCOPE, VARIANT, SOURCE,
       COUNT(*) AS RUNS,
       COUNT_IF(SEEN) AS RUNS_SEEN,
       COUNT_IF(SEEN) / COUNT(*) AS COVERAGE,
       SUM(IFF(SEEN, SOURCE_SPANS, 0)) AS SPANS,
       MEDIAN(IFF(SEEN, SOURCE_MS, NULL)) AS P50_MS,
       PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY IFF(SEEN, SOURCE_MS, NULL)) AS P95_MS,
       AVG(IFF(SEEN AND SOURCE <> 'langgraph', INPUT_TOKENS + OUTPUT_TOKENS, NULL)) AS AVG_TOKENS,
       COUNT_IF(SEEN AND OUTCOME IN ('correct_refund', 'correct_denial', 'pending')) / NULLIF(COUNT_IF(SEEN), 0)
         AS BUSINESS_CORRECT_RATE,
       COUNT_IF(SEEN AND SELF_REPORTED_SUCCESS) / NULLIF(COUNT_IF(SEEN), 0) AS SELF_REPORTED_SUCCESS_RATE,
       COUNT_IF(SEEN AND OUTCOME IN ('false_success', 'over_refund', 'wrongful_denial')) AS MISMATCHES
FROM scoped
GROUP BY WINDOW_NAME, SCOPE, VARIANT, SOURCE;
