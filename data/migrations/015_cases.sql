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
GRANT USAGE ON PROCEDURE RESOLVE_CASE(STRING, STRING, STRING) TO ROLE TRACE_LAB_APP_RESOLVER_RL;

SHOW GRANTS TO ROLE TRACE_LAB_APP_RESOLVER_RL;
