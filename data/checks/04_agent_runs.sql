-- Phase 4: one request ran end to end on every variant. For each variant's
-- latest run: an outcome row, a ground-truth outcome, and the gateway spans of
-- its model calls under the run's ID. Fails until all three variants pass.
-- just check <connection> 04_agent_runs
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

CREATE OR REPLACE TEMPORARY TABLE LATEST_RUNS AS
SELECT t.VARIANT, t.RUN_ID, t.REQUEST_ID, t.EXPECTED_STATUS, o.TOOL_STATUS, t.CLAIM, t.LEDGER_POSTED_CENTS,
       t.REQUESTED_CENTS, t.OUTCOME,
       (SELECT COUNT(*) FROM TABLE(AGENT_TRACE_TABLE('SNOWFLAKE')) s
         WHERE s.timestamp >= DATEADD('hour', -2, CURRENT_TIMESTAMP())
           AND s.scope:"name"::STRING = 'aigateway/tracing'
           AND s.record_attributes:"gen_ai.conversation.id"::STRING = t.RUN_ID
           AND s.trace:"trace_id"::STRING = t.RUN_ID
           AND TRY_TO_NUMBER(s.record_attributes:"http.status_code"::STRING) = 200) AS GATEWAY_SPANS
FROM RUN_TRUTH t
JOIN REFUND_OUTCOMES o ON o.RUN_ID = t.RUN_ID
WHERE t.VARIANT IN ('swift', 'assured', 'precise') AND t.ORIGIN = 'agent'
QUALIFY ROW_NUMBER() OVER (PARTITION BY t.VARIANT ORDER BY o.AT DESC) = 1;

SELECT * FROM LATEST_RUNS ORDER BY VARIANT;

SELECT IFF(COUNT(*) = 3, '✓ a run for every variant', TO_VARCHAR(1/0)) AS check_variants,
       IFF(COUNT_IF(OUTCOME = 'unclassified') = 0, '✓ every run has a ground-truth outcome', TO_VARCHAR(1/0)) AS check_outcomes,
       -- decide + respond: two model calls per run
       IFF(COUNT_IF(GATEWAY_SPANS >= 2) = 3, '✓ gateway spans carry each RUN_ID', TO_VARCHAR(1/0)) AS check_spans
FROM LATEST_RUNS;
