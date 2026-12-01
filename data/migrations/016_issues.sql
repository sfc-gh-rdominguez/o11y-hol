-- Phase 9: issues. Cases with the same cause share a SIGNATURE (CASE_FACTS,
-- 015): the agent variant, the outcome, the fix, and the finding. The queue
-- shows issues first, so support ops works a handful of causes, not thousands
-- of copies.
--
-- DIAGNOSE_ISSUE asks Cortex once per issue, from the finding and the facts
-- of a few sample cases, for a structured diagnosis: the root cause, the
-- evidence it rests on, what to change in the agent, and a customer message
-- template. It's cached in ISSUE_DIAGNOSES, so every case in the issue gets
-- the same answer at once. The model never chooses the action: that's the
-- issue's FIX, worked out from the money.
--
-- RESOLVE_ISSUE applies one action to every open case of an issue up to the
-- moment it's called, in one transaction. Only the queue's cases: live runs
-- of the last 24 hours, never history. Same rules as RESOLVE_CASE: each case
-- gets its own decision, its own correction (owed - posted), its own filled-in
-- note, and the caller's name. Cases that arrive afterwards stay open: the
-- agent still has the bug until someone fixes it, and the queue says so.
-- just app-roles <connection>   (runs after 015)
USE ROLE TRACE_LAB_RL;
USE WAREHOUSE TRACE_LAB_WH;
USE SCHEMA REFUND_TRACE_LAB.OUTCOMES;

CREATE TABLE IF NOT EXISTS ISSUE_DIAGNOSES (
  SIGNATURE STRING NOT NULL,
  PROMPT_VERSION INT NOT NULL,
  DIAGNOSIS VARIANT NOT NULL,       -- root_cause, evidence[], agent_fix, customer_message, confidence
  MODEL STRING NOT NULL,
  PROMPT STRING NOT NULL,
  CREATED_BY STRING NOT NULL,
  CREATED_AT TIMESTAMP_NTZ NOT NULL
);

CREATE OR REPLACE PROCEDURE DIAGNOSE_ISSUE(P_SIGNATURE STRING, P_REGENERATE BOOLEAN)
RETURNS VARIANT
LANGUAGE SQL
COMMENT = 'Cortex diagnosis of one issue, cached in ISSUE_DIAGNOSES'
EXECUTE AS OWNER
AS
$$
DECLARE
  version INT DEFAULT 2;   -- bump when the prompt changes; older diagnoses stay, unused
  cached VARIANT;
  prompt STRING;
  result VARIANT;
