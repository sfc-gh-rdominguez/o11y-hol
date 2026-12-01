-- Ask Cortex for an issue's diagnosis, or return the cached one. DIAGNOSE_ISSUE
-- (016) builds the prompt from the finding and sample cases, calls AI_COMPLETE
-- with a structured response format, and caches the result. On TRACE_LAB_WH;
-- its VARIANT result needs the SDK's native format.
-- Binds: signature, regenerate ('true' | 'false')
CALL DIAGNOSE_ISSUE(?, ?::BOOLEAN)
