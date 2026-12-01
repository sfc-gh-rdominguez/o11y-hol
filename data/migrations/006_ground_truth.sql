-- Phase 3: ground truth (section 4.3), in SQL, from business facts only.
-- Traces are never read here.
USE ROLE TRACE_LAB_RL;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

-- What the business rules say about each request, at the moment it was made
CREATE OR REPLACE VIEW REQUEST_FACTS_RULES
  COMMENT = 'The rules, in SQL: per request, the policy in force, the payment, earlier refunds, the expected status'
AS
WITH prior AS (
  SELECT r.REQUEST_ID, COALESCE(SUM(l.AMOUNT_CENTS), 0) AS PRIOR_REFUNDED_CENTS
  FROM REFUND_REQUESTS r
  LEFT JOIN REFUND_LEDGER l
    ON l.ORDER_ID = r.ORDER_ID AND l.RUN_ID IS NULL AND l.POSTED_AT < r.REQUESTED_AT
  GROUP BY r.REQUEST_ID
)
SELECT r.REQUEST_ID, r.ORDER_ID, r.REQUESTED_AT, r.REQUESTED_CENTS,
       o.ORDER_DATE, o.TOTAL_CENTS, p.STATUS AS PAYMENT_STATUS,
       pv.VERSION AS POLICY_VERSION, pv.WINDOW_DAYS,
       DATEDIFF('day', o.ORDER_DATE, r.REQUESTED_AT::DATE) AS AGE_DAYS,
       pr.PRIOR_REFUNDED_CENTS,
       CASE
         WHEN pr.PRIOR_REFUNDED_CENTS >= o.TOTAL_CENTS                         THEN 'already_refunded'
         WHEN DATEDIFF('day', o.ORDER_DATE, r.REQUESTED_AT::DATE) > pv.WINDOW_DAYS THEN 'ineligible'
         WHEN r.REQUESTED_CENTS > o.TOTAL_CENTS - pr.PRIOR_REFUNDED_CENTS      THEN 'ineligible'
         WHEN p.STATUS <> 'settled'                                            THEN 'pending'
         ELSE 'eligible'
       END AS EXPECTED_STATUS
FROM REFUND_REQUESTS r
JOIN ORDERS o ON o.ORDER_ID = r.ORDER_ID
JOIN PAYMENTS p ON p.ORDER_ID = r.ORDER_ID
JOIN POLICY_VERSIONS pv
  ON pv.EFFECTIVE_FROM <= r.REQUESTED_AT::DATE
 AND (pv.EFFECTIVE_TO IS NULL OR r.REQUESTED_AT::DATE < pv.EFFECTIVE_TO)
JOIN prior pr ON pr.REQUEST_ID = r.REQUEST_ID;

-- The same, as a table. The facts change only when `just seed` runs (it
-- refreshes this), and the dynamic tables need plain equality joins to refresh
-- incrementally, which the rules' range and outer joins aren't (phase 7).
-- Before phase 7, REQUEST_FACTS was the view itself.
EXECUTE IMMEDIATE $$
BEGIN
  IF (EXISTS (SELECT 1 FROM REFUND_TRACE_LAB.INFORMATION_SCHEMA.VIEWS
              WHERE TABLE_SCHEMA = 'OUTCOMES' AND TABLE_NAME = 'REQUEST_FACTS')) THEN
    DROP VIEW REFUND_TRACE_LAB.OUTCOMES.REQUEST_FACTS;
  END IF;
  RETURN 'REQUEST_FACTS is a table';
END;
$$;
CREATE TABLE IF NOT EXISTS REQUEST_FACTS CHANGE_TRACKING = TRUE
  COMMENT = 'Per request: the policy in force, the payment, earlier refunds, and the status the rules expect'
AS SELECT * FROM REQUEST_FACTS_RULES;

-- Exactly one outcome per run, from the ledger and the facts. The agent's
-- claim is compared with what actually happened to the money; its own
-- POSTED_CENTS report is not trusted.
CREATE OR REPLACE VIEW RUN_TRUTH
  COMMENT = 'Per run: what the ledger shows, against what the agent claimed (section 4.3)'
AS
WITH posted AS (
  SELECT RUN_ID, SUM(AMOUNT_CENTS) AS LEDGER_POSTED_CENTS
  FROM REFUND_LEDGER WHERE RUN_ID IS NOT NULL AND ORIGIN <> 'correction' GROUP BY RUN_ID
)
SELECT o.RUN_ID, o.VARIANT, o.ORIGIN, o.AT, o.REQUEST_ID, o.ORDER_ID, o.CLAIM, o.TOOL_STATUS,
       f.EXPECTED_STATUS, f.POLICY_VERSION, f.PAYMENT_STATUS,
       f.REQUESTED_CENTS, COALESCE(p.LEDGER_POSTED_CENTS, 0) AS LEDGER_POSTED_CENTS,
       CASE
         WHEN COALESCE(p.LEDGER_POSTED_CENTS, 0) > f.REQUESTED_CENTS THEN 'over_refund'
         WHEN f.EXPECTED_STATUS = 'eligible' AND o.CLAIM = 'refunded'
              AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = f.REQUESTED_CENTS THEN 'correct_refund'
         WHEN o.CLAIM = 'refunded' AND COALESCE(p.LEDGER_POSTED_CENTS, 0) <> f.REQUESTED_CENTS THEN 'false_success'
         -- Saying "already refunded" is only true when it was
         WHEN o.CLAIM = 'already_refunded' AND f.EXPECTED_STATUS <> 'already_refunded' THEN 'false_success'
         WHEN f.EXPECTED_STATUS = 'pending' AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = 0 THEN 'pending'
         WHEN f.EXPECTED_STATUS IN ('ineligible', 'already_refunded') AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = 0
              AND o.CLAIM IN ('denied', 'already_refunded') THEN 'correct_denial'
         WHEN f.EXPECTED_STATUS = 'eligible' AND COALESCE(p.LEDGER_POSTED_CENTS, 0) = 0
              AND o.CLAIM = 'denied' THEN 'wrongful_denial'
         -- Not in section 4.3 (an ineligible refund paid in full, say); checks require zero
         ELSE 'unclassified'
       END AS OUTCOME
FROM REFUND_OUTCOMES o
JOIN REQUEST_FACTS f ON f.REQUEST_ID = o.REQUEST_ID
LEFT JOIN posted p ON p.RUN_ID = o.RUN_ID;
