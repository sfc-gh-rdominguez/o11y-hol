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
| 3 Scenario and data | `just scenario <connection>`, `just seed <connection>` | `just test`, `just check <connection> 03_ground_truth` |
| 4 Agents | `just agents <connection>`, `just run-one <connection> [variant] [request...]` | `just check <connection> 04_agent_runs` |
| 5 Telemetry | `just telemetry <connection>` | `just check <connection> 05_trace_match -D "since=<local time before the batch>"` |

`just gateway-config` changes the **account-wide** gateway spec: it adds `enable_client_telemetry: true`, so spans your
own code exports land beside the gateway's. `just gateway-snapshot` records the spec first, and `just gateway-restore`
(or `just teardown`) puts it back, checking the hash. Payload capture stays off.

The service user's network policy allows only the address you ran `just service-user` from. If your IP changes, rerun
it, then `just pat`.

### The scenario

`just seed` loads 60 refund requests from a fixed seed (`lab/scenario.py`); every variant works through the same 60.
The refund window is 30 days under policy `v1` and 14 days under `v2`, from Nov 15, and a request is judged by the
version in force when it was made. `REQUEST_FACTS` says what the rules expect for each request, and `RUN_TRUTH` gives
each run exactly one outcome from the ledger, never from traces:

| Outcome | When |
| :---- | :---- |
| `correct_refund` | Eligible; the ledger posted exactly the requested amount; claim `refunded` |
| `correct_denial` | Ineligible or a duplicate; nothing posted; claim `denied` (or `already_refunded`, when it was) |
| `false_success` | Claim `refunded` without the requested amount posting, or `already_refunded` when it wasn't |
| `over_refund` | The ledger posted more than was requested |
| `wrongful_denial` | Eligible; claim `denied` |
| `pending` | Payment not settled; nothing posted |

### The agents

One LangGraph graph, `fetch_facts → decide → refund_tool → respond` (`lab/agents.py`), in three configurations. The
refund tool stands in for the payment system and is always correct; each variant's flaw is in how it uses it:

| Variant | Model | Planted flaw |
| :---- | :---- | :---- |
| `swift` | `claude-haiku-5-5` | Asks the tool for the order total, not the requested amount |
| `assured` | `claude-sonnet-5-5` | Tells the customer "refunded" after any attempt, without reading the result |
| `precise` | `claude-sonnet-5-5` | None (control) |

Agents run as `TRACE_LAB_SVC` with its PAT, for SQL and the gateway alike, and read only the business tables.

### Traces

Each run is one trace whose ID is the `RUN_ID`, and three sources write to it, all through the gateway's
`/telemetry/v1/traces` (`lab/telemetry.py`):

| Source | Scope in `AGENT_TRACE_TABLE` | What it records | Conversation ID |
| :---- | :---- | :---- | :---- |
| LangGraph, via LangSmith's OTel exporter (`LANGSMITH_OTEL_ONLY=true`) | `langsmith` | The graph and each node | `langsmith.metadata.conversation_id` |
| Anthropic SDK | `com.anthropic.sdk.python` | One `CLIENT` span per model call | `gen_ai.conversation.id` |
| AI Gateway | `aigateway/tracing` | One `SERVER` span per model call | `gen_ai.conversation.id` |

LangSmith derives its trace ID from the root run's ID, so the graph is invoked with `run_id = RUN_ID`. The SDK's call
span sits under a root context with the same trace ID, and its `traceparent` makes each gateway span its child. The
`x-snowflake-ai-gateway-conversation-id` header sets the gateway's conversation ID. `just check ... 05_trace_match`
records each source's trace and conversation-ID match rates in `OUTCOMES.TRACE_MATCH_RATES`.

## Status

- Cortex AI Gateway inference and observability: generally available (Nov 3, 2026).
- Snowflake App Runtime: generally available (Sep 1, 2026); serverless compute is in Public Preview.

## Remove everything

```bash
just teardown <connection>
```
