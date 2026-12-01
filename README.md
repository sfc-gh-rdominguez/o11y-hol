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
| 2 Gateway spike | `just gateway-snapshot <connection>`, `just service-user <connection>`, `just pat <connection>`, `just gateway-config <connection>`, `just spike <connection>` | `just check <connection> 02_gateway_span -D run_id=<RUN_ID>` |

`just gateway-config` changes the **account-wide** gateway spec: it adds `enable_client_telemetry: true`, so spans your
own code exports land beside the gateway's. `just gateway-snapshot` records the spec first, and `just gateway-restore`
(or `just teardown`) puts it back, checking the hash. Payload capture stays off.

The service user's network policy allows only the address you ran `just service-user` from. If your IP changes, rerun
it, then `just pat`.

## Status

- Cortex AI Gateway inference and observability: generally available (Nov 3, 2026).
- Snowflake App Runtime: generally available (Sep 1, 2026); serverless compute is in Public Preview.

## Remove everything

```bash
just teardown <connection>
```
