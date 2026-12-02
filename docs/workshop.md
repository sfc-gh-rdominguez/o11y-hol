# Workshop guide

We'll build the lab in parts. Each part ends with a check that proves it
worked, then a pause. Don't start the next part until we do it together.

Replace `<c>` with your Snow CLI connection name. If a part fails, rerun it.
Every step is safe to repeat. If you fall behind, `just up <c>` builds
everything up to the end of Part 8.

## Part 0: Before we start

```bash
cp .env.example .env      # set SNOWFLAKE_ACCOUNT to ORGNAME-ACCOUNTNAME
just doctor <c>
```

> **Pause.** Everyone has a green `doctor`.
> TODO: the scenario and the architecture diagram.

## Part 1: Foundation

```bash
just setup <c>
just check <c> 01_foundation
just check <c> 01_models
```

> **Pause.** TODO: the lab role, database and refresh warehouse, and which
> models the gateway serves.

## Part 2: Traces through Cortex AI Gateway

```bash
just gateway-snapshot <c>
just service-user <c>
just pat <c>
just gateway-config <c>
just spike <c>            # prints a RUN_ID
just check <c> 02_gateway_span -D run_id=<RUN_ID>   # spans land within about a minute
```

> **Pause.** TODO: the gateway as model endpoint and OTLP collector, the
> role-restricted PAT, and a first look at `AGENT_TRACE_TABLE`.

## Part 3: The scenario and its ground truth

```bash
just scenario <c>
just seed <c>
just check <c> 03_ground_truth
```

> **Pause.** TODO: the 60 refund requests, the policy change, and why
> `REQUEST_FACTS` is the answer key.

## Part 4: The agents

```bash
just agents <c>
just keypair
just set-key <c>
just streaming <c>
just run-one <c> all REQ-008
just check <c> 04_agent_runs
```

> **Pause.** TODO: swift, assured and precise on one LangGraph graph, and
> outcomes streaming through Snowpipe Streaming.

## Part 5: Three OTel sources, one trace

```bash
date -u '+%Y-%m-%d %H:%M:%S'   # note this as <since>
just telemetry <c>
just check <c> 05_trace_match -D "since=<since>"
```

> **Pause.** TODO: LangGraph, the Anthropic SDK and the gateway, joined on the
> conversation ID.

## Part 6: Data at scale

```bash
just history <c>          # 5M runs over 90 days
just iwh <c>
just producer-up
date -u '+%Y-%m-%d %H:%M:%S'   # note this as <since>
just simulate <c>         # 30 live runs across every request category
just check <c> 06_event_counts -D "since=<since>" -D runs=30 -D history_runs=5000000
```

> **Pause.** TODO: generated history versus live streaming, and the
> interactive warehouse.

## Part 7: Join traces to outcomes

```bash
just span-sync <c>
just dts <c>
just check <c> 07_join_rate   # the first refreshes take a minute or two
```

> **Pause.** TODO: incremental versus full dynamic tables, and the leaderboard:
> traces versus the ledger.

## Part 8: Cases, diagnosis and writeback

```bash
just app-roles <c>
just check <c> 09_cases
```

> **Pause.** TODO: `CASE_FACTS`, `DIAGNOSE_ISSUE` and `RESOLVE_CASE` /
> `RESOLVE_ISSUE`, running as the caller.

## Part 9: Deploy the app to Snowflake App Runtime

```bash
just app-deploy <c>           # a few minutes: upload, remote build, deploy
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

> **Pause.** TODO: walk the issue queue, a case, a diagnosis and a resolve.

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
just stop <c>             # pause everything, or
just teardown <c>         # remove everything
```
