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
| 5 Telemetry | `just telemetry <connection>` | `just check <connection> 05_trace_match -D "since=<UTC time before the batch>"` |
| 6 Business events | `just keypair`, `just set-key <connection>`, `just streaming <connection>`, `just history <connection>`, `just iwh <connection>`, `just producer-up`, `just simulate <connection>` | `just check <connection> 06_event_counts -D "since=<UTC time before simulate>" -D runs=180 -D history_runs=5000000` |
| 7 Dynamic tables | `just span-sync <connection>`, `just dts <connection>` | `just check <connection> 07_join_rate` |
| 9 App, local | `just app-roles <connection>`, `just web-dev <connection>` | `just check <connection> 09_cases`, `just web-test`; http://localhost:3000 |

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

### Data at scale

180 real runs are too few for an interactive warehouse to matter, so three origins write to the same tables, every
row tagged `ORIGIN`:

| `ORIGIN` | What | Volume | Traces |
| :---- | :---- | :---- | :---- |
| `agent` | The real LangGraph runs (`just simulate`: 60 requests × 3 variants) | ~180 | Real spans in `AGENT_TRACE_TABLE` |
| `history` | SQL backfill over the last 90 days (`just history`) | 5M runs, ~43M call rows | Synthetic, in `SYNTHETIC_CALLS` |
| `producer` | A background Snowpipe Streaming client in Docker (`just producer-up`, until `just stop`) | 0.65 runs/s by default, the history's own rate | Synthetic, in `SYNTHETIC_CALLS` |

Synthetic runs reuse the 60 requests, the same variants and flaws, and token and latency figures measured from real
gateway spans; `RUN_TRUTH` classifies every origin the same way, from the ledger. Nothing in `SYNTHETIC_CALLS` came
from the gateway. Agent runs and the producer stream through each table's default `<TABLE>-STREAMING` pipe, as
`TRACE_LAB_SVC` with a key pair (`just keypair`, `just set-key`); the streaming SDK doesn't take the PAT.

`TRACE_LAB_IWH` is an XSMALL interactive warehouse with a 1-hour minimum auto-suspend; it bills while running.

### Dynamic tables

```
AGENT_TRACE_TABLE ──task, every minute──> TRACE_SPANS ─┐
                                      SYNTHETIC_CALLS ─┴─> GATEWAY_CALLS ─┐            incremental
REFUND_OUTCOMES + REFUND_LEDGER + REQUEST_FACTS ─────────────────────────┴─> RUN_OUTCOMES   incremental
RUN_OUTCOMES ──> ROLLUP_BY_VARIANT, ROLLUP_BY_VARIANT_SOURCE                                   full
```

All at a 1-minute target lag. A dynamic table can't read `AGENT_TRACE_TABLE`, so `SYNC_TRACE_SPANS_TASK` copies the
lab's spans into `TRACE_SPANS` first; a real run's spans reach `RUN_OUTCOMES` in about three minutes. `RUN_OUTCOMES`
has one row per run: its claim, what the ledger shows, its section 4.3 outcome, and its trace (model calls, steps,
tokens, latency, an estimated cost from `PRICES`, and which sources saw it). The rollups are per time window (`1h`,
`24h`, `7d`, `90d`) and scope (`agent` runs alone, or `all`). Timestamps are UTC.

`just stop` stops the producer, suspends the task and the dynamic tables (each wakes `TRACE_LAB_WH` every minute),
and suspends both warehouses. `just resume` starts them again.

### The app

An internal tool for the team that owns the refund agent, built on Snowflake App Runtime (the SAR Next.js template,
in `web/`). Two screens, one per person:

- **Cases, for support ops.** The queue holds every run from the last 24 hours where what the customer was told and
  what the ledger shows disagree, grouped into **issues**. An issue is a set of cases with the same cause, so
  thousands of cases become a handful of issues. Real and synthetic runs aren't told apart on screen: issues and orders
  with real agent runs simply sort first, so the case you open has real gateway spans.
  - **An issue** gets a Cortex **diagnosis**, once and cached. It gives the root cause, the evidence it rests on,
    what to change in the agent, and a customer message with placeholders. Open the issue to page through its cases,
    or apply the recommendation to all of them in one step.
  - **A case** shows the facts side by side, the issue's diagnosis with that customer's message filled in, the run's
    calls and spans, and "Use the recommendation", which fills in the fix and the note.
