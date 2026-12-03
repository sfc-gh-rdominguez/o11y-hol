# Agent Traces to Business Outcomes


This lab builds a LangGraph refund agent, sends its traces into Snowflake
through Cortex AI Gateway using OpenTelemetry, joins those traces to refund
outcomes, and serves the analysis from an interactive warehouse. Teams already
trace agents with LangGraph and LangSmith. This lab shows those same traces can
land in Snowflake next to the business data, with no separate observability
backend to run. The lesson is that an agent can look cheapest or most successful
in its traces and still be wrong about what happened to the customer's money.

The scenario is a support team running three versions of one refund agent on the
same graph:
- `swift` is fast and cheap but posts the order total instead of the requested
amount. 
- `assured` tells customers "refunded" while the refund is still pending. 
- `precise` is the control. Every agent's traces look healthy. The refund ledger
is the ground truth, and it disagrees. Support ops work the resulting queue of
issues. The agent owner sees what each variant costs and why it fails. Both act
from the same app: a person approves a fix, and the correction is written back
under their own identity.

```mermaid
flowchart LR
    subgraph Local["Your machine"]
        direction TB
        AG["LangGraph refund agents<br/>swift · assured · precise"]
        OT["OTel: LangSmith + Anthropic SDK"]
        PR["Producer<br/>Snowpipe Streaming client"]
        AG --> OT
        AG --> PR
    end

    subgraph SF["Snowflake"]
        direction LR
        GW["Cortex AI Gateway<br/>models + OTLP traces"]
        ATT[("AGENT_TRACE_TABLE")]
        TS[("TRACE_SPANS")]
        SS["Snowpipe Streaming"]
        BIZ[("REFUND_OUTCOMES · EVENTS<br/>LEDGER · SYNTHETIC_CALLS")]
        DT[["Dynamic tables<br/>GATEWAY_CALLS → RUN_OUTCOMES → rollups"]]
        CF[("CASE_FACTS<br/>issues + fixes")]
        AI["Cortex AI_COMPLETE<br/>DIAGNOSE_ISSUE"]
        WB["RESOLVE_CASE · RESOLVE_ISSUE<br/>decisions + corrections"]
        IWH["TRACE_LAB_IWH<br/>interactive warehouse"]
        SAR["SAR app (Next.js)<br/>runs as the user"]

        GW --> ATT --> TS --> DT
        SS --> BIZ --> DT
        DT --> CF
        CF --> AI
        DT --> IWH
        CF --> IWH
        IWH --> SAR
        AI --> SAR
        SAR --> WB --> BIZ
    end

    AG -- "/v1/messages" --> GW
    OT --> GW
    PR --> SS

    U(["Internal users"])

    SAR <-- "Snowflake sign-in<br/>(no app auth to build)" --> U
```

Data flows left to right. Cortex AI Gateway serves the agents' model calls and
collects their telemetry: its own OTel spans plus those from LangSmith and the
Anthropic SDK, joined by a shared conversation ID. They land in
`AGENT_TRACE_TABLE`, and a task copies them to `TRACE_SPANS`.

Snowpipe Streaming (high-performance) brings in the business side. The producer
streams refund outcomes, events and ledger rows on top of 90 days of generated
history. The ledger is the record of what actually happened to the money.

Dynamic tables do the join without a pipeline to run. `GATEWAY_CALLS` and
`RUN_OUTCOMES` refresh incrementally, lining up each run's traces with its
outcome, and the rollups summarize cost and accuracy per variant. The
`CASE_FACTS` view turns mismatches into work: it compares what was owed with
what was posted, picks the fix (refund, reverse or notify), and groups cases
with a shared cause into one issue.

Cortex `AI_COMPLETE` explains each issue. `DIAGNOSE_ISSUE` returns a structured
root cause, evidence, a fix for the agent and a message for the customer, and
caches the result in `ISSUE_DIAGNOSES`.

The interactive warehouse, `TRACE_LAB_IWH`, serves every read at low latency,
from the leaderboard to the issue queue to the per-case drill-downs. Snowflake
App Runtime hosts the Next.js app with caller's rights, so every query and
action runs as the signed-in user. Its writeback procedures, `RESOLVE_CASE` and
`RESOLVE_ISSUE`, record who decided what in `CASE_DECISIONS` and append
correction rows to the ledger. Those rows flow back through the dynamic tables,
which closes the loop.

## Getting started

The workshop builds this one step at a time, following
[docs/workshop.md](docs/workshop.md), with a pause after each part. Commands run
through [just](https://github.com/casey/just). Start with:

```bash
cp .env.example .env      # set SNOWFLAKE_ACCOUNT to ORGNAME-ACCOUNTNAME
just doctor <connection>  # local tools, account, region and AI Gateway
```

Then follow the guide from Part 1. If you fall behind, `just up <connection>`
builds everything at once and is safe to re-run. When you're done,
`just teardown <connection>` removes it all.

Requires an AWS commercial region with Cortex AI Gateway and `ACCOUNTADMIN`. The
lab changes the account-wide gateway spec and restores it at teardown.
