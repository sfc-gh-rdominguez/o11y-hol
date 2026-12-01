set dotenv-load := true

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

# Run any check file: just check <connection> 01_foundation
check connection name:
  snow sql -c {{connection}} -f data/checks/{{name}}.sql

# Lab role, database, schema, and the refresh warehouse
setup connection:
  snow sql -c {{connection}} -f data/migrations/001_init.sql

# Pause for the day: suspend the lab warehouses
stop connection:
  -snow sql -c {{connection}} -q "USE ROLE TRACE_LAB_RL; ALTER WAREHOUSE TRACE_LAB_WH SUSPEND"

# Remove everything: every Snowflake object the lab created
[confirm("Drop REFUND_TRACE_LAB, TRACE_LAB_WH and TRACE_LAB_RL? [y/N]")]
teardown connection:
  snow sql -c {{connection}} -f data/teardown/teardown.sql
