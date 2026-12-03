# Workshop guide

We'll build the lab in parts. Each part ends with a check that proves it
worked, then a pause. Don't start the next part until we do it together.

Replace `<c>` with your Snow CLI connection name. If a part fails, rerun it.
Every step is safe to repeat. If you fall behind, `just up <c>` builds
everything through Part 9.

## Part 0: Before we start

```bash
cp .env.example .env      # set SNOWFLAKE_ACCOUNT to ORGNAME-ACCOUNTNAME
just doctor <c>
```

`doctor` checks your local tools (docker, openssl, jq, snow, curl, uv) and
connects with your Snow CLI connection. It confirms the account matches `.env`
and that the account has Cortex AI Gateway. Nothing is created yet.

**The scenario.** A customer-refund agent built on LangGraph runs in three
versions on the same graph: `fetch_facts` → `decide` → `refund_tool` →
`respond`.

| Agent | Model | Its flaw |
|---|---|---|
| `swift` | `claude-haiku-5-5` | Asks the refund tool for the order total, not the amount the customer asked for |
| `assured` | `claude-sonnet-5-5` | Tells the customer "refunded" after any attempt, without checking the tool's result |
| `precise` | `claude-sonnet-5-5` | None: the control |

All three look healthy in their traces: fast calls, no errors, cheap tokens.
Only the refund ledger shows which one is right. The lab joins the two, so cost
and correctness land on the same row.

**What we'll build.** On your laptop:

- The agents call models through Cortex AI Gateway, which records every call as
  OpenTelemetry spans.
- Each graph step and ledger row streams into tables through Snowpipe Streaming.

In Snowflake:

- Dynamic tables join traces to outcomes every minute.
- An interactive warehouse serves the reads.
- `AI_COMPLETE` explains each issue.
- An app on Snowflake App Runtime lets people fix the mistakes, signed in as
  themselves.

> **Pause.** Everyone has a green `doctor`. Walk the three agents and the
> path from model call to business outcome: land it, join it, act on it.

## Part 1: Foundation

```bash
just setup <c>
just check <c> 01_foundation
just check <c> 01_models
```

`setup` creates everything the lab owns under one role:

- `TRACE_LAB_RL`, granted to you.
- The `REFUND_TRACE_LAB` database with its `OUTCOMES` schema.
- `TRACE_LAB_WH`, an XSMALL warehouse that suspends after 60 seconds idle. It
  runs the dynamic tables, tasks, procedures and `AI_COMPLETE`.

Keeping it all under one role is what makes teardown clean: drop the role's
objects, and nothing else in your account is touched. `01_models` confirms the
two models the agents need, `claude-haiku-5-5` and `claude-sonnet-5-5`, are
available in your region.

> **Pause.** One role, one database, one warehouse that bills only while it
> works. The models come from Cortex; nothing leaves the account to call them.

## Part 2: Traces through Cortex AI Gateway

```bash
just gateway-snapshot <c>
just service-user <c>
just pat <c>
just gateway-config <c>
just spike <c>            # prints a RUN_ID
just check <c> 02_gateway_span -D run_id=<RUN_ID>   # spans usually land within 20 seconds
```

Each command does one thing:

- **`gateway-snapshot`** saves your account's current gateway spec before we
  change it. The spec is account-wide, and changing it replaces it whole, so
  teardown restores exactly this snapshot and checks its hash.
- **`service-user`** creates `TRACE_LAB_SVC`, the identity the agents call as.
  It's a service user with its own network policy that allows just your
  machine. Your account-level network policy isn't touched.
- **`pat`** mints a programmatic access token for that user, restricted to
  `TRACE_LAB_APP_RL` and valid for 7 days.
- **`gateway-config`** turns on client telemetry. From then on, spans the
  agents export over OTLP land in `AGENT_TRACE_TABLE` beside the gateway's own.
  Prompt and response payloads aren't captured.
- **`spike`** makes one real model call and tags it with a run ID.

> **Pause.** The gateway does two jobs: it's the model endpoint, speaking the
> Anthropic Messages API, and it's an OTLP collector. One URL, one token, and
> every call is recorded. Look at the spike's rows in `AGENT_TRACE_TABLE`:
> model, tokens, status and latency, keyed by the run ID.

## Part 3: The scenario and its ground truth

```bash
just scenario <c>
just seed <c>
just check <c> 03_ground_truth
```

`seed` loads 60 synthetic refund requests, with the orders, payments and
earlier refunds behind them. Each request is built to land in one category:

