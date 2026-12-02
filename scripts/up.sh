#!/usr/bin/env bash
# One-shot build: runs every lab step in order, verifying as it goes.
# Safe to re-run. Usage: just up <connection>
set -euo pipefail

C="${1:?usage: just up <connection>}"
cd "$(dirname "$0")/.."

step=""
history_pid=""
trap 'echo; echo "✗ failed at: $step"; [[ -n "$history_pid" ]] && kill "$history_pid" 2>/dev/null' ERR

run() { step="$1"; shift; echo; echo "▶ $step"; "$@"; }

# Poll a command until it succeeds: wait_for <label> <timeout_s> <cmd...>
wait_for() {
  local label="$1" timeout="$2"; shift 2
  local start=$SECONDS
  until "$@" >/dev/null 2>&1; do
    (( SECONDS - start > timeout )) && { echo "✗ timed out after ${timeout}s waiting for $label"; return 1; }
    sleep 3
  done
  echo "✓ $label"
}

sf() { snow sql -c "$C" --format json -q "$1"; }

step=".env"
[[ -f .env ]] || { echo "✗ no .env: cp .env.example .env and fill it in"; exit 1; }
set -a; source .env; set +a
[[ -z "${SNOWFLAKE_ACCOUNT:-}" || "$SNOWFLAKE_ACCOUNT" == "MYORG-MYACCOUNT" ]] && { echo "✗ set SNOWFLAKE_ACCOUNT in .env"; exit 1; }

run "doctor" just doctor "$C"

# Every later step assumes the account in .env; stop before touching the wrong one
step="account"
actual=$(sf "SELECT CURRENT_ORGANIZATION_NAME() || '-' || CURRENT_ACCOUNT_NAME() AS A" | jq -r '.[0].A')
upper() { tr '[:lower:]' '[:upper:]' <<<"$1"; }
if [[ "$(upper "$SNOWFLAKE_ACCOUNT")" != "$(upper "$actual")" ]]; then
  echo "✗ .env SNOWFLAKE_ACCOUNT=$SNOWFLAKE_ACCOUNT, but connection '$C' is $actual"; exit 1
fi
echo "✓ SNOWFLAKE_ACCOUNT matches $actual"

run "setup" just setup "$C"
run "check foundation" just check "$C" 01_foundation
run "check models" just check "$C" 01_models

run "gateway-snapshot" just gateway-snapshot "$C"
run "service-user" just service-user "$C"
step="pat"
# Teardown drops the user, which revokes its token, so a local file alone proves nothing
live_pat=$(snow sql -c "$C" --role ACCOUNTADMIN --format json -q "SHOW USER PROGRAMMATIC ACCESS TOKENS FOR USER TRACE_LAB_SVC" \
  | jq -r '[.[] | select(.name == "TRACE_LAB" and .status == "ACTIVE")] | length')
if [[ -s keys/trace_lab.pat && "$live_pat" == "1" ]]; then echo "· keys/trace_lab.pat is TRACE_LAB_SVC's active token, keeping it (just pat $C rotates)"; else run "pat" just pat "$C"; fi
run "gateway-config" just gateway-config "$C"

# Spans arrive within about a minute: build the scenario meanwhile, then wait for both sides of the spike
step="spike"; echo; echo "▶ $step"
run_id=$(just spike "$C")
echo "· run $run_id sent; its spans land while the scenario builds"

run "test" just test
run "scenario" just scenario "$C"
run "seed" just seed "$C"
run "check ground truth" just check "$C" 03_ground_truth
run "agents" just agents "$C"

step="spike spans"; wait_for "spike spans in AGENT_TRACE_TABLE (run $run_id)" 300 just check "$C" 02_gateway_span -D "run_id=$run_id"

# Runs stream their outcomes and events, which takes a key pair (the SDK takes no PAT)
step="keypair"
if [[ -f keys/trace_lab_svc.p8 ]]; then echo "· keys/trace_lab_svc.p8 exists, keeping it"; else run "keypair" just keypair; fi
run "set-key" just set-key "$C"
step="fingerprint"
local_fp=$(just fingerprint)
remote_fp=$(sf "DESC USER TRACE_LAB_SVC" | jq -r '.[] | select(.property == "RSA_PUBLIC_KEY_FP") | .value')
[[ "$local_fp" == "$remote_fp" ]] || { echo "✗ TRACE_LAB_SVC key ($remote_fp) doesn't match keys/trace_lab_svc.pub ($local_fp)"; exit 1; }
echo "✓ TRACE_LAB_SVC has the local public key"
run "streaming" just streaming "$C"

