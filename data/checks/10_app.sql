-- Phase 10: the app is deployed where the lab expects, owned by the lab role,
-- running, open to the reader role, and allowed to act as its callers on the
-- lab's data and both warehouses.
-- just check <connection> 10_app
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;

SHOW APPLICATION SERVICES LIKE 'TRACE_LAB_APP' IN SCHEMA REFUND_TRACE_LAB.APP;
SET APP = (SELECT TO_JSON(OBJECT_CONSTRUCT('status', "status", 'owner', "owner", 'url', "url"))
           FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));

SHOW GRANTS ON APPLICATION SERVICE REFUND_TRACE_LAB.APP.TRACE_LAB_APP;
SET READER = (SELECT COUNT(*) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
              WHERE "privilege" = 'USAGE' AND "grantee_name" = 'TRACE_LAB_APP_READER_RL');

SHOW CALLER GRANTS TO ROLE TRACE_LAB_RL;
SET CALLER = (SELECT TO_JSON(ARRAY_AGG(DISTINCT "name")) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));

SELECT PARSE_JSON($APP):url::STRING AS URL,
       IFF(PARSE_JSON($APP):status::STRING = 'RUNNING', '✓ TRACE_LAB_APP is running', TO_VARCHAR(1/0)) AS check_running,
       IFF(PARSE_JSON($APP):owner::STRING = 'TRACE_LAB_RL', '✓ owned by TRACE_LAB_RL, so the lab role redeploys it', TO_VARCHAR(1/0)) AS check_owner,
       IFF($READER = 1, '✓ TRACE_LAB_APP_READER_RL can open it', TO_VARCHAR(1/0)) AS check_reader,
       IFF(ARRAY_SIZE(PARSE_JSON($CALLER)) > 0, '✓ TRACE_LAB_RL holds caller grants', TO_VARCHAR(1/0)) AS check_caller,
       PARSE_JSON($CALLER) AS CALLER_GRANTS_ON;
