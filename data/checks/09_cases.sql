-- Phase 9: support ops can resolve a case, and only once. Resolves the
-- oldest open producer case from the last day that's owed a refund, through
-- RESOLVE_CASE, the same path the app takes. That's one real decision and
-- one correction row, recorded as the caller. Then checks:
--   the decision is recorded, the correction (owed under the policy, less
--   posted) is posted as ORIGIN 'correction',
--   the run's outcome still says what the agent did, and a second call is
--   refused (a decided case is what issues.sql filters out).
-- Then the same for an issue (016): the smallest open issue gets a structured
-- diagnosis, a misfit action is refused, RESOLVE_ISSUE resolves every one of
-- its open cases once with its own correction and note, and a second run
-- resolves none of them again (only cases that arrived in between).
-- just check <connection> 09_cases
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

SET CASE_RUN = (
  SELECT o.RUN_ID FROM RUN_OUTCOMES o
  LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID
  WHERE o.ORIGIN = 'producer' AND o.OUTCOME IN ('false_success', 'wrongful_denial')
    AND o.EXPECTED_STATUS = 'eligible' AND o.LEDGER_POSTED_CENTS < o.REQUESTED_CENTS
    AND o.AT >= DATEADD('hour', -24, SYSDATE()) AND d.RUN_ID IS NULL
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

-- Issues (016): the smallest open issue, diagnosed, then resolved in bulk
SET ISSUE = (
  SELECT SIGNATURE FROM CASE_FACTS
  WHERE ACTION IS NULL AND ORIGIN IN ('agent', 'producer') AND AT >= DATEADD('hour', -24, SYSDATE())
  GROUP BY SIGNATURE ORDER BY COUNT(*) LIMIT 1);
SET OPEN_BEFORE = (
  SELECT COUNT(*) FROM CASE_FACTS
  WHERE SIGNATURE = $ISSUE AND ACTION IS NULL AND ORIGIN IN ('agent', 'producer') AND AT >= DATEADD('hour', -24, SYSDATE()));
SET FIX = (SELECT ANY_VALUE(FIX) FROM CASE_FACTS WHERE SIGNATURE = $ISSUE);

CALL DIAGNOSE_ISSUE($ISSUE, FALSE);
SET DX = (SELECT TO_JSON($1) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));
CALL RESOLVE_ISSUE($ISSUE, 'reverse_everything', '09_cases check');
SET WRONG = (SELECT TO_JSON($1) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));
CALL RESOLVE_ISSUE($ISSUE, $FIX, '09_cases check: {order_id} asked {requested}, corrected by {correction}, ends at {final}');
SET BULK = (SELECT TO_JSON($1) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));
CALL RESOLVE_ISSUE($ISSUE, $FIX, '09_cases check: again');
SET AGAIN = (SELECT TO_JSON($1) FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())));

SELECT $ISSUE AS ISSUE, $FIX AS FIX, $OPEN_BEFORE AS OPEN_BEFORE, PARSE_JSON($DX):root_cause::STRING AS ROOT_CAUSE,
       PARSE_JSON($BULK) AS BULK, PARSE_JSON($AGAIN) AS AGAIN;

WITH batch AS (
  SELECT d.*, f.OWED_CENTS, f.LEDGER_POSTED_CENTS, f.ORDER_ID AS F_ORDER
  FROM CASE_DECISIONS d JOIN CASE_FACTS f ON f.RUN_ID = d.RUN_ID
  WHERE f.SIGNATURE = $ISSUE AND d.NOTE LIKE '09_cases check: %asked%'
)
SELECT IFF(PARSE_JSON($DX):root_cause IS NOT NULL AND ARRAY_SIZE(PARSE_JSON($DX):evidence) > 0
             AND PARSE_JSON($DX):customer_message IS NOT NULL AND PARSE_JSON($DX):agent_fix IS NOT NULL,
           '✓ the issue has a structured diagnosis', TO_VARCHAR(1/0)) AS check_diagnosis,
       IFF(NOT PARSE_JSON($WRONG):ok::BOOLEAN, '✓ an action that does not fit is refused', TO_VARCHAR(1/0)) AS check_fits,
       -- At least what was open before the call: the producer may add a few in between
       IFF(PARSE_JSON($BULK):resolved::INT >= $OPEN_BEFORE AND (SELECT COUNT(*) FROM batch) >= $OPEN_BEFORE,
           '✓ every open case in the issue resolved', TO_VARCHAR(1/0)) AS check_bulk,
       IFF((SELECT COUNT_IF(CORRECTION_CENTS <> IFF(ACTION IN ('refund', 'reverse'), OWED_CENTS - LEDGER_POSTED_CENTS, 0)) FROM batch) = 0
             AND (SELECT COUNT_IF(NOTE NOT LIKE '%' || F_ORDER || '%' OR NOTE LIKE '%{%') FROM batch) = 0,
           '✓ each case got its own correction and filled-in note', TO_VARCHAR(1/0)) AS check_per_case,
       IFF((SELECT COUNT(*) FROM REFUND_LEDGER l JOIN batch b ON b.LEDGER_ID = l.LEDGER_ID WHERE l.ORIGIN = 'correction')
             = (SELECT COUNT(*) FROM batch WHERE LEDGER_ID IS NOT NULL),
           '✓ one correction row per refund or reversal', TO_VARCHAR(1/0)) AS check_ledger,
       IFF((SELECT COUNT(*) - COUNT(DISTINCT RUN_ID) FROM CASE_DECISIONS) = 0,
           '✓ no case is ever decided twice', TO_VARCHAR(1/0)) AS check_again;