# Data at scale (PRD 6.1). History is static and needs only the streaming tables, so it builds in the
# background while the agent runs and their spans land; regenerate only if it isn't all there
history_runs=5000000
step="history"
have=$(sf "SELECT COUNT(*) AS N FROM REFUND_TRACE_LAB.OUTCOMES.REFUND_OUTCOMES WHERE ORIGIN = 'history'" | jq -r '.[0].N')
if [[ "$have" == "$history_runs" ]]; then echo; echo "· $have history runs already loaded, keeping them"
else echo; echo "▶ history (background, logs/history.log)"; mkdir -p logs
  just history "$C" "$history_runs" 90 >logs/history.log 2>&1 & history_pid=$!; fi

run "run-one" just run-one "$C" all REQ-008
step="agent runs"; wait_for "a run per variant, with gateway spans" 300 just check "$C" 04_agent_runs

# UTC, like every lab timestamp, so the check sees only this batch
since=$(date -u '+%Y-%m-%d %H:%M:%S')
run "telemetry" just telemetry "$C"
step="trace match"; wait_for "every source on the RUN_ID trace and conversation" 300 just check "$C" 05_trace_match -D "since=$since"
just check "$C" 05_trace_match -D "since=$since" | grep -E '^\| (SOURCE|gateway|langgraph|anthropic_sdk) '

step="history"
if [[ -n "$history_pid" ]]; then
  wait "$history_pid" || { tail -20 logs/history.log; false; }
  echo "✓ $history_runs history runs"
fi
run "iwh" just iwh "$C"
run "producer-up" just producer-up
since=$(date -u '+%Y-%m-%d %H:%M:%S')
run "simulate" just simulate "$C"
sim_runs=30   # just simulate's default: 10 requests on 3 variants
step="event counts"; wait_for "$sim_runs agent runs streamed, the producer flowing, history at scale" 300 \
  just check "$C" 06_event_counts -D "since=$since" -D runs=$sim_runs -D "history_runs=$history_runs"

run "span-sync" just span-sync "$C"
run "dts" just dts "$C"
# The first scheduled refreshes, and the simulation's spans through the sync
step="join rate"; wait_for "traces joined, every dynamic table refreshing inside its lag" 420 just check "$C" 07_join_rate
just check "$C" 07_join_rate | grep -E '^\| (VARIANT|\(all\)|NAME|GATEWAY_CALLS|RUN_OUTCOMES|ROLLUP_)'

# The app's roles, granted to you, after the dynamic tables: recreating them drops their grants
run "app-roles" just app-roles "$C"
# 09_cases resolves one open producer case owed a refund; right after the first refresh there may be none yet
open_case() { [[ "$(sf "USE ROLE TRACE_LAB_RL; SELECT COUNT(*) AS N FROM REFUND_TRACE_LAB.OUTCOMES.RUN_OUTCOMES o LEFT JOIN REFUND_TRACE_LAB.OUTCOMES.CASE_DECISIONS d ON d.RUN_ID = o.RUN_ID WHERE o.ORIGIN = 'producer' AND o.OUTCOME IN ('false_success', 'wrongful_denial') AND o.EXPECTED_STATUS = 'eligible' AND o.LEDGER_POSTED_CENTS < o.REQUESTED_CENTS AND o.AT >= DATEADD('hour', -24, SYSDATE()) AND d.RUN_ID IS NULL" | jq -r '.[-1][0].N')" -gt 0 ]]; }
step="open case"; wait_for "an open producer case to resolve" 300 open_case
step="cases"; just check "$C" 09_cases | grep -E '^\| (CHECK_|✓)'

# The app on Snowflake App Runtime, owned by TRACE_LAB_RL; a rerun redeploys it in place
run "app-deploy" just app-deploy "$C"
step="app"; just check "$C" 10_app | grep -E '^\| (URL|CHECK_|✓)'
app_url=$(just app-url "$C")

trap - ERR
cat <<EOF

✓ Done. Gateway spans and client spans land in AGENT_TRACE_TABLE on $actual,
the seeded scenario's ground truth checks out (REQUEST_FACTS, RUN_TRUTH),
REQ-008 ran end to end on swift, assured and precise, LangGraph, the
Anthropic SDK and the gateway all trace each run under its RUN_ID
(rates in OUTCOMES.TRACE_MATCH_RATES), a $sim_runs-run simulation streamed
through Snowpipe Streaming beside $history_runs history runs and the producer,
and the dynamic tables join traces to outcomes at a 1-minute lag. You hold the
app's reader and resolver roles; the app runs as you, and RESOLVE_CASE records
who decided (09_cases resolved one). The app is deployed to Snowflake App
Runtime: $app_url (sign in with your Snowflake account).
Running: the producer, the span sync task, and four dynamic tables, all on
TRACE_LAB_WH. TRACE_LAB_IWH is created (suspended).
The gateway spec now has enable_client_telemetry; teardown restores the snapshot.
Pause:  just stop $C     (producer, task, dynamic tables, both warehouses, the app)
Resume: just resume $C
Remove: just teardown $C
EOF
