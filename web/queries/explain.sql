-- In-app explanation (section 9.2): Cortex reads one case's outcome row,
-- step events, ledger rows and spans, and offers hypotheses about why the claim
-- and the outcome disagree. Runs on TRACE_LAB_WH: it can exceed the interactive
-- warehouse's 5-second limit. Correlation is not causation, and the prompt says so.
-- Binds: run_id, run_id, run_id, run_id
WITH r AS (
  SELECT * FROM RUN_OUTCOMES WHERE RUN_ID = ?
),
events AS (
  SELECT LISTAGG(STEP || ' at ' || TO_VARCHAR(AT, 'HH24:MI:SS.FF3') || ': ' || TO_JSON(PAYLOAD), '\n')
           WITHIN GROUP (ORDER BY AT) AS TXT
  FROM REFUND_EVENTS WHERE RUN_ID = ?
),
ledger AS (
  -- The agent's postings only: a support-ops correction is not evidence about the agent
  SELECT COALESCE(LISTAGG('posted ' || AMOUNT_CENTS || ' cents', '\n'), 'no ledger rows') AS TXT
  FROM REFUND_LEDGER WHERE RUN_ID = ? AND ORIGIN <> 'correction'
),
spans AS (
  SELECT LISTAGG(SOURCE || ' | ' || COALESCE(SPAN_NAME, '') || ' | ' || DURATION_MS || ' ms'
                 || COALESCE(' | model ' || MODEL, '') || COALESCE(' | http ' || HTTP_STATUS, '')
                 || COALESCE(' | tokens ' || INPUT_TOKENS || '/' || OUTPUT_TOKENS, ''), '\n')
           WITHIN GROUP (ORDER BY START_TS) AS TXT
  FROM GATEWAY_CALLS WHERE CONVERSATION_ID = ?
    -- Within the run's 10 minutes, so the 45M-row table prunes by its START_TS clustering
    AND START_TS BETWEEN (SELECT DATEADD('minute', -10, AT) FROM r) AND (SELECT DATEADD('minute', 10, AT) FROM r)
),
prompt AS (
  SELECT
    'You are reviewing one run of a customer refund agent. The business outcome comes from the payment ledger and is '
    || 'authoritative; the trace shows what the agent did. Give at most three short hypotheses for why the agent''s '
    || 'claim and the outcome disagree, each tied to specific evidence below. Say plainly that these are hypotheses '
    || 'from correlation, not a proven cause. No preamble.\n\n'
    || 'Origin: ' || r.ORIGIN || IFF(r.ORIGIN = 'agent', '', ' (synthetic run)') || '\n'
    || 'Variant: ' || r.VARIANT || ' (model ' || COALESCE(r.MODEL, 'unknown') || ')\n'
    || 'Request: ' || r.REQUEST_ID || ', ' || r.REQUESTED_CENTS || ' cents requested; policy ' || r.POLICY_VERSION
    || '; payment ' || r.PAYMENT_STATUS || '; the rules expected: ' || r.EXPECTED_STATUS || '\n'
    || 'Agent claim to the customer: ' || r.CLAIM || '; refund tool returned: ' || COALESCE(r.TOOL_STATUS, 'not called') || '\n'
    || 'Ledger: ' || ledger.TXT || '\n'
    || 'Outcome: ' || r.OUTCOME || '\n\n'
    || 'Step events:\n' || COALESCE(events.TXT, 'none') || '\n\n'
    || 'Spans (source | name | duration | model | http | tokens in/out):\n' || COALESCE(spans.TXT, 'none')
    AS TXT
  FROM r, events, ledger, spans
)
SELECT TXT AS PROMPT, AI_COMPLETE('claude-sonnet-5-5', TXT) AS EXPLANATION
FROM prompt
