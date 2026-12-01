"use client";

/**
 * One case, for the person resolving it: what the customer was told, what the
 * ledger shows, why the trace thinks it happened, and the fix. The fix goes
 * through RESOLVE_CASE, which decides what it posts. Glides in over the queue
 * with its own stage.
 */
import { useMutation, useQuery } from "@tanstack/react-query";
import { Ban, CheckCircle2, Layers, ListChecks, MessageSquare, RotateCcw, Send, Sparkles, X } from "lucide-react";
import { AnimatePresence, motion } from "motion/react";
import { useEffect, useState } from "react";
import Markdown from "react-markdown";
import remarkGfm from "remark-gfm";
import { actionsFor, NOTE_MAX, type Action } from "@/lib/cases";
import { formatDateTime, formatDuration, formatNumber } from "@/lib/format";
import { BASE, button as landing, GLIDE, nod, pop, presence, rise, shake, stage } from "./motion";
import { caseMeaning, cents, getJson, num, Origin, OUTCOME_LABEL, postJson, SOURCE_COLOR, usd4, utc, Waiting, type Row } from "./shared";
import { Card, Stat } from "./ui";

type Detail = { run: Row; spans: Row[]; business: Row[]; ms: number; warehouse: string };
type Explanation = { explanation: string; label: string; ms: number; warehouse: string };
export type Resolution = { run_id: string; action: Action; correction_cents: number; decided_by: string };
type Me = { USER_NAME?: string; CAN_RESOLVE?: boolean };

const ACTION_COPY: Record<Action, { label: string; icon: React.ReactNode }> = {
  refund: { label: "Issue the missing refund", icon: <Send size={15} /> },
  reverse: { label: "Reverse the overpayment", icon: <RotateCcw size={15} /> },
  notify: { label: "Correct what the customer was told", icon: <MessageSquare size={15} /> },
  dismiss: { label: "Not a defect", icon: <Ban size={15} /> },
};

