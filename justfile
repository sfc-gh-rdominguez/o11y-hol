set dotenv-load := true
set shell := ["bash", "-cu"]

# List recipes
default:
  @just --list

# Preflight: local tools, account + region, Cortex AI Gateway
doctor connection:
  @rc=0; for t in docker openssl jq snow curl uv; do command -v $t >/dev/null && echo "✓ $t" || { echo "✗ $t missing"; rc=1; }; done; exit $rc
  @docker compose version >/dev/null 2>&1 && echo "✓ docker compose" || { echo "✗ docker compose missing"; exit 1; }
  @snow sql -c {{connection}} -f data/checks/00_preflight.sql || { echo "✗ cannot reach Snowflake via '{{connection}}' (VPN? connection name?)"; exit 1; }

# One shot: every step end to end, verifying as it goes (safe to re-run)
up connection:
  bash scripts/up.sh {{connection}}

# Run any check file: just check <connection> 01_foundation [-D key=value]
[positional-arguments]
check connection name *args:
  snow sql -c "$1" -f "data/checks/$2.sql" "${@:3}"

# Lab role, database, schema, and the refresh warehouse
setup connection:
  snow sql -c {{connection}} -f data/migrations/001_init.sql

# Snapshot the account's gateway spec (first run only) and create the restore procedure
gateway-snapshot connection:
  snow sql -c {{connection}} -f data/migrations/002_gateway_snapshot.sql

# Service user + app role for gateway calls, under a network policy for this machine's IP
service-user connection:
  snow sql -c {{connection}} -f data/migrations/003_service_user.sql

# Mint the service user's PAT, restricted to TRACE_LAB_APP_RL, into keys/ (gitignored)
pat connection:
  mkdir -p keys
  -@snow sql -c {{connection}} --role ACCOUNTADMIN -q "ALTER USER TRACE_LAB_SVC REMOVE PROGRAMMATIC ACCESS TOKEN TRACE_LAB" >/dev/null 2>&1
  @umask 077; snow sql -c {{connection}} --role ACCOUNTADMIN --format json -q "ALTER USER TRACE_LAB_SVC ADD PROGRAMMATIC ACCESS TOKEN TRACE_LAB ROLE_RESTRICTION = 'TRACE_LAB_APP_RL' DAYS_TO_EXPIRY = 7 COMMENT = 'Agent Traces lab'" | jq -er '.[0].token_secret' > keys/trace_lab.pat
  @echo "✓ keys/trace_lab.pat (expires in 7 days; rerun to rotate)"

# Turn on client telemetry: the snapshot spec plus enable_client_telemetry
gateway-config connection:
  snow sql -c {{connection}} -f data/migrations/004_gateway_config.sql

# Put the account's gateway spec back as it was before the lab, hash-checked
gateway-restore connection:
  snow sql -c {{connection}} --role ACCOUNTADMIN -q "CALL REFUND_TRACE_LAB.ADMIN.RESTORE_GATEWAY_SPEC()"

# The gateway's base URL, as the account reports it
gateway-url connection:
  @snow sql -c {{connection}} --role ACCOUNTADMIN --format json -q "SHOW AI GATEWAYS" | jq -r '.[0].base_url'

# One client span and one model call through the gateway; prints the RUN_ID
spike connection:
  @GATEWAY_URL="$(just gateway-url {{connection}})" uv run --quiet scripts/spike.py

# Scenario tables and the ground-truth views (REQUEST_FACTS, RUN_TRUTH)
scenario connection:
  snow sql -c {{connection}} -f data/migrations/005_scenario.sql
  snow sql -c {{connection}} -f data/migrations/006_ground_truth.sql

# Seeded orders, payments, policy versions and 60 refund requests (same seed, same rows)
seed connection:
  uv run --quiet python -m lab.scenario | snow sql -c {{connection}} --stdin

# Python unit tests, on 3.11
test:
  uv run --python 3.11 pytest -q

# What the agents may read and write, as TRACE_LAB_SVC
agents connection:
  snow sql -c {{connection}} -f data/migrations/007_agent_grants.sql

# Run one request through a variant (or all three): just run-one <connection> swift REQ-008
run-one connection variant="all" +requests="REQ-008":
  @GATEWAY_URL="$(just gateway-url {{connection}})" uv run --quiet python -m lab.run --variant {{variant}} --request {{requests}}

# A traced batch for the match rates: three requests (duplicate, pending, partial) on every variant
telemetry connection:
  @just run-one {{connection}} all REQ-002 REQ-004 REQ-008

# Pause for the day: suspend the lab warehouses
stop connection:
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; ALTER WAREHOUSE TRACE_LAB_WH SUSPEND"

# Remove everything: restore the gateway spec, then every Snowflake object the lab created
[confirm("Restore the gateway spec, then drop REFUND_TRACE_LAB, TRACE_LAB_WH, TRACE_LAB_SVC, its network policy and the TRACE_LAB roles? [y/N]")]
teardown connection:
  snow sql -c {{connection}} -f data/teardown/teardown.sql

# Delete generated local files: the PAT (keeps .env)
[confirm("Delete keys/? [y/N]")]
clean-local:
  rm -rf keys
