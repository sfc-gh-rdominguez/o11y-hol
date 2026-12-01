#!/usr/bin/env bash
# One-shot build: runs every lab step in order, verifying as it goes.
# Safe to re-run. Usage: just up <connection>
set -euo pipefail

C="${1:?usage: just up <connection>}"
cd "$(dirname "$0")/.."

step=""
trap 'echo; echo "✗ failed at: $step"' ERR

run() { step="$1"; shift; echo; echo "▶ $step"; "$@"; }

# Poll a command until it succeeds: wait_for <label> <timeout_s> <cmd...>
wait_for() {
  local label="$1" timeout="$2"; shift 2
  local start=$SECONDS
  until "$@" >/dev/null 2>&1; do
    (( SECONDS - start > timeout )) && { echo "✗ timed out after ${timeout}s waiting for $label"; return 1; }
    sleep 10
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

# Spans arrive within about a minute; wait for both sides of the spike
step="spike"; echo; echo "▶ $step"
run_id=$(just spike "$C")
wait_for "spike spans in AGENT_TRACE_TABLE (run $run_id)" 300 just check "$C" 02_gateway_span -D "run_id=$run_id"

run "test" just test
run "scenario" just scenario "$C"
run "seed" just seed "$C"
run "check ground truth" just check "$C" 03_ground_truth

run "agents" just agents "$C"
run "run-one" just run-one "$C" all REQ-008
step="agent runs"; wait_for "a run per variant, with gateway spans" 300 just check "$C" 04_agent_runs

# Local time, like REFUND_OUTCOMES.AT, so the check sees only this batch
since=$(date '+%Y-%m-%d %H:%M:%S')
run "telemetry" just telemetry "$C"
step="trace match"; wait_for "every source on the RUN_ID trace and conversation" 300 just check "$C" 05_trace_match -D "since=$since"
just check "$C" 05_trace_match -D "since=$since" | grep -E '^\| (SOURCE|gateway|langgraph|anthropic_sdk) '

trap - ERR
cat <<EOF

✓ Done. Gateway spans and client spans land in AGENT_TRACE_TABLE on $actual,
the seeded scenario's ground truth checks out (REQUEST_FACTS, RUN_TRUTH),
REQ-008 ran end to end on swift, assured and precise, and LangGraph, the
Anthropic SDK and the gateway all trace each run under its RUN_ID
(rates in OUTCOMES.TRACE_MATCH_RATES).
The gateway spec now has enable_client_telemetry; teardown restores the snapshot.
Pause:  just stop $C
Remove: just teardown $C
EOF