- **Cost and cause, for the agent's owner.** Money at stake per day by failure type, how much support ops has closed,
  and the same runs by agent version and by OTel source.

Resolving writes to Snowflake through procedures only:
- `RESOLVE_CASE` resolves one case (`data/migrations/015_cases.sql`).
- `RESOLVE_ISSUE` resolves every open case of an issue, up to the moment it's called, in one transaction
  (`016_issues.sql`). The agent keeps making the mistake, so new cases arrive afterwards. The issue then shows who
  resolved it, when, and how many cases have come in since: resolving clears the cases, not the cause.

Both check that the case is open and the action fits, then:

- Works out what's owed under the policy: the requested amount when the rules say eligible, nothing otherwise.
- Posts the difference as a `REFUND_LEDGER` row with `ORIGIN = 'correction'`. A shortfall is a refund and an
  overpayment is a reversal. When nothing is owed (told "refunded" while the payment is pending), only the customer
  needs telling, and nothing is posted.
- Records the decision in `CASE_DECISIONS`, with who decided. In bulk, each case gets its own correction and its own
  filled-in note.

The diagnosis comes from `DIAGNOSE_ISSUE`, which calls `AI_COMPLETE` with structured output:
- **Its input is facts, not traces:** the computed finding from `CASE_FACTS` (for example, "Posted the order total
  ($220.50), not the amount asked ($91.00)"), a few sample cases' facts, their step events, and the policy.
- **Its answer is cached in `ISSUE_DIAGNOSES`,** so every case in an issue shows the same diagnosis.
- **It never chooses the action.** The fix is computed from the money; Cortex explains it and drafts the message.

The app never sends an amount. `RUN_OUTCOMES` ignores corrections, so the agent's record stays what the agent did.
Only `TRACE_LAB_APP_RESOLVER_RL` can call the procedure; without that role the app shows cases but no actions.

The app has no identity of its own. Every query runs as whoever is using it, so their grants decide what they can do
and `CASE_DECISIONS` records their name:

- **Locally**, that's you, through the Snow CLI connection you pass to `just web-dev`, using the resolver role.
- **Deployed**, it's the signed-in viewer, through SAR's caller's rights.

Reads run on `TRACE_LAB_IWH`. Resolving and diagnoses run on `TRACE_LAB_WH`: an interactive warehouse can't run
procedures, and a diagnosis can pass its 5-second limit. Every tile is one SQL file in `web/queries/`.

```bash
just app-roles <connection>       # once, after `dts`: grants you the reader and resolver roles
just check <connection> 09_cases  # one case through RESOLVE_CASE, then the smallest issue: diagnosis + RESOLVE_ISSUE
just web-dev <connection>         # next dev in Docker, hot reload, signed in as you: http://localhost:3000
just web-test                     # the app's unit tests (Vitest)
just app-up <connection>          # the standalone build, as SAR runs it: http://localhost:8080
```

Node and npm run only in Docker. Add a dependency with `just web-add <pkg>`, which updates `web/package-lock.json`.
The app containers mount `~/.snowflake` read-only. The app uses only the connection you name, never your default one,
and refuses it if its account isn't the `.env` account. Two limits on that connection:

- It needs a key pair or a PAT. Browser SSO can't open a browser from inside a container.
- Key paths in it must start with `~/`, because `/Users/...` paths don't exist inside the container.

Motion comes from
`web/components/lab/motion.ts`, `ui.tsx` and `Tour.tsx`, shared with the other labs.

## Status

- Cortex AI Gateway inference and observability: generally available (Nov 3, 2026).
- Snowflake App Runtime: generally available (Sep 1, 2026); serverless compute is in Public Preview.

## Remove everything

```bash
just teardown <connection>
```