export function CaseView({ runId, onClose, onResolved }: { runId: string; onClose: () => void; onResolved: (r: Resolution) => void }) {
  const detail = useQuery({ queryKey: ["case", runId], queryFn: () => getJson<Detail>(`/api/cases/${runId}`) });
  const me = useQuery({ queryKey: ["me"], queryFn: () => getJson<Me>("/api/me"), staleTime: Infinity });
  const explain = useMutation({ mutationFn: () => postJson<Explanation>(`/api/cases/${runId}/explain`) });

  useEffect(() => {
    const esc = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", esc);
    return () => window.removeEventListener("keydown", esc);
  }, [onClose]);

  const r = detail.data?.run;
  const spans = detail.data?.spans ?? [];
  const total = Math.max(1, ...spans.map((s) => num(s.OFFSET_MS) + num(s.DURATION_MS)));

  return (
    <motion.div className="overlay" onClick={onClose} initial={{ opacity: 0 }} animate={{ opacity: 1, transition: GLIDE }} exit={{ opacity: 0 }}>
      <motion.div className="overlay-body" onClick={(e) => e.stopPropagation()} variants={stage(0.07, 0.05)} {...presence}>
        <button className="ghost overlay-close" onClick={onClose} aria-label="Close"><X size={18} /></button>
        <motion.h2 variants={pop} style={{ fontSize: 18, marginBottom: 4 }}>
          {r ? <>Order <span className="mono">{String(r.ORDER_ID)}</span> <Origin origin={r.ORIGIN} /></> : "Case"}
        </motion.h2>
        <motion.p variants={pop} className="muted small" style={{ margin: "0 0 16px" }}>
          {r ? caseMeaning(r) : " "} <span className="mono">run {runId}</span>
        </motion.p>

        {!r ? <Waiting error={detail.error?.message} /> : (
          <div className="stack">
            <div className="hero">
              <Stat label="Customer was told" value={`"${String(r.CLAIM).replace("_", " ")}"`}
                    caption={<>refund tool returned <b>{String(r.TOOL_STATUS ?? "not called")}</b></>} />
              <Stat label="Ledger shows" value={cents(r.LEDGER_POSTED_CENTS)} tone={num(r.LEDGER_POSTED_CENTS) > num(r.OWED_CENTS) ? "bad" : undefined}
                    caption={<>posted by the agent · <b>{cents(r.REQUESTED_CENTS)}</b> asked</>} />
              <Stat label="Policy says" value={String(r.EXPECTED_STATUS)}
                    caption={<>owed <b>{cents(r.OWED_CENTS)}</b> · policy {String(r.POLICY_VERSION)} · payment {String(r.PAYMENT_STATUS)}</>} />
              <Stat label="At stake" value={cents(r.AT_STAKE_CENTS)} tone={num(r.AT_STAKE_CENTS) ? "bad" : "warn"}
                    caption={<><span className={`oc ${r.OUTCOME}`}>{OUTCOME_LABEL[String(r.OUTCOME)]}</span> · {String(r.VARIANT)} · {formatDateTime(utc(r.AT))}</>} />
            </div>

            <Resolve run={r} me={me.data} onResolved={onResolved} />

            <Card wide tour="explain" icon={<Sparkles size={16} />} title="Why did the agent get it wrong?"
                  meta={explain.data ? `${explain.data.label} · ${formatDuration(explain.data.ms)} on ${explain.data.warehouse}` : "Cortex, AI_COMPLETE"}>
              <AnimatePresence mode="wait" initial={false}>
                {explain.data ? (
                  <motion.div key="text" variants={rise} {...presence}>
                    {/* A small yes when the answer lands, as Stat does with reactKey */}
                    <motion.div className="explain" animate={nod}>
                      <Markdown remarkPlugins={[remarkGfm]}>{explain.data.explanation}</Markdown>
                    </motion.div>
                  </motion.div>
                ) : (
                  <motion.div key="ask" variants={rise} {...presence} className="stack" style={{ alignItems: "flex-start" }}>
                    <p className="muted small" style={{ margin: 0 }}>
                      Cortex reads this run's calls, step events and ledger rows and offers hypotheses for the agent's owner.
                      Correlation, not a proven cause.
                    </p>
                    {/* Remount on each failure so the shake replays */}
                    <motion.span key={explain.failureCount} animate={explain.isError ? shake : undefined}>
                      <motion.button className="ghost" variants={landing} whileHover={{ y: -1 }} whileTap={{ scale: 0.96 }}
                                     disabled={explain.isPending} onClick={() => explain.mutate()}>
                        <Sparkles size={16} /> {explain.isPending ? "Thinking…" : "Explain this run"}
                      </motion.button>
                    </motion.span>
                    {explain.error && <p className="error">{explain.error.message}</p>}
                  </motion.div>
                )}
              </AnimatePresence>
            </Card>

            <Card wide icon={<Layers size={16} />} title="What the agent did"
                  meta={`${spans.length} calls and spans · ${formatDuration(detail.data?.ms)} on ${detail.data?.warehouse}`}>
              {spans.length ? (
                <div className="timeline">
                  {spans.map((s, i) => (
                    <motion.div key={i} className="tl-row" variants={rise}>
                      <span className={`src ${s.SOURCE}`}>{String(s.SOURCE).replace("_", " ")}</span>
                      <span className="tl-name" title={String(s.SPAN_NAME)}>
                        {String(s.SPAN_NAME)}{s.HTTP_STATUS != null ? ` · ${s.HTTP_STATUS}` : ""}
                      </span>
                      <span className="tl-track">
                        <motion.i style={{ left: `${(num(s.OFFSET_MS) / total) * 100}%`, background: SOURCE_COLOR[String(s.SOURCE)] }}
                                  initial={{ width: 0 }} animate={{ width: `${(num(s.DURATION_MS) / total) * 100}%`, transition: BASE }} />
                      </span>
                      <span className="num mono">{formatDuration(s.DURATION_MS)}</span>
                    </motion.div>
                  ))}
                </div>
              ) : <p className="muted small">No spans for this run.</p>}
              <p className="muted small" style={{ margin: "10px 0 0" }}>
                {formatNumber(r.MODEL_CALLS, 0)} model calls · {formatNumber(num(r.INPUT_TOKENS) + num(r.OUTPUT_TOKENS), 0)} tokens · {usd4(r.COST_USD)} · {String(r.MODEL ?? "")}
              </p>
            </Card>

            <Card wide icon={<ListChecks size={16} />} title="Business rows" meta="REFUND_EVENTS and REFUND_LEDGER">
              <table>
                <thead><tr><th>At</th><th>Kind</th><th>Step</th><th>Detail</th></tr></thead>
                <tbody>
                  {(detail.data?.business ?? []).map((b, i) => (
                    <motion.tr key={i} variants={rise}>
                      <td className="muted-cell mono">{formatDateTime(utc(b.AT))}</td>
                      <td>{b.KIND === "correction" ? <span className="origin real">correction</span> : String(b.KIND)}</td>
                      <td><b>{String(b.NAME)}</b></td>
                      <td>{b.KIND === "event"
                        ? <pre className="payload">{typeof b.PAYLOAD === "string" ? b.PAYLOAD : JSON.stringify(b.PAYLOAD)}</pre>
                        : cents(b.AMOUNT_CENTS)}</td>
                    </motion.tr>
                  ))}
                </tbody>
              </table>
            </Card>
          </div>
        )}
      </motion.div>
    </motion.div>
  );
}

