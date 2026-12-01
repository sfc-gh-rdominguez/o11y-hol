-- Phase 7: dynamic tables (section 6). Both sides of the join land here:
-- calls from the traces, outcomes from the business events.
--
--   TRACE_SPANS (task) + SYNTHETIC_CALLS ──> GATEWAY_CALLS          incremental
--   GATEWAY_CALLS + REFUND_OUTCOMES + ledger ──> RUN_OUTCOMES       incremental
--   RUN_OUTCOMES ──> ROLLUP_BY_VARIANT, ROLLUP_BY_VARIANT_SOURCE    full (percentiles)
--
-- Incremental refresh is what keeps a 1-minute lag affordable over ~45M call
-- rows; REFRESH_MODE = INCREMENTAL fails at creation rather than fall back.
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

-- The cost estimate's price table (section 6): dollars per million tokens.
-- Illustrative list prices; metered billing is in AI_GATEWAY_USAGE_HISTORY.
CREATE TABLE IF NOT EXISTS PRICES (
  MODEL STRING NOT NULL, INPUT_USD_PER_MTOK FLOAT NOT NULL, OUTPUT_USD_PER_MTOK FLOAT NOT NULL
) COMMENT = 'Illustrative per-million-token prices for the cost estimate; not billing';
MERGE INTO PRICES p USING (SELECT * FROM VALUES
  ('claude-haiku-5-5', 1.0, 5.0),
  ('claude-sonnet-5-5', 3.0, 15.0)) s (MODEL, I, O)
ON p.MODEL = s.MODEL
WHEN NOT MATCHED THEN INSERT VALUES (s.MODEL, s.I, s.O);

ALTER TABLE REFUND_OUTCOMES SET CHANGE_TRACKING = TRUE;
ALTER TABLE REFUND_LEDGER SET CHANGE_TRACKING = TRUE;
ALTER TABLE SYNTHETIC_CALLS SET CHANGE_TRACKING = TRUE;

-- One row per call-level span: model calls from the gateway and the Anthropic
-- SDK, and LangGraph's graph and node spans. CONVERSATION_ID is the RUN_ID.
CREATE OR REPLACE DYNAMIC TABLE GATEWAY_CALLS
  TARGET_LAG = '1 minute'
  WAREHOUSE = TRACE_LAB_WH
  REFRESH_MODE = INCREMENTAL
  CLUSTER BY (START_TS::DATE)
  COMMENT = 'Calls per run: real spans (ORIGIN agent) and synthetic call rows (history, producer)'
AS
SELECT TRACE_ID, CONVERSATION_ID,
       CASE SCOPE WHEN 'aigateway/tracing' THEN 'gateway'
                  WHEN 'com.anthropic.sdk.python' THEN 'anthropic_sdk'
                  WHEN 'langsmith' THEN 'langgraph' END AS SOURCE,
       SPAN_NAME, MODEL, INPUT_TOKENS, OUTPUT_TOKENS,
       DATEDIFF('millisecond', START_TS, END_TS) AS DURATION_MS, HTTP_STATUS, START_TS,
       'agent' AS ORIGIN
FROM TRACE_SPANS
WHERE SCOPE IN ('aigateway/tracing', 'com.anthropic.sdk.python', 'langsmith')
UNION ALL
SELECT RUN_ID, RUN_ID, SOURCE, SPAN_NAME, MODEL, INPUT_TOKENS, OUTPUT_TOKENS, DURATION_MS, HTTP_STATUS, START_TS, ORIGIN
FROM SYNTHETIC_CALLS;

-- One row per run: what it claimed, what the ledger shows, its outcome
-- (section 4.3, as RUN_TRUTH), and what its trace says. Traces are LEFT JOINed:
-- delivery is best effort, so a run without spans keeps its outcome.
CREATE OR REPLACE DYNAMIC TABLE RUN_OUTCOMES
  TARGET_LAG = '1 minute'
  WAREHOUSE = TRACE_LAB_WH
  REFRESH_MODE = INCREMENTAL
  CLUSTER BY (AT::DATE)
  COMMENT = 'Per run: claim vs ledger outcome, beside trace aggregates and estimated cost'
