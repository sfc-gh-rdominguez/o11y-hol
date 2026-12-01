-- Phase 5: per OTel source, how many runs' spans share the RUN_ID trace and
-- carry the RUN_ID as conversation ID. Records the rates, then fails unless
-- every source reaches 90% on both. Trace delivery is best effort, so this is
-- a rate, not an all-or-nothing join.
-- just check <connection> 05_trace_match -D since='<timestamp>'
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

CREATE TABLE IF NOT EXISTS TRACE_MATCH_RATES (
  RECORDED_AT TIMESTAMP_LTZ, SINCE TIMESTAMP_NTZ, SOURCE STRING, RUNS INT,
  TRACE_MATCHED INT, CONVERSATION_MATCHED INT, TRACE_MATCH_RATE FLOAT, CONVERSATION_MATCH_RATE FLOAT
) COMMENT = 'Phase 5 history: per-source trace and conversation-ID match rates';

CREATE OR REPLACE TEMPORARY TABLE RUNS_SINCE AS
SELECT RUN_ID FROM REFUND_OUTCOMES
WHERE AT >= '&{since}' AND VARIANT IN ('swift', 'assured', 'precise') AND ORIGIN = 'agent';

-- Each source's spans, with the conversation ID where that source keeps it
CREATE OR REPLACE TEMPORARY TABLE SOURCE_SPANS AS
SELECT CASE scope:"name"::STRING
         WHEN 'aigateway/tracing' THEN 'gateway'
         WHEN 'langsmith' THEN 'langgraph'
         WHEN 'com.anthropic.sdk.python' THEN 'anthropic_sdk'
       END AS SOURCE,
       trace:"trace_id"::STRING AS TRACE_ID,
       COALESCE(record_attributes:"gen_ai.conversation.id",
                record_attributes:"langsmith.metadata.conversation_id")::STRING AS CONVERSATION_ID
FROM TABLE(AGENT_TRACE_TABLE('SNOWFLAKE'))
WHERE timestamp >= DATEADD('minute', -10, '&{since}'::TIMESTAMP_NTZ)
  AND scope:"name"::STRING IN ('aigateway/tracing', 'langsmith', 'com.anthropic.sdk.python');

-- One set of rates per batch: rechecking a batch replaces its rows
DELETE FROM TRACE_MATCH_RATES WHERE SINCE = '&{since}';
INSERT INTO TRACE_MATCH_RATES
WITH flags AS (
  SELECT s.SOURCE, r.RUN_ID,
         MAX(IFF(x.TRACE_ID = r.RUN_ID, 1, 0)) AS TRACE_HIT,
         MAX(IFF(x.CONVERSATION_ID = r.RUN_ID, 1, 0)) AS CONVERSATION_HIT
  FROM RUNS_SINCE r
  CROSS JOIN (SELECT column1 AS SOURCE FROM VALUES ('gateway'), ('langgraph'), ('anthropic_sdk')) s
  LEFT JOIN SOURCE_SPANS x
    ON x.SOURCE = s.SOURCE AND (x.TRACE_ID = r.RUN_ID OR x.CONVERSATION_ID = r.RUN_ID)
  GROUP BY s.SOURCE, r.RUN_ID
)
SELECT CURRENT_TIMESTAMP(), '&{since}', SOURCE, COUNT(*),
       SUM(TRACE_HIT), SUM(CONVERSATION_HIT),
       SUM(TRACE_HIT) / COUNT(*), SUM(CONVERSATION_HIT) / COUNT(*)
FROM flags
GROUP BY SOURCE;

CREATE OR REPLACE TEMPORARY TABLE LATEST_RATES AS
SELECT * FROM TRACE_MATCH_RATES WHERE SINCE = '&{since}';

SELECT SOURCE, RUNS, TRACE_MATCHED, CONVERSATION_MATCHED,
       ROUND(100 * TRACE_MATCH_RATE, 1) AS TRACE_MATCH_PCT, ROUND(100 * CONVERSATION_MATCH_RATE, 1) AS CONVERSATION_MATCH_PCT
FROM LATEST_RATES ORDER BY SOURCE;

SELECT IFF(COUNT(*) = 3 AND MIN(RUNS) > 0, '✓ rates recorded for all three sources', TO_VARCHAR(1/0)) AS check_recorded,
       IFF(MIN(TRACE_MATCH_RATE) >= 0.9, '✓ every source shares the RUN_ID trace', TO_VARCHAR(1/0)) AS check_trace,
       IFF(MIN(CONVERSATION_MATCH_RATE) >= 0.9, '✓ every source carries the RUN_ID conversation', TO_VARCHAR(1/0)) AS check_conversation
FROM LATEST_RATES;
