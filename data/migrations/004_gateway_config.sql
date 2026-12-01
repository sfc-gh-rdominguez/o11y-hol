-- Phase 2: turn on client telemetry, so exported OTel spans land in
-- AGENT_TRACE_TABLE beside the gateway's own. FROM SPECIFICATION replaces the
-- whole spec: this is the snapshot (models '*', logging on) plus one line.
-- If your snapshot differs, merge it here first. Payload capture stays off.
USE ROLE ACCOUNTADMIN;
ALTER AI GATEWAY SNOWFLAKE FROM SPECIFICATION $$
schema_version: 1
models:
  - name: '*'
logging:
  enabled: true
  enable_client_telemetry: true
$$;
DESCRIBE AI GATEWAY SNOWFLAKE;
