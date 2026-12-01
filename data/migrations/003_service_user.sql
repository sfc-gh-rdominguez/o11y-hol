-- Phase 2: the identity the agents call the gateway as. A TYPE = SERVICE user
-- can only mint or use a PAT while a network policy covers it, so it gets its
-- own, allowing just this machine. The account-level policy is not touched.
USE ROLE ACCOUNTADMIN;

-- Sends inference only: no warehouse, no database
CREATE ROLE IF NOT EXISTS TRACE_LAB_APP_RL COMMENT = 'Lab agents: gateway inference and client telemetry';
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE TRACE_LAB_APP_RL;
GRANT USAGE ON AI GATEWAY SNOWFLAKE TO ROLE TRACE_LAB_APP_RL;
GRANT ROLE TRACE_LAB_APP_RL TO ROLE TRACE_LAB_RL;

-- The lab role reads every user's spans
GRANT MONITOR ON AI GATEWAY SNOWFLAKE TO ROLE TRACE_LAB_RL;

CREATE USER IF NOT EXISTS TRACE_LAB_SVC TYPE = SERVICE DEFAULT_ROLE = TRACE_LAB_APP_RL
  COMMENT = 'Lab agents call AI Gateway as this user';
GRANT ROLE TRACE_LAB_APP_RL TO USER TRACE_LAB_SVC;

-- This session's address, as one /32. A rule in use can't be replaced, so a
-- rerun updates it in place, picking up a new IP.
SET client_cidr = CURRENT_IP_ADDRESS() || '/32';
CREATE NETWORK RULE IF NOT EXISTS REFUND_TRACE_LAB.ADMIN.TRACE_LAB_SVC_CLIENTS
  TYPE = IPV4 MODE = INGRESS VALUE_LIST = ($client_cidr);
ALTER NETWORK RULE REFUND_TRACE_LAB.ADMIN.TRACE_LAB_SVC_CLIENTS SET VALUE_LIST = ($client_cidr);
CREATE NETWORK POLICY IF NOT EXISTS TRACE_LAB_SVC_POLICY
  ALLOWED_NETWORK_RULE_LIST = ('REFUND_TRACE_LAB.ADMIN.TRACE_LAB_SVC_CLIENTS');
ALTER USER TRACE_LAB_SVC SET NETWORK_POLICY = TRACE_LAB_SVC_POLICY;

SELECT $client_cidr AS allowed_client;