- 26 eligible: 14 for the full order, 12 partial.
- 10 out of the refund window.
- 9 with a payment still pending.
- 8 already refunded.
- 7 on either side of a policy change. On November 15 the refund window
  shrinks from 30 days to 14, so the same order can be eligible on one day and
  not the next.

`REQUEST_FACTS` decides what the business rules say about each request at the
moment it was made, in SQL, from the business facts alone. It never reads a
trace. That makes it the answer key: every run is graded against it.

> **Pause.** The ground truth is the business data, not the agent's opinion
> of itself. `03_ground_truth` checks the SQL rules agree with every seeded
> category, so the grading is trustworthy before any agent runs.

## Part 4: The agents

```bash
just agents <c>
just keypair
just set-key <c>
just streaming <c>
just run-one <c> all REQ-008
just check <c> 04_agent_runs
```

`agents` grants `TRACE_LAB_SVC` the business tables, and never the answer key.
`streaming` creates the tables the agents stream into: `REFUND_EVENTS`, with
one row per graph step, and `SYNTHETIC_CALLS`.

Snowpipe Streaming authenticates with a key pair, not a PAT. That's why you run
`keypair` and `set-key`. `run-one` sends the same request, REQ-008, through all
three agents.

> **Pause.** One LangGraph graph, three configurations, and the refund tool
> is correct in all three. The flaws are in how each agent uses it. Every step
> streams straight into a table: each table has a default `<TABLE>-STREAMING`
> pipe, so there's no pipe to create, just a `GRANT INSERT`.

## Part 5: Three OTel sources, one trace

```bash
date -u '+%Y-%m-%d %H:%M:%S'   # note this as <since>
just telemetry <c>
just check <c> 05_trace_match -D "since=<since>"
```

`telemetry` runs three requests through every agent with tracing on in three
places:

- LangGraph, through LangSmith's OTel export: which nodes ran, in what order.
- The Anthropic SDK: client-side latency and retries.
- The gateway: server-side model, tokens and status.

All three carry the run ID as both the trace and the conversation ID. Trace
delivery is best effort, so `05_trace_match` reports a match rate per source
and passes at 90%.

> **Pause.** Three views of the same run, joinable on one ID. You'll see them
> side by side in the app's case timeline.

## Part 6: Data at scale

```bash
just history <c>          # 5M runs over 90 days
just iwh <c>
just producer-up
date -u '+%Y-%m-%d %H:%M:%S'   # note this as <since>
just simulate <c>         # 30 live runs across every request category
just check <c> 06_event_counts -D "since=<since>" -D runs=30 -D history_runs=5000000
```

A handful of real runs doesn't show what an agent costs over time, so this part
adds three kinds of synthetic data. Every row is labeled with where it came
from.

- **`history`** generates 5 million runs over the last 90 days, in SQL, with
  the same agents, flaws and payment system. It takes about a minute; run it
  first and wait for it before the rest of this part.
- **`producer-up`** starts a Docker container that streams new synthetic runs
  continuously at 0.65 runs per second, the history's own rate. It sends every
  table those runs touch through Snowpipe Streaming.
- **`simulate`** streams 30 more runs across every request category.

`iwh` creates `TRACE_LAB_IWH`, the interactive warehouse that will serve the
app's reads.

> **Pause.** An interactive warehouse is built for low-latency reads. It has a
> 5-second query limit, can't run procedures, and has a 1-hour minimum
> auto-suspend. So the app sends reads there, and everything else to
> `TRACE_LAB_WH`. It also can't be a default warehouse, so every app query
> names its warehouse.

## Part 7: Join traces to outcomes

```bash
just span-sync <c>
just dts <c>
just check <c> 07_join_rate   # the first refreshes take a minute or two
```

`span-sync` creates a task that copies the lab's spans out of
`AGENT_TRACE_TABLE` into `TRACE_SPANS` every minute. Today, a dynamic table can't
refresh directly from `AGENT_TRACE_TABLE`. Spans can arrive late, so each run re-reads the
last 15 minutes and merges on trace and span ID.

`dts` builds four dynamic tables, each with a one-minute target lag:

- **Incremental:** `GATEWAY_CALLS` (one row per call-level span, across about
  45 million rows) and `RUN_OUTCOMES` (each run joined to its ledger rows and
  graded against the ground truth).
- **Full:** `ROLLUP_BY_VARIANT` and `ROLLUP_BY_VARIANT_SOURCE`. Percentiles
  can't refresh incrementally, so these refresh in full, from `RUN_OUTCOMES`
  only, never the call rows.