BEGIN
  SELECT MAX(DIAGNOSIS) INTO :cached FROM ISSUE_DIAGNOSES
  WHERE SIGNATURE = :P_SIGNATURE AND PROMPT_VERSION = :version;
  IF (:cached IS NOT NULL AND NOT :P_REGENERATE) THEN
    RETURN :cached;
  END IF;

  -- The finding and the facts of three sample cases, real runs first, each
  -- with its step events (what the agent recorded at each step)
  WITH s AS (
    SELECT * FROM CASE_FACTS WHERE SIGNATURE = :P_SIGNATURE
    ORDER BY ORIGIN = 'agent' DESC, AT DESC LIMIT 3
  ),
  ev AS (
    SELECT e.RUN_ID, LISTAGG(e.STEP || ': ' || TO_JSON(e.PAYLOAD), '\n') WITHIN GROUP (ORDER BY e.AT) AS STEPS
    FROM REFUND_EVENTS e JOIN s ON s.RUN_ID = e.RUN_ID GROUP BY e.RUN_ID
  )
  SELECT
    'You are helping the team that owns a customer refund agent. Several runs of the agent made the same mistake. '
    || 'The ledger and the policy are authoritative; the agent''s own claim is not. Diagnose the cause from the evidence '
    || 'below. Cite only facts that appear in it. Do not invent policy.\n\n'
    || 'Refund policy: a refund is allowed only if the request is within the policy''s window (days since the order), '
    || 'the amount does not exceed the order total minus earlier refunds, and the payment has settled. A pending payment '
    || 'cannot be refunded yet; the customer must be told it is pending.\n\n'
    || 'Agent variant: ' || ANY_VALUE(s.VARIANT) || ' (model ' || COALESCE(ANY_VALUE(s.MODEL), 'unknown') || ')\n'
    || 'What the ledger shows went wrong (computed, authoritative): ' || ANY_VALUE(s.FINDING) || '\n'
    || 'The fix support ops will apply: ' || ANY_VALUE(s.FIX) || '\n\n'
    || 'Sample cases:\n'
    || LISTAGG('- order ' || s.ORDER_ID || ': asked $' || TO_VARCHAR(s.REQUESTED_CENTS / 100, 'FM9,999,990.00')
         || ', order total $' || TO_VARCHAR(s.TOTAL_CENTS / 100, 'FM9,999,990.00')
         || ', already refunded $' || TO_VARCHAR(s.PRIOR_REFUNDED_CENTS / 100, 'FM9,999,990.00')
         || ', ledger posted $' || TO_VARCHAR(s.LEDGER_POSTED_CENTS / 100, 'FM9,999,990.00')
         || ', payment ' || s.PAYMENT_STATUS || ', policy ' || s.POLICY_VERSION || ' (' || s.WINDOW_DAYS || '-day window)'
         || ', requested ' || s.AGE_DAYS || ' days after the order, refund tool returned '
         || COALESCE(s.TOOL_STATUS, 'not called') || ', customer was told "' || s.CLAIM || '".\n  Steps:\n  '
         || REPLACE(COALESCE(ev.STEPS, 'none'), '\n', '\n  '), '\n')
    || '\n\nReturn: root_cause, one sentence naming the specific agent behavior; evidence, 2 to 4 short facts from above; '
    || 'agent_fix, one concrete change to the agent (its prompt, its tool arguments, or how it reports results); '
    || 'customer_message, two or three sentences support ops can send the customer once the fix is applied, using only '
    || 'these placeholders for names and amounts: {order_id}; {requested}, what the customer asked for; {correction}, '
    || 'the amount the fix refunds or takes back (zero when only the message was wrong); {final}, what the customer is '
    || 'refunded in the end (zero while a payment is pending). Use no other names or numbers; '
    || 'confidence, high, medium or low.'
  INTO :prompt
  FROM s LEFT JOIN ev ON ev.RUN_ID = s.RUN_ID;

  IF (:prompt IS NULL) THEN
    RETURN OBJECT_CONSTRUCT('error', 'no such issue');
  END IF;

  result := AI_COMPLETE(
    model => 'claude-sonnet-5-5',
    prompt => :prompt,
    response_format => TYPE OBJECT(root_cause STRING, evidence ARRAY(STRING), agent_fix STRING,
                                   customer_message STRING, confidence STRING));

  DELETE FROM ISSUE_DIAGNOSES WHERE SIGNATURE = :P_SIGNATURE AND PROMPT_VERSION = :version;
  INSERT INTO ISSUE_DIAGNOSES (SIGNATURE, PROMPT_VERSION, DIAGNOSIS, MODEL, PROMPT, CREATED_BY, CREATED_AT)
    SELECT :P_SIGNATURE, :version, :result, 'claude-sonnet-5-5', :prompt, CURRENT_USER(), SYSDATE();
  RETURN :result;
END;
$$;

CREATE OR REPLACE PROCEDURE RESOLVE_ISSUE(P_SIGNATURE STRING, P_ACTION STRING, P_NOTE STRING)
RETURNS OBJECT
LANGUAGE SQL
COMMENT = 'Resolve every open case of one issue, up to now: a decision and a correction each'
EXECUTE AS OWNER
AS
$$
DECLARE
  fix STRING;
  batch TIMESTAMP_NTZ DEFAULT SYSDATE();
  decided_by STRING DEFAULT CURRENT_USER();
  resolved INT;
  cents INT;
  remaining INT;
