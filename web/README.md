# Refund agent: cases and cost

The lab's internal app, on Snowflake App Runtime (SAR), built from the SAR Next.js template: Next.js 16, React 19,
TypeScript, `@snowflake/sar-sdk`. It serves the team that owns the lab's LangGraph refund agent:

- **Support ops** works the queue of cases: runs where what the agent told the customer and what the ledger shows
  disagree. They open a case, see the evidence, and resolve it on the record.
- **The agent's owner** watches what those failures cost per day, how much has been closed, and which agent version
  and OTel source shows it.

The data is the lab's: `RUN_OUTCOMES` and the rollups (dynamic tables), `TRACE_SPANS`, `REFUND_EVENTS`,
`REFUND_LEDGER`, `CASE_DECISIONS`. See the repository README for how they're built.

## Run it

Node and npm run only in Docker; nothing to install. From the repository root:

```bash
just app-roles <connection>   # once, after `just dts`: grants you the reader and resolver roles
just web-dev <connection>     # next dev, hot reload: http://localhost:3000
just web-test                 # Vitest
just web-add <pkg>            # add a dependency (updates package-lock.json)
just app-up <connection>      # the standalone build on :8080, the way SAR runs it (app.yml)
```

## Who the app runs as

Nobody of its own. `runQuery` (`lib/lab-queries.ts`) runs every query through `asCaller()`, so the person using the
app is the one Snowflake sees. Their grants decide what they see and whether they can resolve, and `RESOLVE_CASE`
records them as `CURRENT_USER()`.

- **Locally, it's you.** `lib/snowflake.ts` reads the Snow CLI connection named by `SNOWFLAKE_CONNECTION`, which
  `just web-dev <connection>` sets, from `~/.snowflake`, mounted read-only into the container.
  - It refuses a connection whose account isn't `.env`'s `SNOWFLAKE_ACCOUNT`. It never falls back to your default
    connection.
  - It uses role `TRACE_LAB_APP_RESOLVER_RL` (override with `TRACE_LAB_APP_ROLE`) and the lab's database and schema.
  - It swaps underscores in the account's hostname for hyphens, because TLS rejects underscores in hostnames.
  - There is no viewer token off the platform, so caller views use your connection (`callerAsOwner`). That applies
    under `next dev` and under the local standalone build. Deployed, it stays off, so a missing viewer token fails
    instead of running as the app.
  - The connection needs a key pair or a PAT, with key paths starting with `~/`. Browser SSO can't run in a
    container.
- **Deployed, it's the signed-in viewer** (SAR caller's rights). See Not yet.

## How it's put together

| Where | What |
| --- | --- |
| `queries/*.sql` | One SQL file per tile, bind variables only. `next.config.mjs` traces them into the standalone build. |
| `lib/lab-queries.ts` | `runQuery(name, binds, warehouse, format)`: reads a query file, runs it, converts NUMBER columns for display. Server only. |
| `lib/cases.ts` | What a case is and which actions fit it, shared by routes and UI. No server imports. |
| `app/api/queue` | Open cases (top 50) and the queue's header stats. `?outcome=` filters. |
| `app/api/cases/[id]` | One case: the run, its calls and spans (`GATEWAY_CALLS`, so synthetic runs have them too), its business rows, its decision. |
| `app/api/cases/[id]/resolve` | `POST { action, note }`: checks the resolver role, then `CALL RESOLVE_CASE`. 400 bad body, 403 no role, 409 not open or doesn't fit. |
| `app/api/cases/[id]/explain` | `POST`: Cortex `AI_COMPLETE` over the run's evidence, labeled as hypotheses. |
| `app/api/exposure` | Money at stake per day and failure type. `?days=7d\|30d\|90d` |
| `app/api/leaderboard`, `outcomes`, `sources` | The agent-version tables, from the rollups. `?window=` and `?scope=agent\|all` |
| `app/api/me` | Who's using the app (the caller), and whether they can resolve. |
| `components/lab/Lab.tsx` | The shell: two tabs, the case overlay, the toast, the tour. |
| `components/lab/Queue.tsx`, `CaseView.tsx`, `OwnerTab.tsx` | The screens. |
| `components/lab/motion.ts`, `ui.tsx`, `Tour.tsx` | Copied verbatim from the other labs (plus `"use client"`). Don't edit them here. |
| `app/lab.css` | Catppuccin Mocha styles, beside the template's Tailwind. |

### Resolving a case

