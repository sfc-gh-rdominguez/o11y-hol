# Agent Traces to Business Outcomes

A hands-on lab: build a LangGraph refund agent, send its traces into Snowflake through Cortex AI Gateway with
OpenTelemetry, join them to refund outcomes, and serve the analysis from an interactive warehouse.

> **Prerequisites.** An account in an AWS commercial region with Cortex AI Gateway (`SHOW AI GATEWAYS` returns one
> row), and `ACCOUNTADMIN`. The lab changes the account-wide gateway spec, then restores it at teardown.

## Run it

```bash
cp .env.example .env    # set SNOWFLAKE_ACCOUNT to ORGNAME-ACCOUNTNAME
just doctor <connection>
just up <connection>    # every step, verifying as it goes; safe to re-run
```

Or step by step: `just` lists every recipe.

| Step | Run this step | Check |
| :---- | :---- | :---- |
| 1 Foundation | `just setup <connection>` | `just check <connection> 01_foundation`, `just check <connection> 01_models` |

## Status

- Cortex AI Gateway inference and observability: generally available (Nov 3, 2026).
- Snowflake App Runtime: generally available (Sep 1, 2026); serverless compute is in Public Preview.

## Remove everything

```bash
just teardown <connection>
```
