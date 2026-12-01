/**
 * The app's queries: one SQL file per tile in ../queries (PRD 9.3), run with
 * bind variables only. Reads run on the interactive warehouse. Resolving and
 * the Cortex diagnosis run on the standard one: an interactive warehouse can't
 * run procedures, and AI_COMPLETE can pass its 5-second limit.
 *
 * Every query runs as the person using the app (caller's rights): their grants
 * decide what they see and whether they can resolve, and CURRENT_USER() in
 * RESOLVE_CASE records them. Nothing here runs as the app itself.
 *
 * Server code only, within a request. next.config.mjs traces ./queries into the standalone build.
 */
import { asCaller } from '@/lib/snowflake';
import { readFileSync } from 'node:fs';
import path from 'node:path';

export const WAREHOUSES = {
  interactive: process.env.TRACE_LAB_IWH ?? 'TRACE_LAB_IWH',
  standard: process.env.TRACE_LAB_WH ?? 'TRACE_LAB_WH',
} as const;

export type QueryName =
  | 'leaderboard'
  | 'outcome_vs_trace'
  | 'sources'
  | 'issues'
  | 'issue_orders'
  | 'queue_stats'
  | 'case'
  | 'case_spans'
  | 'case_business'
  | 'diagnosis'
  | 'diagnose'
  | 'exposure'
  | 'me'
  | 'resolve'
  | 'resolve_issue';

// Fixed windows the rollups are computed for (ROLLUP_* WINDOW_NAME), in minutes
export const WINDOWS = { '1h': 60, '24h': 1440, '7d': 10080, '90d': 129600 } as const;
export type Window = keyof typeof WINDOWS;
export type Scope = 'agent' | 'all';

export const windowOf = (v: string | null): Window => (v && v in WINDOWS ? (v as Window) : '24h');
export const scopeOf = (v: string | null): Scope => (v === 'all' ? 'all' : 'agent');
export const isRunId = (v: string) => /^[0-9a-f]{32}$/.test(v);

// Trend windows for the agent owner, in days
export const TREND_DAYS = { '7d': 7, '30d': 30, '90d': 90 } as const;
export const trendOf = (v: string | null): keyof typeof TREND_DAYS =>
  v && v in TREND_DAYS ? (v as keyof typeof TREND_DAYS) : '30d';

const sqlCache = new Map<QueryName, string>();
function sql(name: QueryName): string {
  let text = sqlCache.get(name);
  if (!text) {
    text = readFileSync(path.join(process.cwd(), 'queries', `${name}.sql`), 'utf8');
    sqlCache.set(name, text);
  }
  return text;
}

export type Row = Record<string, unknown>;

// NUMBER and FLOAT arrive as strings (the SDK never rounds). Rates and averages
// aren't exact, so convert them here, for display.
const NUMERIC = new Set(['fixed', 'real', 'number', 'float', 'double', 'decimal']);

// format 'native' for results JSON can't carry exactly, such as a procedure's OBJECT
export async function runQuery(
  name: QueryName,
  binds: (string | number)[],
  warehouse: string = WAREHOUSES.interactive,
  format: 'json' | 'native' = 'json',
) {
  const started = performance.now();
  // A fresh caller view per query: it's scoped to this request's viewer
  const caller = await asCaller();
  const result = await caller.query<Row>(sql(name), { binds, warehouse, format });
  const numeric = result.columns.filter((c) => NUMERIC.has(c.type.toLowerCase())).map((c) => c.name);
  for (const r of result.rows) for (const k of numeric) if (r[k] != null) r[k] = Number(r[k]);
  return { rows: result.rows, ms: Math.round(performance.now() - started), warehouse, queryId: result.queryId };
}

/** A procedure's OBJECT or VARIANT result (native format), whichever shape the driver hands back. */
export function procResult<T>(rows: Row[], column: string): T | undefined {
  const raw = rows[0]?.[column];
  return (typeof raw === 'string' ? JSON.parse(raw) : raw) as T | undefined;
}

/** Whether the person using the app holds the resolver role (me.sql). */
export async function canResolve(): Promise<boolean> {
  const { rows } = await runQuery('me', []);
  return rows[0]?.CAN_RESOLVE === true;
}

/** A route's error response: Snowflake's message stays in the server log. */
export function failed(route: string, error: unknown) {
  console.error(`${route}:`, error);
  return Response.json({ error: 'Query failed; see the server log' }, { status: 500 });
}
