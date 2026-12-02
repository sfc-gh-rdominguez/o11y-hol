-- Phase 10: where the app deploys, and what it may do as the person using it.
-- The app lands in the lab's own schema, REFUND_TRACE_LAB.APP, owned by
-- TRACE_LAB_RL, so it needs no App Runtime admin setup on the account and
-- teardown removes it with the database. The role that first deploys an app
-- owns it for good, and only the owner can redeploy, so every deploy runs as
-- TRACE_LAB_RL (just app-deploy).
--
-- The app runs with caller's rights: each query runs as whoever signed in.
-- A caller's session may use only the privileges the owning role holds caller
-- grants for, even when the user has more. INHERITED grants cover objects
-- created later, so rebuilding the dynamic tables (just dts) keeps the app
-- working. Safe to rerun.
-- just app-deploy <connection>   (runs this first)
USE ROLE TRACE_LAB_RL;
CREATE SCHEMA IF NOT EXISTS REFUND_TRACE_LAB.APP COMMENT = 'The lab app: application service, artifact repository, code stage, build job';

USE ROLE ACCOUNTADMIN;
-- An app outside a personal database needs this to start. Newer accounts give
-- it to PUBLIC; older ones may not, so the lab role gets it directly
GRANT BIND SERVICE ENDPOINT ON ACCOUNT TO ROLE TRACE_LAB_RL;

-- What a caller's session may touch: the lab's data and procedures, and both
-- warehouses (the app names one per query). MONITOR and OPERATE let the SDK
-- look up and cancel a caller's long-running query
GRANT CALLER USAGE ON DATABASE REFUND_TRACE_LAB TO ROLE TRACE_LAB_RL;
GRANT CALLER USAGE ON SCHEMA REFUND_TRACE_LAB.OUTCOMES TO ROLE TRACE_LAB_RL;
GRANT INHERITED CALLER SELECT ON ALL TABLES IN SCHEMA REFUND_TRACE_LAB.OUTCOMES TO ROLE TRACE_LAB_RL;
GRANT INHERITED CALLER SELECT ON ALL DYNAMIC TABLES IN SCHEMA REFUND_TRACE_LAB.OUTCOMES TO ROLE TRACE_LAB_RL;
GRANT INHERITED CALLER SELECT ON ALL VIEWS IN SCHEMA REFUND_TRACE_LAB.OUTCOMES TO ROLE TRACE_LAB_RL;
GRANT INHERITED CALLER USAGE ON ALL PROCEDURES IN SCHEMA REFUND_TRACE_LAB.OUTCOMES TO ROLE TRACE_LAB_RL;
GRANT CALLER USAGE, MONITOR, OPERATE ON WAREHOUSE TRACE_LAB_IWH TO ROLE TRACE_LAB_RL;
GRANT CALLER USAGE, MONITOR, OPERATE ON WAREHOUSE TRACE_LAB_WH TO ROLE TRACE_LAB_RL;

SHOW CALLER GRANTS TO ROLE TRACE_LAB_RL;
