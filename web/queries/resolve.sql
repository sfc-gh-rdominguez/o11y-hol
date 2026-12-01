-- Resolve one case. RESOLVE_CASE (015) checks the case is open and the action
-- fits, computes the correction, and records who decided. Runs on TRACE_LAB_WH:
-- an interactive warehouse can't run procedures. Its OBJECT result needs the
-- SDK's native format.
-- Binds: run_id, action, note
CALL RESOLVE_CASE(?, ?, ?)