The app never decides an amount. `RESOLVE_CASE` (`../data/migrations/015_cases.sql`, owner's rights) does:

1. It checks the run is an open case: a `false_success`, `over_refund` or `wrongful_denial` with no decision yet.
2. It works out what's owed under the policy: the requested amount when the rules say eligible, nothing otherwise.
3. The one fix is owed minus posted:
   - more than zero: **refund**;
   - less than zero: **reverse**;
   - zero: **notify**, meaning the money is right and only what the customer was told is wrong.

   **Dismiss** is always allowed.
4. It posts refunds and reversals to `REFUND_LEDGER` with `ORIGIN = 'correction'`, and records the decision in
   `CASE_DECISIONS` with `CURRENT_USER()`: the person using the app, since the call runs in their session.

`queue.sql` and `case.sql` compute the same `FIX`, so the UI only offers what the procedure accepts. `RUN_OUTCOMES`
excludes corrections, so a resolved case keeps the agent's original outcome. Only `TRACE_LAB_APP_RESOLVER_RL` has
USAGE on the procedure.

### Warehouses

Reads name `TRACE_LAB_IWH`, the interactive warehouse. It can't be a user's default, so every query names its
warehouse. Resolving and explanations run on `TRACE_LAB_WH`, because an interactive warehouse can't run procedures
and has a 5-second query limit.

## Motion

All timing lives in `components/lab/motion.ts`, and components never define their own:

- Each screen is a `stage()`, and children set only `variants` (`pop`, `rise`, `button`), so the page assembles in
  reading order.
- Changing values go through `Swap` or `Stat`'s `vkey`.
- A case glides in over the queue (`GLIDE`) with its own `stage()`. A resolved row slides out of the queue
  (`AnimatePresence`), the stats swap, and a `Toast` says what was posted and as whom.
- Success nods and failure shakes: Explain nods when its answer lands, and Confirm shakes on a refusal (keyed by
  `failureCount` so it replays).
- `MotionConfig reducedMotion="user"` wraps the page.
- `Tour` reads `window` during render, so it mounts only in the browser.

## Pitfalls hit here

- **Shared `node_modules`.** `web-dev`, `web-test` and `web-add` share the `node_modules` volume. Running `npm ci`
  while `next dev` is up pulls packages out from under Turbopack ("Could not find the Next.js package"). `just web-test`
  installs only into an empty volume. After `just web-add`, restart `web-dev`.
- **Query files are cached in memory.** After editing a `queries/*.sql` file, restart `web-dev`
  (`docker compose --profile dev restart web-dev`).
- **A procedure's `OBJECT` result.** The SDK's JSON format rejects it (`RESULT_CONVERSION_UNSUPPORTED`). The resolve
  route passes `format: 'native'`.
- **The workspace-root pin.** Keep the pin in `next.config.mjs` (`turbopack.root`, `outputFileTracingRoot`). Without
  it, a lockfile in a parent directory re-roots the build: `/` returns 404 and chunks fail to load.
- **The standalone server.** `node .next/standalone/server.js` serves `.next/static` and `public` only because
  `Dockerfile.web` copies them in. Use `just web-dev` to iterate and `just app-up` to check what SAR will run.
- **Route files.** A route file may export only handlers and route config. Helpers go in `lib/`.

## Verify

```bash
curl -fsS http://localhost:3000/ -o /dev/null -w '%{http_code}\n'           # 200
curl -fsS http://localhost:3000/api/me                                       # you, CAN_RESOLVE true
curl -fsS http://localhost:3000/api/queue | head -c 300                      # rows, real runs first
just check <connection> 09_cases                                             # resolves one case, refuses a repeat
```

## Not yet

Deploying. The code already runs everything as the caller. What a deploy still needs, none of it verified yet:

- **Caller grants** on the role that owns the app (`references/permissions.md` in the snowflake-apps skill):
  - `CALLER USAGE` on `REFUND_TRACE_LAB` and both warehouses;
  - `INHERITED CALLER USAGE` and `SELECT` on the schema's tables;
  - something equivalent for the dynamic tables and `RESOLVE_CASE`.

  Without them, caller queries fail even when the viewer has access.
- **The viewer's roles.** A caller session uses the viewer's default role plus their secondary roles, and that can't
  be changed afterwards. Reviewers need `TRACE_LAB_APP_RESOLVER_RL` (or the reader role, to view only) granted to
  them, and secondary roles left on.
- **The session's database and schema.** The deployed caller session needs the lab's database and schema, as
  `LAB_CONTEXT` sets locally. Otherwise the queries' unqualified table names won't resolve.
