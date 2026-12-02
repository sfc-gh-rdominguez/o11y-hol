#!/usr/bin/env bash
# Deploy the app to Snowflake App Runtime, as TRACE_LAB_RL, then wait until it
# runs and print its URL. Safe to re-run: the same role redeploys the same
# service, at the same URL. Usage: just app-deploy <connection>
set -euo pipefail

C="${1:?usage: just app-deploy <connection>}"
cd "$(dirname "$0")/.."

APP=REFUND_TRACE_LAB.APP.TRACE_LAB_APP
sf() { snow sql -c "$C" --format json -q "$1"; }

# The app shows what the dynamic tables and app roles provide; without them it deploys but shows nothing
roles=$(sf "SHOW ROLES LIKE 'TRACE_LAB_APP_RESOLVER_RL'" | jq length)
[[ "$roles" == "1" ]] || { echo "✗ no TRACE_LAB_APP_RESOLVER_RL: run just dts $C, then just app-roles $C"; exit 1; }

echo "▶ app schema, endpoint privilege and caller grants (017)"
snow sql -c "$C" -f data/migrations/017_app_deploy.sql >/dev/null
echo "✓ REFUND_TRACE_LAB.APP, caller grants on TRACE_LAB_RL"

# The deploying role owns the app for good, so always the lab role, as the primary role
echo; echo "▶ snow app deploy (upload, remote build, deploy: a few minutes)"
(cd web && snow app deploy -c "$C" --role TRACE_LAB_RL --no-interactive)

# Who may open it: the reader role, and the resolver role through it
sf "USE ROLE TRACE_LAB_RL; GRANT USAGE ON APPLICATION SERVICE $APP TO ROLE TRACE_LAB_APP_READER_RL" >/dev/null
echo "✓ TRACE_LAB_APP_READER_RL can open the app"

echo; echo "▶ waiting for the app to run"
start=$SECONDS; status=""; url=""
while (( SECONDS - start < 300 )); do
  row=$(sf "USE ROLE TRACE_LAB_RL; DESCRIBE APPLICATION SERVICE $APP" | jq -c 'if type == "array" then (.[-1] | if type == "array" then .[0] else . end) else . end')
  status=$(jq -r '.status // empty' <<<"$row"); url=$(jq -r '.url // empty' <<<"$row")
  [[ "$status" == "RUNNING" && -n "$url" ]] && break
  sleep 15
done
if [[ "$status" != "RUNNING" ]]; then
  echo "✗ $APP is ${status:-unknown} after 5 minutes. Its logs:"
  echo "  snow sql -c $C -q \"USE ROLE TRACE_LAB_RL; SELECT SYSTEM\$GET_APPLICATION_SERVICE_LOGS('$APP')\""
  exit 1
fi

# The app's roles reach a caller's session as secondary roles; a user who turned them off sees nothing
user=$(sf "SELECT CURRENT_USER() AS U" | jq -r '.[0].U')
secondary=$(sf "DESCRIBE USER \"$user\"" | jq -r '.[] | select(.property == "DEFAULT_SECONDARY_ROLES") | .value' || true)
if [[ -n "$secondary" && "$secondary" != *ALL* ]]; then
  echo "! $user's DEFAULT_SECONDARY_ROLES is $secondary: the app won't see the lab roles. To fix:"
  echo "  ALTER USER $user SET DEFAULT_SECONDARY_ROLES = ('ALL');"
fi

cat <<EOF

✓ $APP is running: https://$url
Sign in with your Snowflake account ($user). The app runs as you: your
roles decide what you see, and every resolve is recorded under your name.
Redeploy after a change: just app-deploy $C
EOF
