-- One case's business rows: each step event the agent streamed, what the
-- ledger posted for it, and any correction support ops posted since.
-- Binds: run_id, run_id
SELECT 'event' AS KIND, STEP AS NAME, AT, PAYLOAD, NULL AS AMOUNT_CENTS
FROM REFUND_EVENTS WHERE RUN_ID = ?
UNION ALL
SELECT IFF(ORIGIN = 'correction', 'correction', 'ledger'), IFF(ORIGIN = 'correction', 'corrected', 'posted'),
       POSTED_AT, NULL, AMOUNT_CENTS
FROM REFUND_LEDGER WHERE RUN_ID = ?
ORDER BY AT