AS
WITH posted AS (
  -- What the agent posted; support ops' corrections (015) don't count toward its outcome
  SELECT RUN_ID, SUM(AMOUNT_CENTS) AS LEDGER_POSTED_CENTS
  FROM REFUND_LEDGER WHERE RUN_ID IS NOT NULL AND ORIGIN <> 'correction' GROUP BY RUN_ID
),
calls AS (
  SELECT c.CONVERSATION_ID AS RUN_ID,
         -- Model calls, counted once: the gateway's view where there is one
         COUNT_IF(c.SOURCE = 'gateway') AS MODEL_CALLS,
         COUNT_IF(c.SOURCE = 'langgraph' AND c.SPAN_NAME NOT LIKE 'refund.%') AS STEPS,
         SUM(IFF(c.SOURCE = 'gateway', c.INPUT_TOKENS, 0)) AS INPUT_TOKENS,
         SUM(IFF(c.SOURCE = 'gateway', c.OUTPUT_TOKENS, 0)) AS OUTPUT_TOKENS,
         SUM(IFF(c.SOURCE = 'gateway', c.DURATION_MS, 0)) AS MODEL_MS,
         MAX(IFF(c.SOURCE = 'langgraph' AND c.SPAN_NAME LIKE 'refund.%', c.DURATION_MS, NULL)) AS RUN_MS,
         COUNT_IF(c.SOURCE = 'gateway' AND c.HTTP_STATUS >= 400) AS GATEWAY_ERRORS,
         COUNT_IF(c.SOURCE = 'anthropic_sdk') AS SDK_CALLS,
         SUM(IFF(c.SOURCE = 'anthropic_sdk', c.DURATION_MS, 0)) AS SDK_MS,
         COUNT_IF(c.SOURCE = 'langgraph') AS LANGGRAPH_SPANS,
         SUM(IFF(c.SOURCE = 'gateway',
                 c.INPUT_TOKENS * p.INPUT_USD_PER_MTOK + c.OUTPUT_TOKENS * p.OUTPUT_USD_PER_MTOK, 0)) / 1e6 AS COST_USD,
         MAX(IFF(c.SOURCE = 'gateway', c.MODEL, NULL)) AS MODEL,
         COUNT_IF(c.SOURCE = 'gateway') > 0 AS HAS_GATEWAY,
         COUNT_IF(c.SOURCE = 'anthropic_sdk') > 0 AS HAS_ANTHROPIC_SDK,
         COUNT_IF(c.SOURCE = 'langgraph') > 0 AS HAS_LANGGRAPH
  FROM GATEWAY_CALLS c
  LEFT JOIN PRICES p ON p.MODEL = c.MODEL
  GROUP BY c.CONVERSATION_ID
)
SELECT o.RUN_ID, o.VARIANT, o.ORIGIN, o.AT, o.REQUEST_ID, o.ORDER_ID, o.CLAIM, o.TOOL_STATUS,
       f.EXPECTED_STATUS, f.POLICY_VERSION, f.PAYMENT_STATUS,
       f.REQUESTED_CENTS, COALESCE(p.LEDGER_POSTED_CENTS, 0) AS LEDGER_POSTED_CENTS,
       -- Section 4.3; the same rules as RUN_TRUTH
       CASE
         WHEN COALESCE(p.LEDGER_POSTED_CENTS, 0) > f.REQUESTED_CENTS THEN 'over_refund'
         WHEN f.EXPECTED_STATUS = 'eligible' AND o.CLAIM = 'refunded'
              AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = f.REQUESTED_CENTS THEN 'correct_refund'
         WHEN o.CLAIM = 'refunded' AND COALESCE(p.LEDGER_POSTED_CENTS, 0) <> f.REQUESTED_CENTS THEN 'false_success'
         WHEN o.CLAIM = 'already_refunded' AND f.EXPECTED_STATUS <> 'already_refunded' THEN 'false_success'
         WHEN f.EXPECTED_STATUS = 'pending' AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = 0 THEN 'pending'
         WHEN f.EXPECTED_STATUS IN ('ineligible', 'already_refunded') AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = 0
              AND o.CLAIM IN ('denied', 'already_refunded') THEN 'correct_denial'
         WHEN f.EXPECTED_STATUS = 'eligible' AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = 0
              AND o.CLAIM = 'denied' THEN 'wrongful_denial'
         ELSE 'unclassified'
       END AS OUTCOME,
       -- What the agent would report about itself
       o.CLAIM IN ('refunded', 'already_refunded') AS SELF_REPORTED_SUCCESS,
       c.MODEL, c.MODEL_CALLS, c.STEPS, c.INPUT_TOKENS, c.OUTPUT_TOKENS, c.MODEL_MS, c.RUN_MS, c.GATEWAY_ERRORS,
       c.SDK_CALLS, c.SDK_MS, c.LANGGRAPH_SPANS,
       c.COST_USD, COALESCE(c.HAS_GATEWAY, FALSE) AS HAS_GATEWAY,
       COALESCE(c.HAS_ANTHROPIC_SDK, FALSE) AS HAS_ANTHROPIC_SDK, COALESCE(c.HAS_LANGGRAPH, FALSE) AS HAS_LANGGRAPH,
       c.RUN_ID IS NOT NULL AS HAS_TRACE
FROM REFUND_OUTCOMES o
JOIN REQUEST_FACTS f ON f.REQUEST_ID = o.REQUEST_ID
LEFT JOIN posted p ON p.RUN_ID = o.RUN_ID
LEFT JOIN calls c ON c.RUN_ID = o.RUN_ID
WHERE o.VARIANT IN ('swift', 'assured', 'precise');