/** The fix: pick an action, say why, confirm. Or the decision, once there is one. */
function Resolve({ run, me, onResolved }: { run: Row; me?: Me; onResolved: (r: Resolution) => void }) {
  const actions = actionsFor(String(run.FIX));
  const [action, setAction] = useState<Action>(actions[0]);
  const [note, setNote] = useState("");
  const resolve = useMutation({
    mutationFn: () => postJson<Resolution>(`/api/cases/${run.RUN_ID}/resolve`, { action, note }),
    onSuccess: onResolved,
  });
  // For display; RESOLVE_CASE computes the amount it posts
  const gap = num(run.OWED_CENTS) - num(run.LEDGER_POSTED_CENTS);
  const effect = action === "refund" || action === "reverse"
    ? `${gap > 0 ? "+" : "−"}${cents(Math.abs(gap))} to the ledger`
    : action === "notify" ? "the money is right; no ledger change" : "no ledger change";

  if (run.ACTION) {
    return (
      <Card wide tour="resolve" icon={<CheckCircle2 size={16} />} title="Resolved" meta={`${String(run.DECIDED_BY)} · ${formatDateTime(utc(run.DECIDED_AT))}`}>
        <p style={{ margin: 0 }}>
          <b>{ACTION_COPY[run.ACTION as Action]?.label ?? String(run.ACTION)}</b> · {cents(run.CORRECTION_CENTS)} · "{String(run.NOTE)}"
        </p>
      </Card>
    );
  }
  const canResolve = me?.CAN_RESOLVE === true;
  return (
    <Card wide tour="resolve" icon={<CheckCircle2 size={16} />} title="Resolve this case"
          meta={me ? `as ${me.USER_NAME} · through RESOLVE_CASE` : undefined}>
      {!canResolve ? (
        <p className="muted small" style={{ margin: 0 }}>
          {me ? "This identity can view cases but not resolve them: it lacks TRACE_LAB_APP_RESOLVER_RL." : "Checking access…"}
        </p>
      ) : (
        <div className="stack resolve">
          <div className="seg" role="radiogroup" aria-label="Action">
            {actions.map((a) => (
              <button key={a} role="radio" aria-checked={a === action} className={a === action ? "on" : ""} onClick={() => setAction(a)}>
                {ACTION_COPY[a].icon} {ACTION_COPY[a].label}
              </button>
            ))}
          </div>
          <textarea value={note} onChange={(e) => setNote(e.target.value)} maxLength={NOTE_MAX} rows={2}
                    placeholder="Why: what you checked, what you told the customer" aria-label="Note" />
          <div className="resolve-row">
            {/* Remount on each failure so the shake replays */}
            <motion.span key={resolve.failureCount} animate={resolve.isError ? shake : undefined}>
              <motion.button className="primary" variants={landing} whileHover={{ y: -1 }} whileTap={{ scale: 0.96 }}
                             disabled={resolve.isPending || !note.trim()} onClick={() => resolve.mutate()}>
                <CheckCircle2 size={16} /> {resolve.isPending ? "Resolving…" : "Confirm"}
              </motion.button>
            </motion.span>
            <span className="muted small">{effect}; recorded with your name</span>
          </div>
          {resolve.error && <p className="error">{resolve.error.message}</p>}
        </div>
      )}
    </Card>
  );
}