BEGIN
  IF (TRIM(COALESCE(:P_NOTE, '')) = '') THEN
    RETURN OBJECT_CONSTRUCT('ok', FALSE, 'error', 'a note is required');
  END IF;
  -- The fix is part of the signature, so every case in an issue shares it
  SELECT MAX(FIX) INTO :fix FROM CASE_FACTS WHERE SIGNATURE = :P_SIGNATURE;
  IF (:fix IS NULL) THEN
    RETURN OBJECT_CONSTRUCT('ok', FALSE, 'error', 'no such issue');
  END IF;
  IF (:P_ACTION NOT IN (:fix, 'dismiss')) THEN
    RETURN OBJECT_CONSTRUCT('ok', FALSE, 'error', :P_ACTION || ' does not fit this issue (' || :fix || ')');
  END IF;

  BEGIN TRANSACTION;
  -- The decisions first: every open case up to now, from the queue's population
  -- only (live runs of the last 24 hours, never history). The note's
  -- placeholders are filled per case.
  INSERT INTO CASE_DECISIONS (RUN_ID, OUTCOME, ACTION, CORRECTION_CENTS, LEDGER_ID, NOTE, DECIDED_BY, DECIDED_AT)
    SELECT RUN_ID, OUTCOME, :P_ACTION,
           IFF(:P_ACTION IN ('refund', 'reverse'), OWED_CENTS - LEDGER_POSTED_CENTS, 0),
           IFF(:P_ACTION IN ('refund', 'reverse'), 'corr-' || RUN_ID, NULL),
           REPLACE(REPLACE(REPLACE(REPLACE(TRIM(:P_NOTE),
             '{order_id}', ORDER_ID),
             '{requested}', '$' || TO_VARCHAR(REQUESTED_CENTS / 100, 'FM9,999,990.00')),
             '{correction}', '$' || TO_VARCHAR(IFF(:P_ACTION IN ('refund', 'reverse'),
                                                   ABS(OWED_CENTS - LEDGER_POSTED_CENTS), 0) / 100, 'FM9,999,990.00')),
             '{final}', '$' || TO_VARCHAR(IFF(:P_ACTION IN ('refund', 'reverse'), OWED_CENTS, LEDGER_POSTED_CENTS) / 100,
                                         'FM9,999,990.00')),
           :decided_by, :batch
    FROM CASE_FACTS
    WHERE SIGNATURE = :P_SIGNATURE AND ACTION IS NULL
      AND ORIGIN IN ('agent', 'producer') AND AT >= DATEADD('hour', -24, :batch) AND AT <= :batch;
  -- Then exactly this batch's corrections
  INSERT INTO REFUND_LEDGER (LEDGER_ID, ORDER_ID, RUN_ID, AMOUNT_CENTS, POSTED_AT, ORIGIN)
    SELECT d.LEDGER_ID, f.ORDER_ID, d.RUN_ID, d.CORRECTION_CENTS, :batch, 'correction'
    FROM CASE_DECISIONS d JOIN CASE_FACTS f ON f.RUN_ID = d.RUN_ID
    WHERE d.DECIDED_AT = :batch AND d.DECIDED_BY = :decided_by AND d.LEDGER_ID IS NOT NULL;
  COMMIT;

  SELECT COUNT(*), COALESCE(SUM(CORRECTION_CENTS), 0) INTO :resolved, :cents
  FROM CASE_DECISIONS WHERE DECIDED_AT = :batch AND DECIDED_BY = :decided_by;
  -- What's open now: only cases that arrived after the call
  SELECT COUNT(*) INTO :remaining FROM CASE_FACTS
  WHERE SIGNATURE = :P_SIGNATURE AND ACTION IS NULL
    AND ORIGIN IN ('agent', 'producer') AND AT >= DATEADD('hour', -24, :batch);
  RETURN OBJECT_CONSTRUCT('ok', TRUE, 'action', :P_ACTION, 'resolved', :resolved, 'correction_cents', :cents,
                          'remaining', :remaining, 'decided_by', :decided_by);
END;
$$;

GRANT SELECT ON TABLE ISSUE_DIAGNOSES TO ROLE TRACE_LAB_APP_READER_RL;
-- A diagnosis writes only the cache, so anyone who can view cases can ask for one
GRANT USAGE ON PROCEDURE DIAGNOSE_ISSUE(STRING, BOOLEAN) TO ROLE TRACE_LAB_APP_READER_RL;
GRANT USAGE ON PROCEDURE RESOLVE_ISSUE(STRING, STRING, STRING) TO ROLE TRACE_LAB_APP_RESOLVER_RL;

SHOW GRANTS TO ROLE TRACE_LAB_APP_RESOLVER_RL;
