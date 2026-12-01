/**
 * Cases, shared by the routes and the UI (no server imports). A case is a run
 * whose claim and the ledger disagree. RESOLVE_CASE (015) is the authority on
 * which action fits and what it costs; this mirrors it so the UI offers only
 * what the procedure would accept, and the route rejects anything else early.
 */
// RUN_OUTCOMES.OUTCOME values that make a case
export const CASE_OUTCOMES = ['false_success', 'over_refund', 'wrongful_denial'] as const;
export type CaseOutcome = (typeof CASE_OUTCOMES)[number];
export const outcomeOf = (v: string | null): CaseOutcome | '' =>
  CASE_OUTCOMES.includes(v as CaseOutcome) ? (v as CaseOutcome) : '';

// What support ops may do. RESOLVE_CASE checks the action fits the case and
// computes the amount; the app only ever sends one of these and a note.
// The case's FIX (CASE_FACTS, 015) is the one correction that settles it:
// refund what's owed, reverse what was overpaid, or, when the money is right
// and only the message was wrong, notify the customer. Dismiss is always there.
export const ACTIONS = ['refund', 'reverse', 'notify', 'dismiss'] as const;
export type Action = (typeof ACTIONS)[number];
export type Fix = Exclude<Action, 'dismiss'>;
export const actionsFor = (fix: string): Action[] =>
  fix === 'refund' || fix === 'reverse' || fix === 'notify' ? [fix, 'dismiss'] : ['dismiss'];
// A note holds the reason and the message sent to the customer
export const NOTE_MAX = 1200;

/** A resolve request's body, or why it isn't one. */
export function parseResolve(body: unknown): { action: Action; note: string } | { error: string } {
  const b = (body ?? {}) as { action?: unknown; note?: unknown };
  if (!ACTIONS.includes(b.action as Action)) return { error: 'Unknown action' };
  const note = typeof b.note === 'string' ? b.note.trim() : '';
  if (!note) return { error: 'A note is required' };
  if (note.length > NOTE_MAX) return { error: `Keep the note under ${NOTE_MAX} characters` };
  return { action: b.action as Action, note };
}

// Issues: cases with the same cause (CASE_FACTS.SIGNATURE, an MD5 hex)
export const isSignature = (v: string) => /^[0-9a-f]{32}$/.test(v);
export const PAGE_SIZE = 25;
/** A 1-based page number from a query string; anything else is page 1. */
export const pageOf = (v: string | null): number => {
  const n = Number(v);
  return Number.isInteger(n) && n >= 1 && n <= 10_000 ? n : 1;
};

// What an issue is, by its finding (CASE_FACTS.FINDING_KEY), in support ops' words
export const ISSUE_TITLE: Record<string, string> = {
  posted_order_total: 'Refunds the order total instead of the amount asked',
  overpaid: 'Pays out more than the policy allows',
  denied_eligible: 'Denies refunds the policy allows',
  claimed_pending: 'Tells customers "refunded" while the payment is pending',
  ledger_short: 'Says "refunded", but the ledger is short',
};

/** DIAGNOSE_ISSUE's structured answer (016). */
export type Diagnosis = {
  root_cause: string;
  evidence: string[];
  agent_fix: string;
  customer_message: string;
  confidence: string;
};

const usd = (cents: number) =>
  `$${(cents / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

/**
 * The diagnosis's customer message for one case, as RESOLVE_ISSUE fills it:
 * {order_id}, {requested}, {correction} (what the fix posts, unsigned) and
 * {final} (what the customer ends up refunded). For display and for a single
 * case's note; the bulk procedure fills its own.
 */
export function fillMessage(
  template: string,
  c: { ORDER_ID?: unknown; REQUESTED_CENTS?: unknown; OWED_CENTS?: unknown; LEDGER_POSTED_CENTS?: unknown },
  action: Action,
): string {
  const owed = Number(c.OWED_CENTS ?? 0);
  const posted = Number(c.LEDGER_POSTED_CENTS ?? 0);
  const moves = action === 'refund' || action === 'reverse';
  return template
    .replaceAll('{order_id}', String(c.ORDER_ID))
    .replaceAll('{requested}', usd(Number(c.REQUESTED_CENTS ?? 0)))
    .replaceAll('{correction}', usd(moves ? Math.abs(owed - posted) : 0))
    .replaceAll('{final}', usd(moves ? owed : posted));
}

/** The note a resolution records: the cause, then what the customer is told. */
export const noteFrom = (d: Diagnosis, message: string) =>
  `${d.root_cause}\n\nTo the customer: ${message}`.slice(0, NOTE_MAX);
