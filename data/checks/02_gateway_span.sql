-- Phase 2: the spike's spans landed. Fails until both are there.
-- just check <connection> 02_gateway_span -D run_id=<RUN_ID>
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;

SELECT scope:"name"::STRING                                      AS source,
       record:"name"::STRING                                     AS span,
       trace:"trace_id"::STRING                                  AS trace_id,
       record_attributes:"gen_ai.conversation.id"::STRING        AS conversation_id,
       TRY_TO_NUMBER(record_attributes:"http.status_code"::STRING) AS http_status,
       record_attributes:"gen_ai.usage.input_tokens"::INT        AS input_tokens,
       record_attributes:"gen_ai.usage.output_tokens"::INT       AS output_tokens
FROM TABLE(AGENT_TRACE_TABLE('SNOWFLAKE'))
WHERE timestamp >= DATEADD('hour', -2, CURRENT_TIMESTAMP())
  AND (record_attributes:"gen_ai.conversation.id"::STRING = '&{run_id}' OR trace:"trace_id"::STRING = '&{run_id}')
ORDER BY start_timestamp;

SELECT IFF(COUNT_IF(scope:"name"::STRING = 'aigateway/tracing'
                    AND record_attributes:"gen_ai.conversation.id"::STRING = '&{run_id}') >= 1,
           '✓ gateway span carries gen_ai.conversation.id', TO_VARCHAR(1/0)) AS check_gateway_span,
       IFF(COUNT_IF(scope:"name"::STRING <> 'aigateway/tracing') >= 1,
           '✓ client span shares the trace', TO_VARCHAR(1/0)) AS check_client_span,
       IFF(COUNT(DISTINCT trace:"trace_id"::STRING) = 1,
           '✓ one trace_id across both', TO_VARCHAR(1/0)) AS check_one_trace
FROM TABLE(AGENT_TRACE_TABLE('SNOWFLAKE'))
WHERE timestamp >= DATEADD('hour', -2, CURRENT_TIMESTAMP())
  AND (record_attributes:"gen_ai.conversation.id"::STRING = '&{run_id}' OR trace:"trace_id"::STRING = '&{run_id}');
