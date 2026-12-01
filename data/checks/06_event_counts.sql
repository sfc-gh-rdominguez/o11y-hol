-- Phase 6: business events landed through Snowpipe Streaming, at scale.
-- just check <connection> 06_event_counts -D "since=<local time>" -D runs=180 -D history_runs=5000000
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

-- 1. The agent simulation: one outcome row and three or four step events per run
CREATE OR REPLACE TEMPORARY TABLE AGENT_BATCH AS
WITH events AS (SELECT RUN_ID, COUNT(*) AS EVENTS FROM REFUND_EVENTS WHERE ORIGIN = 'agent' GROUP BY RUN_ID)
SELECT o.RUN_ID, o.VARIANT, t.OUTCOME, COALESCE(e.EVENTS, 0) AS EVENTS
FROM REFUND_OUTCOMES o
JOIN RUN_TRUTH t USING (RUN_ID)
LEFT JOIN events e USING (RUN_ID)
WHERE o.ORIGIN = 'agent' AND o.AT >= '&{since}';

SELECT VARIANT, OUTCOME, COUNT(*) AS RUNS FROM AGENT_BATCH GROUP BY ALL ORDER BY 1, 2;

-- 2. Every origin, at a glance
SELECT ORIGIN, COUNT(*) AS RUNS, MIN(AT) AS FIRST_AT, MAX(AT) AS LAST_AT,
       COUNT_IF(AT >= DATEADD('minute', -2, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ)) AS LAST_2_MIN
FROM REFUND_OUTCOMES GROUP BY 1 ORDER BY 1;

SELECT ORIGIN, SOURCE, COUNT(*) AS CALL_ROWS FROM SYNTHETIC_CALLS GROUP BY ALL ORDER BY 1, 2;

SELECT ORIGIN, OUTCOME, COUNT(*) AS RUNS FROM RUN_TRUTH GROUP BY ALL ORDER BY 1, 2;

SHOW WAREHOUSES LIKE 'TRACE_LAB_IWH';
CREATE OR REPLACE TEMPORARY TABLE IWH AS SELECT "type" AS TYPE, "state" AS STATE FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SELECT IFF((SELECT COUNT(*) FROM AGENT_BATCH) = &{runs},
           '✓ an outcome row for each of the &{runs} agent runs', TO_VARCHAR(1/0)) AS check_outcomes,
       IFF((SELECT COUNT_IF(EVENTS BETWEEN 3 AND 4) FROM AGENT_BATCH) = &{runs},
           '✓ every agent run streamed its step events', TO_VARCHAR(1/0)) AS check_events,
       IFF((SELECT COUNT_IF(OUTCOME = 'unclassified') FROM RUN_TRUTH) = 0,
           '✓ every run of every origin has an outcome', TO_VARCHAR(1/0)) AS check_classified;

SELECT IFF((SELECT COUNT(*) FROM REFUND_OUTCOMES WHERE ORIGIN = 'producer'
             AND AT >= DATEADD('minute', -2, CURRENT_TIMESTAMP()::TIMESTAMP_NTZ)) > 0,
           '✓ the producer is streaming', TO_VARCHAR(1/0)) AS check_producer,
       IFF((SELECT COUNT(*) FROM REFUND_OUTCOMES WHERE ORIGIN = 'history') = &{history_runs}
           AND (SELECT COUNT(*) FROM SYNTHETIC_CALLS WHERE ORIGIN = 'history') >= 8 * &{history_runs},
           '✓ history at scale', TO_VARCHAR(1/0)) AS check_history,
       IFF((SELECT COUNT_IF(TYPE = 'INTERACTIVE') FROM IWH) = 1,
           '✓ TRACE_LAB_IWH is interactive', TO_VARCHAR(1/0)) AS check_iwh;
