-- Resolve up to 500 of an issue's open cases with one action and one note
-- template (RESOLVE_ISSUE, 016). Each case gets its own decision and correction.
-- On TRACE_LAB_WH; its OBJECT result needs the SDK's native format.
-- Binds: signature, action, note
CALL RESOLVE_ISSUE(?, ?, ?)
