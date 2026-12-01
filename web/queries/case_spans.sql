-- One case's calls and spans, from all three sources, in time order. From
-- GATEWAY_CALLS, so synthetic runs show their call rows too. Offsets are from
-- the run's first span. Bounded to the run's 10 minutes so the ~45M-row table
-- prunes by its START_TS clustering.
-- Binds: run_id, run_id
WITH r AS (SELECT AT FROM RUN_OUTCOMES WHERE RUN_ID = ?)
SELECT SOURCE, SPAN_NAME, MODEL, INPUT_TOKENS, OUTPUT_TOKENS, HTTP_STATUS, START_TS, DURATION_MS,
       DATEDIFF('millisecond', MIN(START_TS) OVER (), START_TS) AS OFFSET_MS
FROM GATEWAY_CALLS
WHERE CONVERSATION_ID = ?
  AND START_TS BETWEEN (SELECT DATEADD('minute', -10, AT) FROM r) AND (SELECT DATEADD('minute', 10, AT) FROM r)
ORDER BY START_TS
