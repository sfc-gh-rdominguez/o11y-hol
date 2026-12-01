-- Remove every lab object. Later phases add the interactive warehouse, the PAT
-- user and its network policy here; the gateway spec is restored by
-- `just gateway-restore`.
USE ROLE ACCOUNTADMIN;
DROP DATABASE IF EXISTS REFUND_TRACE_LAB;
DROP WAREHOUSE IF EXISTS TRACE_LAB_WH;
DROP ROLE IF EXISTS TRACE_LAB_RL;
