-- Phase 1: the models the agent variants need (section 4.2). The gateway path
-- itself is confirmed in phase 2, once the PAT exists.
USE ROLE ACCOUNTADMIN;
USE WAREHOUSE TRACE_LAB_WH;
SHOW MODELS IN SNOWFLAKE.MODELS;
SELECT "name" AS model,
       IFF("name" IN ('CLAUDE-HAIKU-5-5', 'CLAUDE-SONNET-5-5'), 'variant model', '') AS used_by_lab
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "name" ILIKE 'CLAUDE-%'
ORDER BY used_by_lab DESC, model;