`07_join_rate` checks that every dynamic table refreshes inside its lag.

> **Pause.** No orchestrator: you declare the result and the lag, and Snowflake
> keeps it fresh. Incremental refresh is what makes a one-minute lag affordable
> at this scale. The leaderboard now puts what each agent claimed next to what
> the ledger shows.

## Part 8: Cases, diagnosis and writeback

```bash
just app-roles <c>
just check <c> 09_cases
```

`app-roles` creates the two roles people use the app with, and grants both to
you:

- `TRACE_LAB_APP_READER_RL` reads what the screens show.
- `TRACE_LAB_APP_RESOLVER_RL` can also resolve cases.

It runs after `dts` because recreating a dynamic table drops its grants. It
also builds the case logic:

- **`CASE_FACTS`** lists every run where the agent's claim and the ledger
  disagree: false success, over-refund or wrongful denial. Each case has the
  one fix the money allows, computed from what's owed minus what was posted:
  refund, reverse or notify. Dismiss is always allowed. Cases with the same
  agent, outcome, fix and finding share an issue signature.
- **`DIAGNOSE_ISSUE`** asks `AI_COMPLETE` for a structured root cause,
  evidence, a fix for the agent and a message for the customer. It works from
  the issue's finding and three sample cases. Results are cached by signature
  and prompt version.
- **`RESOLVE_CASE`** and **`RESOLVE_ISSUE`** are the only way to write. They
  check the case is open and the action fits, compute the amount themselves,
  and record a decision and a correction row marked `ORIGIN = 'correction'`.

`09_cases` resolves one case and one issue through those procedures, the same
path the app takes, and checks that a second attempt is refused.

> **Pause.** The model explains; it never decides the money. The fix is SQL,
> and so is the writeback. Every decision records `CURRENT_USER()`, and
> `RUN_OUTCOMES` ignores corrections, so the agent's own record stays what the
> agent did.

## Part 9: Deploy the app to Snowflake App Runtime

```bash
just app-deploy <c>           # about 3.5 minutes: upload, remote build, deploy
just check <c> 10_app
just app-url <c>              # the URL again, any time
```

`app-deploy` puts the app in the lab's own schema, `REFUND_TRACE_LAB.APP`, so
it doesn't depend on any account-level App Runtime setup. It runs as
`TRACE_LAB_RL`. That role owns the app for good, and only the owner can
redeploy, so rerun the same command after any change: same service, same URL.
Before the deploy, it gives `TRACE_LAB_RL` the caller grants the app needs
(`017_app_deploy.sql`).

Open the URL and sign in with your Snowflake account. There's no separate app
login. The app runs with caller's rights, so every query runs as you, with
your roles, and every resolve is recorded under your name. The lab roles reach
the app as secondary roles. If `app-deploy` warns that yours are off, run the
`ALTER USER` it prints.

> **Pause.** Walk the app in this order:
>
> 1. **Cases tab: the issue queue.** A short list of issues, most money at
>    stake first, not thousands of rows. Each row already carries its fix.
> 2. **Open the top issue (swift over-refunding).** The diagnosis panel shows
>    `AI_COMPLETE`'s root cause and evidence, a fix for the agent and a drafted
>    customer message. *Ask again* regenerates it.
> 3. **Open one case.** The span timeline shows LangGraph, SDK and gateway
>    spans side by side, with the business rows from that run.
> 4. **Resolve the case.** Confirm writes the correction to the ledger,
>    recorded as you.
> 5. **Cost and cause tab.** Money at stake per day, and the leaderboard:
>    `swift` is the cheapest per call and the least often right.

### Optional: run it locally

You don't need this for the workshop. It's here in case the deployed app isn't
reachable, or you want to change the code. Both run in Docker and sign in as
you through your Snow CLI connection.

```bash
just web-dev <c>          # hot-reloading dev server on http://localhost:3000
just app-up <c>           # the production build SAR runs, on http://localhost:8080
```

## Wrap up

```bash
just stop <c>             # pause: producer, task, dynamic tables, both warehouses, the app
just resume <c>           # pick up after stop
just teardown <c>         # remove everything (asks first)
just clean-local          # delete keys/ (the PAT and key pair); keeps .env
```

`teardown` stops the producer, then restores your gateway spec from the Part 2
snapshot. Only then does it drop the app, `REFUND_TRACE_LAB`, both warehouses,
`TRACE_LAB_SVC` and its network policy, and the `TRACE_LAB` roles. If the
restore doesn't match the snapshot, it stops before dropping anything.
