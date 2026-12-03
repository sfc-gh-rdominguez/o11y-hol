set dotenv-load := true
# .env wins over the shell: a SNOWFLAKE_ACCOUNT from elsewhere must never point the lab at another account
set dotenv-override := true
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
  snow sql -c {{connection}} -f data/migrations/005_scenario.sql -f data/migrations/006_ground_truth.sql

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

# Key pair for Snowpipe Streaming as TRACE_LAB_SVC (keys/ is gitignored; the SDK takes no PAT)
keypair:
  mkdir -p keys
  openssl genrsa 2048 | openssl pkcs8 -topk8 -inform PEM -out keys/trace_lab_svc.p8 -nocrypt
  openssl rsa -in keys/trace_lab_svc.p8 -pubout -out keys/trace_lab_svc.pub
  chmod 600 keys/trace_lab_svc.p8

# Register the public key on TRACE_LAB_SVC
set-key connection:
  snow sql -c {{connection}} --role ACCOUNTADMIN -q "ALTER USER TRACE_LAB_SVC SET RSA_PUBLIC_KEY = '$(grep -v -- '-----' keys/trace_lab_svc.pub | tr -d '\n')'"

# SHA256 fingerprint of the local public key, to compare with DESC USER TRACE_LAB_SVC
fingerprint:
  @echo "SHA256:$(openssl rsa -pubin -in keys/trace_lab_svc.pub -outform DER 2>/dev/null | openssl dgst -sha256 -binary | openssl enc -base64)"

# Streaming tables (REFUND_EVENTS, SYNTHETIC_CALLS) and what TRACE_LAB_SVC may stream
streaming connection:
  snow sql -c {{connection}} -f data/migrations/008_streaming.sql

# The agent simulation, streamed: a sample of the seeded requests that covers every category, on
# every variant (10 x 3 by default; just simulate <connection> 60 runs all of them)
simulate connection requests="10" workers="10":
  @GATEWAY_URL="$(just gateway-url {{connection}})" uv run --quiet python -m lab.run --sample {{requests}} --workers {{workers}}

# Synthetic history at scale: just history <connection> [runs] [days]
history connection runs="5000000" days="90":
  snow sql -c {{connection}} -f data/migrations/009_history.sql -D runs={{runs}} -D days={{days}}

# The interactive warehouse, created suspended
iwh connection:
  snow sql -c {{connection}} -f data/migrations/010_iwh.sql

# Start the background producer (Docker): just producer-up [runs per second]. The default
# matches the history's rate (5M runs over 90 days), so today doesn't spike.
producer-up rate="0.65":
  PRODUCER_RATE={{rate}} docker compose up -d --build producer

# Follow the producer's output
producer-logs:
  docker compose logs -f producer

# Copy the lab's spans out of AGENT_TRACE_TABLE every minute (today, a dynamic table can't refresh from it)
span-sync connection:
  snow sql -c {{connection}} -f data/migrations/011_span_sync.sql

# Dynamic tables: GATEWAY_CALLS and RUN_OUTCOMES (incremental), then the rollups (full)
dts connection:
  snow sql -c {{connection}} -f data/migrations/012_dynamic_tables.sql -f data/migrations/013_rollups.sql

# The app's roles, granted to you: TRACE_LAB_APP_READER_RL (read the outcomes) and
# TRACE_LAB_APP_RESOLVER_RL (resolve cases through RESOLVE_CASE). The app has no identity of its
# own; it runs as whoever uses it. Run after `dts`: recreating a dynamic table drops its grants.
app-roles connection:
  snow sql -c {{connection}} -f data/migrations/014_app_roles.sql -f data/migrations/015_cases.sql -f data/migrations/016_issues.sql

# Hot-reloading app in Docker: next dev on http://localhost:3000 (Ctrl-C to stop). It signs in as
# you, through this Snow CLI connection (~/.snowflake mounted read-only), with the resolver role.
web-dev connection:
  SNOWFLAKE_CONNECTION={{connection}} docker compose --profile dev up web-dev

