#!/usr/bin/env bash
# One-shot build: runs every lab step in order, verifying as it goes.
# Safe to re-run. Usage: just up <connection>
set -euo pipefail

C="${1:?usage: just up <connection>}"
cd "$(dirname "$0")/.."

step=""
trap 'echo; echo "✗ failed at: $step"' ERR

run() { step="$1"; shift; echo; echo "▶ $step"; "$@"; }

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

trap - ERR
cat <<EOF

✓ Done. Foundation is in place on $actual.
Pause:  just stop $C
Remove: just teardown $C
EOF
