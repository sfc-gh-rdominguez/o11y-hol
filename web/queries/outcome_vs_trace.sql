-- Outcome versus trace (screen 2): does anything in the trace tell a correct
-- run from a wrong one? Steps, tokens, latency and model, per outcome.
-- Binds: minutes, scope (agent | all)
SELECT VARIANT, OUTCOME, ANY_VALUE(MODEL) AS MODEL, COUNT(*) AS RUNS,
       AVG(STEPS) AS AVG_STEPS, AVG(MODEL_CALLS) AS AVG_MODEL_CALLS,
       AVG(INPUT_TOKENS + OUTPUT_TOKENS) AS AVG_TOKENS,
       MEDIAN(RUN_MS) AS P50_RUN_MS, AVG(COST_USD) AS AVG_COST_USD,
       COUNT_IF(SELF_REPORTED_SUCCESS) / COUNT(*) AS SELF_REPORTED_SUCCESS_RATE
FROM RUN_OUTCOMES
WHERE AT >= DATEADD('minute', -?, SYSDATE())
  AND (ORIGIN = 'agent' OR ? = 'all')
GROUP BY VARIANT, OUTCOME
ORDER BY VARIANT, RUNS DESC