# Add a dependency to the app, inside the container (no Node on the host): just web-add <pkg> [-D]
web-add +pkgs:
  docker compose --profile dev run --rm --no-deps web-dev npm install {{pkgs}}

# The app's unit tests (Vitest), inside the container. Installs only when node_modules is
# empty: it's a volume shared with a running `just web-dev`, and npm ci would pull it from under it.
web-test:
  docker compose --profile dev run --rm --no-deps web-dev sh -c "test -d node_modules/.bin || npm ci --no-audit --no-fund >/dev/null; npm test"

# Deploy the app to Snowflake App Runtime as TRACE_LAB_RL (run after app-roles), wait until it
# runs, and print its URL. Re-run to redeploy: same role, same service, same URL.
app-deploy connection:
  scripts/app-deploy.sh {{connection}}

# The deployed app's URL
app-url connection:
  @snow sql -c {{connection}} --format json -q "USE ROLE TRACE_LAB_RL; SHOW APPLICATION SERVICES LIKE 'TRACE_LAB_APP' IN SCHEMA REFUND_TRACE_LAB.APP" | jq -r '.[-1][0].url | if . then "https://" + . else "not deployed: just app-deploy {{connection}}" end'

# The app as SAR will run it: npm ci, next build, the standalone server on http://localhost:8080,
# signed in as you through this connection
app-up connection:
  SNOWFLAKE_CONNECTION={{connection}} docker compose --profile app up -d --build app
  @echo "✓ http://localhost:8080"

# Pause for the day: stop the producer, the span sync and the dynamic tables, suspend both warehouses and the app
stop connection:
  -docker compose stop producer
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; USE SCHEMA REFUND_TRACE_LAB.OUTCOMES; ALTER TASK SYNC_TRACE_SPANS_TASK SUSPEND; ALTER DYNAMIC TABLE ROLLUP_BY_VARIANT SUSPEND; ALTER DYNAMIC TABLE ROLLUP_BY_VARIANT_SOURCE SUSPEND; ALTER DYNAMIC TABLE RUN_OUTCOMES SUSPEND; ALTER DYNAMIC TABLE GATEWAY_CALLS SUSPEND"
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; ALTER WAREHOUSE TRACE_LAB_WH SUSPEND"
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; ALTER WAREHOUSE TRACE_LAB_IWH SUSPEND"
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; ALTER APPLICATION SERVICE IF EXISTS REFUND_TRACE_LAB.APP.TRACE_LAB_APP SUSPEND"

# Pick up after `just stop`: the span sync, the dynamic tables, the app and the producer
resume connection:
  snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; USE SCHEMA REFUND_TRACE_LAB.OUTCOMES; ALTER DYNAMIC TABLE GATEWAY_CALLS RESUME; ALTER DYNAMIC TABLE RUN_OUTCOMES RESUME; ALTER DYNAMIC TABLE ROLLUP_BY_VARIANT RESUME; ALTER DYNAMIC TABLE ROLLUP_BY_VARIANT_SOURCE RESUME; ALTER TASK SYNC_TRACE_SPANS_TASK RESUME"
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; ALTER APPLICATION SERVICE IF EXISTS REFUND_TRACE_LAB.APP.TRACE_LAB_APP RESUME"
  just producer-up

# Remove everything: the producer, then the gateway spec restored, then every Snowflake object the lab created
[confirm("Stop the producer, restore the gateway spec, then drop the app, REFUND_TRACE_LAB, TRACE_LAB_WH, TRACE_LAB_IWH, TRACE_LAB_SVC, its network policy and the TRACE_LAB roles? [y/N]")]
teardown connection:
  -docker compose down --rmi local --remove-orphans
  snow sql -c {{connection}} -f data/teardown/teardown.sql

# Delete generated local files: the PAT and the key pair (keeps .env)
[confirm("Delete keys/? [y/N]")]
clean-local:
  rm -rf keys
