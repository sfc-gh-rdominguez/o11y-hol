-- Phase 9: support ops resolves cases. A case is a run whose claim and the
-- ledger disagree (false_success, over_refund, wrongful_denial). Resolving
-- one writes a decision, and for a refund or reversal a corrective ledger
-- row with ORIGIN = 'correction'. RUN_OUTCOMES ignores corrections, so the
-- agent's record stays what the agent did.
--
-- Writes go only through RESOLVE_CASE (owner's rights): it checks the case
-- is open and the action fits, and computes the amount itself. The app never
-- sends an amount. Only TRACE_LAB_APP_RESOLVER_RL can call it.
--
-- What's owed comes from the policy, not the request: the requested amount
-- when the rules say eligible, nothing otherwise (pending, ineligible,
-- already refunded). The correction is owed - posted: a refund when positive,
-- a reversal when negative. When it's zero the money is right and only the
-- message was wrong (told "refunded" while the payment is pending): notify.
--
-- CURRENT_USER() inside an owner's-rights procedure is the session's user, so
-- the decision names the person using the app, not the procedure's owner.
-- just app-roles <connection>   (runs after 014)
USE ROLE ACCOUNTADMIN;
CREATE ROLE IF NOT EXISTS TRACE_LAB_APP_RESOLVER_RL COMMENT = 'Lab app: resolve cases (decisions and ledger corrections)';
GRANT ROLE TRACE_LAB_APP_READER_RL TO ROLE TRACE_LAB_APP_RESOLVER_RL;
GRANT ROLE TRACE_LAB_APP_RESOLVER_RL TO ROLE TRACE_LAB_RL;
-- Whoever sets up the lab is its first resolver; grant others the same way
SET me = CURRENT_USER();
GRANT ROLE TRACE_LAB_APP_RESOLVER_RL TO USER IDENTIFIER($me);

USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

CREATE TABLE IF NOT EXISTS CASE_DECISIONS (
  RUN_ID STRING NOT NULL,
  OUTCOME STRING NOT NULL,          -- what the case was when decided
  ACTION STRING NOT NULL,           -- refund | reverse | notify | dismiss
  CORRECTION_CENTS INT NOT NULL,    -- + refunded, - reversed, 0 notified or dismissed
  LEDGER_ID STRING,                 -- the correction row, if any
  NOTE STRING NOT NULL,
  DECIDED_BY STRING NOT NULL,
  DECIDED_AT TIMESTAMP_NTZ NOT NULL
);

-- Every case, open or decided, with the facts side by side, its one fix, and
-- a finding: what the agent did wrong, in plain words, from facts a person can
-- check. SIGNATURE groups cases with the same cause into an issue (016).
CREATE OR REPLACE VIEW CASE_FACTS
  COMMENT = 'Per case: facts, owed, fix, finding, issue signature, and its decision once there is one'
AS
WITH c AS (
  SELECT o.RUN_ID, o.ORIGIN, o.VARIANT, o.MODEL, o.AT, o.REQUEST_ID, o.ORDER_ID, o.CLAIM, o.TOOL_STATUS, o.OUTCOME,
         o.EXPECTED_STATUS, o.PAYMENT_STATUS, o.POLICY_VERSION, f.WINDOW_DAYS, f.AGE_DAYS,
         o.REQUESTED_CENTS, f.TOTAL_CENTS, f.PRIOR_REFUNDED_CENTS, o.LEDGER_POSTED_CENTS,
         IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0) AS OWED_CENTS
  FROM RUN_OUTCOMES o
  JOIN REQUEST_FACTS f ON f.REQUEST_ID = o.REQUEST_ID
  WHERE o.OUTCOME IN ('false_success', 'over_refund', 'wrongful_denial')
),
k AS (
  SELECT c.*,
         ABS(OWED_CENTS - LEDGER_POSTED_CENTS) AS AT_STAKE_CENTS,
         CASE SIGN(OWED_CENTS - LEDGER_POSTED_CENTS) WHEN 1 THEN 'refund' WHEN -1 THEN 'reverse' ELSE 'notify' END AS FIX,
         CASE
           WHEN OUTCOME = 'over_refund' AND LEDGER_POSTED_CENTS = TOTAL_CENTS AND TOTAL_CENTS <> REQUESTED_CENTS
             THEN 'posted_order_total'
           WHEN OUTCOME = 'over_refund' THEN 'overpaid'
           WHEN OUTCOME = 'wrongful_denial' THEN 'denied_eligible'
           WHEN CLAIM = 'refunded' AND TOOL_STATUS = 'pending' THEN 'claimed_pending'
           ELSE 'ledger_short'
         END AS FINDING_KEY
  FROM c
)
SELECT k.*,
       CASE k.FINDING_KEY
         WHEN 'posted_order_total' THEN 'Posted the order total (' || '$' || TO_VARCHAR(k.TOTAL_CENTS / 100, 'FM9,999,990.00')
           || '), not the amount asked ($' || TO_VARCHAR(k.REQUESTED_CENTS / 100, 'FM9,999,990.00') || ').'
         WHEN 'overpaid' THEN 'Posted $' || TO_VARCHAR(k.LEDGER_POSTED_CENTS / 100, 'FM9,999,990.00')
           || ', more than the $' || TO_VARCHAR(k.OWED_CENTS / 100, 'FM9,999,990.00') || ' owed.'
         WHEN 'denied_eligible' THEN 'Denied a refund the policy allows: requested ' || k.AGE_DAYS || ' days after the order, inside the '
           || k.WINDOW_DAYS || '-day window, for $' || TO_VARCHAR(k.REQUESTED_CENTS / 100, 'FM9,999,990.00') || ' of the $'
           || TO_VARCHAR((k.TOTAL_CENTS - k.PRIOR_REFUNDED_CENTS) / 100, 'FM9,999,990.00') || ' still refundable.'
         WHEN 'claimed_pending' THEN 'Told the customer "refunded" while the refund tool returned pending: the payment is '
           || k.PAYMENT_STATUS || ', so nothing can be refunded yet.'
         ELSE 'Told the customer "refunded", but the ledger shows $' || TO_VARCHAR(k.LEDGER_POSTED_CENTS / 100, 'FM9,999,990.00')
           || ' of the $' || TO_VARCHAR(k.OWED_CENTS / 100, 'FM9,999,990.00') || ' owed.'
       END AS FINDING,
       MD5(k.VARIANT || '|' || k.OUTCOME || '|' || k.FIX || '|' || k.FINDING_KEY) AS SIGNATURE,
       d.ACTION, d.CORRECTION_CENTS, d.NOTE, d.DECIDED_BY, d.DECIDED_AT
