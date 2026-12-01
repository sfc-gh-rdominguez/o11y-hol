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
// The case's FIX (queue.sql, case.sql) is the one correction that settles it:
// refund what's owed, reverse what was overpaid, or, when the money is right
// and only the message was wrong, notify the customer. Dismiss is always there.
export const ACTIONS = ['refund', 'reverse', 'notify', 'dismiss'] as const;
export type Action = (typeof ACTIONS)[number];
export type Fix = Exclude<Action, 'dismiss'>;
export const actionsFor = (fix: string): Action[] =>
  fix === 'refund' || fix === 'reverse' || fix === 'notify' ? [fix, 'dismiss'] : ['dismiss'];
export const NOTE_MAX = 500;

/** A resolve request's body, or why it isn't one. */
export function parseResolve(body: unknown): { action: Action; note: string } | { error: string } {
  const b = (body ?? {}) as { action?: unknown; note?: unknown };
  if (!ACTIONS.includes(b.action as Action)) return { error: 'Unknown action' };
  const note = typeof b.note === 'string' ? b.note.trim() : '';
  if (!note) return { error: 'A note is required' };
  if (note.length > NOTE_MAX) return { error: `Keep the note under ${NOTE_MAX} characters` };
  return { action: b.action as Action, note };
}
