-- Phase 7: the lab's spans, copied out of AGENT_TRACE_TABLE every minute.
-- A dynamic table can't read AGENT_TRACE_TABLE (its first refresh fails with
-- an internal error, incident 4574824), so this task feeds TRACE_SPANS and the
-- dynamic tables read that. Spans can arrive late, so each run re-reads the
-- last 15 minutes and merges on (TRACE_ID, SPAN_ID).
USE ROLE ACCOUNTADMIN;
GRANT EXECUTE TASK ON ACCOUNT TO ROLE TRACE_LAB_RL;

USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

CREATE TABLE IF NOT EXISTS TRACE_SPANS (
  TRACE_ID STRING NOT NULL, SPAN_ID STRING NOT NULL, PARENT_SPAN_ID STRING,
  SCOPE STRING NOT NULL, SPAN_NAME STRING, SERVICE STRING, USER_NAME STRING,
  START_TS TIMESTAMP_NTZ, END_TS TIMESTAMP_NTZ, STATUS STRING,
  CONVERSATION_ID STRING, MODEL STRING, INPUT_TOKENS INT, OUTPUT_TOKENS INT, HTTP_STATUS INT,
  RECORD_ATTRIBUTES VARIANT,
  SYNCED_AT TIMESTAMP_NTZ
) CHANGE_TRACKING = TRUE
  COMMENT = 'Lab spans from AGENT_TRACE_TABLE: the gateway''s for TRACE_LAB_SVC, and the agents'' own. UTC';

-- Read the window, merge it in. Called by the task, and once by hand with a
-- longer window to pick up spans from before the task existed.
CREATE OR REPLACE PROCEDURE SYNC_TRACE_SPANS(LOOKBACK_MINUTES INT)
RETURNS STRING
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  MERGE INTO TRACE_SPANS t
  USING (
    SELECT trace:"trace_id"::STRING AS TRACE_ID, trace:"span_id"::STRING AS SPAN_ID,
           record:"parent_span_id"::STRING AS PARENT_SPAN_ID,
           scope:"name"::STRING AS SCOPE, record:"name"::STRING AS SPAN_NAME,
           resource_attributes:"service.name"::STRING AS SERVICE,
           resource_attributes:"snow.user.name"::STRING AS USER_NAME,
           start_timestamp AS START_TS, timestamp AS END_TS, record:"status":"code"::STRING AS STATUS,
           COALESCE(record_attributes:"gen_ai.conversation.id",
                    record_attributes:"langsmith.metadata.conversation_id")::STRING AS CONVERSATION_ID,
           record_attributes:"gen_ai.request.model"::STRING AS MODEL,
           TRY_TO_NUMBER(record_attributes:"gen_ai.usage.input_tokens"::STRING) AS INPUT_TOKENS,
           TRY_TO_NUMBER(record_attributes:"gen_ai.usage.output_tokens"::STRING) AS OUTPUT_TOKENS,
           TRY_TO_NUMBER(COALESCE(record_attributes:"http.status_code",
                                  record_attributes:"http.response.status_code")::STRING) AS HTTP_STATUS,
           record_attributes AS RECORD_ATTRIBUTES
    FROM TABLE(AGENT_TRACE_TABLE('SNOWFLAKE'))
    WHERE timestamp >= DATEADD('minute', -:LOOKBACK_MINUTES, SYSDATE())
      AND ((scope:"name"::STRING = 'aigateway/tracing' AND resource_attributes:"snow.user.name"::STRING = 'TRACE_LAB_SVC')
           OR resource_attributes:"service.name"::STRING = 'trace-lab-agents')
    QUALIFY ROW_NUMBER() OVER (PARTITION BY TRACE_ID, SPAN_ID ORDER BY END_TS DESC) = 1
  ) s
  ON t.TRACE_ID = s.TRACE_ID AND t.SPAN_ID = s.SPAN_ID
  WHEN NOT MATCHED THEN INSERT
    (TRACE_ID, SPAN_ID, PARENT_SPAN_ID, SCOPE, SPAN_NAME, SERVICE, USER_NAME, START_TS, END_TS, STATUS,
     CONVERSATION_ID, MODEL, INPUT_TOKENS, OUTPUT_TOKENS, HTTP_STATUS, RECORD_ATTRIBUTES, SYNCED_AT)
  VALUES
    (s.TRACE_ID, s.SPAN_ID, s.PARENT_SPAN_ID, s.SCOPE, s.SPAN_NAME, s.SERVICE, s.USER_NAME, s.START_TS, s.END_TS,
     s.STATUS, s.CONVERSATION_ID, s.MODEL, s.INPUT_TOKENS, s.OUTPUT_TOKENS, s.HTTP_STATUS, s.RECORD_ATTRIBUTES,
     SYSDATE());
  RETURN 'merged ' || SQLROWCOUNT || ' new spans';
END;
$$;

-- Everything from today's runs, before the task's 15-minute window
CALL SYNC_TRACE_SPANS(7 * 24 * 60);

CREATE OR REPLACE TASK SYNC_TRACE_SPANS_TASK
  WAREHOUSE = TRACE_LAB_WH
  SCHEDULE = '1 MINUTE'
  COMMENT = 'Copies new lab spans into TRACE_SPANS; just stop suspends it'
AS
  CALL SYNC_TRACE_SPANS(15);
ALTER TASK SYNC_TRACE_SPANS_TASK RESUME;

SELECT SCOPE, COUNT(*) AS SPANS, COUNT(DISTINCT TRACE_ID) AS TRACES, MAX(END_TS) AS LAST_SPAN
FROM TRACE_SPANS GROUP BY 1 ORDER BY 1;