FROM k
LEFT JOIN CASE_DECISIONS d ON d.RUN_ID = k.RUN_ID;

CREATE OR REPLACE PROCEDURE RESOLVE_CASE(P_RUN_ID STRING, P_ACTION STRING, P_NOTE STRING)
RETURNS OBJECT
LANGUAGE SQL
COMMENT = 'Resolve one open case: record the decision, post the correction'
EXECUTE AS OWNER
AS
$$
DECLARE
  outcome STRING;
  order_id STRING;
  owed INT;
  posted INT;
  allowed STRING;
  cents INT DEFAULT 0;
  ledger_id STRING DEFAULT NULL;
  decided_by STRING DEFAULT CURRENT_USER();
BEGIN
  IF (TRIM(COALESCE(:P_NOTE, '')) = '') THEN
    RETURN OBJECT_CONSTRUCT('ok', FALSE, 'error', 'a note is required');
  END IF;

  -- MAX(): always one row, NULL when the run isn't an open case
  SELECT MAX(o.OUTCOME), MAX(o.ORDER_ID),
         MAX(IFF(o.EXPECTED_STATUS = 'eligible', o.REQUESTED_CENTS, 0)), MAX(o.LEDGER_POSTED_CENTS)
    INTO :outcome, :order_id, :owed, :posted
  FROM RUN_OUTCOMES o
  WHERE o.RUN_ID = :P_RUN_ID
    AND o.OUTCOME IN ('false_success', 'over_refund', 'wrongful_denial')
    AND NOT EXISTS (SELECT 1 FROM CASE_DECISIONS d WHERE d.RUN_ID = o.RUN_ID);
  IF (:outcome IS NULL) THEN
    RETURN OBJECT_CONSTRUCT('ok', FALSE, 'error', 'not an open case');
  END IF;

  -- The one fix the money admits; dismiss always
  cents := :owed - :posted;
  allowed := CASE WHEN :cents > 0 THEN 'refund' WHEN :cents < 0 THEN 'reverse' ELSE 'notify' END;
  IF (:P_ACTION NOT IN (:allowed, 'dismiss')) THEN
    RETURN OBJECT_CONSTRUCT('ok', FALSE, 'error', :P_ACTION || ' does not fit ' || :outcome);
  END IF;

  IF (:P_ACTION IN ('dismiss', 'notify')) THEN
    cents := 0;
  ELSE
    ledger_id := 'corr-' || UUID_STRING();
    INSERT INTO REFUND_LEDGER (LEDGER_ID, ORDER_ID, RUN_ID, AMOUNT_CENTS, POSTED_AT, ORIGIN)
      VALUES (:ledger_id, :order_id, :P_RUN_ID, :cents, SYSDATE(), 'correction');
  END IF;

  INSERT INTO CASE_DECISIONS (RUN_ID, OUTCOME, ACTION, CORRECTION_CENTS, LEDGER_ID, NOTE, DECIDED_BY, DECIDED_AT)
    VALUES (:P_RUN_ID, :outcome, :P_ACTION, :cents, :ledger_id, TRIM(:P_NOTE), :decided_by, SYSDATE());

  RETURN OBJECT_CONSTRUCT('ok', TRUE, 'run_id', :P_RUN_ID, 'outcome', :outcome, 'action', :P_ACTION,
                          'correction_cents', :cents, 'ledger_id', :ledger_id, 'decided_by', :decided_by);
END;
$$;

GRANT SELECT ON TABLE CASE_DECISIONS TO ROLE TRACE_LAB_APP_READER_RL;
GRANT SELECT ON VIEW CASE_FACTS TO ROLE TRACE_LAB_APP_READER_RL;
GRANT USAGE ON PROCEDURE RESOLVE_CASE(STRING, STRING, STRING) TO ROLE TRACE_LAB_APP_RESOLVER_RL;

SHOW GRANTS TO ROLE TRACE_LAB_APP_RESOLVER_RL;
