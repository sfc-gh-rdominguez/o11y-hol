-- Phase 9: support ops can resolve a case, and only once. Resolves the
-- oldest open producer case from the last hour that's owed a refund, through
-- RESOLVE_CASE, the same path the app takes. That's one real decision and
-- one correction row, recorded as the caller. Then checks:
--   the decision is recorded, the correction (owed under the policy, less
--   posted) is posted as ORIGIN 'correction',
--   the run's outcome still says what the agent did, and a second call is
--   refused (a decided case is what queue.sql filters out).
-- just check <connection> 09_cases
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

SET CASE_RUN = (
  SELECT o.RUN_ID FROM RUN_OUTCOMES o
  LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID
  WHERE o.ORIGIN = 'producer' AND o.OUTCOME IN ('false_success', 'wrongful_denial')
    AND o.EXPECTED_STATUS = 'eligible' AND o.LEDGER_POSTED_CENTS < o.REQUESTED_CENTS
    AND o.AT >= DATEADD('hour', -1, SYSDATE()) AND d.RUN_ID IS NULL
  ORDER BY o.AT LIMIT 1);

CALL RESOLVE_CASE($CASE_RUN, 'refund', '09_cases check: refund the shortfall');
SET FIRST = (SELECT TO_JSON($1) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));
CALL RESOLVE_CASE($CASE_RUN, 'refund', '09_cases check: a second time');
SET SECOND = (SELECT TO_JSON($1) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));

SELECT $CASE_RUN AS RUN_ID, PARSE_JSON($FIRST) AS FIRST_CALL, PARSE_JSON($SECOND) AS SECOND_CALL;

SELECT IFF(PARSE_JSON($FIRST):ok::BOOLEAN, '✓ the case resolved', TO_VARCHAR(1/0)) AS check_resolved,
       IFF((SELECT COUNT(*) FROM CASE_DECISIONS WHERE RUN_ID = $CASE_RUN AND DECIDED_BY = CURRENT_USER()) = 1,
           '✓ one decision, recorded as the caller', TO_VARCHAR(1/0)) AS check_decision,
       IFF((SELECT SUM(AMOUNT_CENTS) FROM REFUND_LEDGER WHERE RUN_ID = $CASE_RUN AND ORIGIN = 'correction')
             = (SELECT REQUESTED_CENTS - LEDGER_POSTED_CENTS FROM RUN_OUTCOMES WHERE RUN_ID = $CASE_RUN),
           '✓ the correction is what was owed and not paid, as ORIGIN correction', TO_VARCHAR(1/0)) AS check_correction,
       IFF((SELECT OUTCOME FROM RUN_TRUTH WHERE RUN_ID = $CASE_RUN) IN ('false_success', 'wrongful_denial'),
           '✓ the agent''s outcome is unchanged', TO_VARCHAR(1/0)) AS check_outcome,
       IFF(NOT PARSE_JSON($SECOND):ok::BOOLEAN, '✓ a second resolve is refused', TO_VARCHAR(1/0)) AS check_once;
