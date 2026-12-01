-- Phase 6: the interactive warehouse that serves the app (section 8).
-- Created suspended; it has a 1-hour minimum auto-suspend and bills while
-- running, so `just stop` suspends it. Phase 8 attaches the tables it serves.
USE ROLE ACCOUNTADMIN;
CREATE INTERACTIVE WAREHOUSE IF NOT EXISTS TRACE_LAB_IWH
  WAREHOUSE_SIZE = 'XSMALL'
  COMMENT = 'Serves the leaderboard and drill-downs';
-- CREATE makes it the session's warehouse, and an interactive warehouse can't
-- run scripting blocks; go back to the standard one
USE WAREHOUSE TRACE_LAB_WH;
-- Suspending a suspended warehouse is an error; on a rerun it already is
EXECUTE IMMEDIATE $$
BEGIN
  ALTER WAREHOUSE TRACE_LAB_IWH SUSPEND;
  RETURN 'TRACE_LAB_IWH suspended';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'TRACE_LAB_IWH already suspended';
END;
$$;
GRANT OWNERSHIP ON WAREHOUSE TRACE_LAB_IWH TO ROLE TRACE_LAB_RL COPY CURRENT GRANTS;

SHOW WAREHOUSES LIKE 'TRACE_LAB_IWH';
