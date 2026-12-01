"use client";

/**
 * One case, for the person resolving it: what the customer was told, what the
 * ledger shows, the facts side by side, the issue's diagnosis with this
 * customer's message filled in, and the fix. "Use the recommendation" fills
 * the action and note; the fix goes through RESOLVE_CASE, which decides what
 * it posts. Glides in over the queue with its own stage.
 */
import { useMutation, useQuery } from "@tanstack/react-query";
import { CheckCircle2, Layers, Scale, Sparkles, X } from "lucide-react";
import { motion } from "motion/react";
import { useEffect, useState } from "react";
import { actionsFor, fillMessage, noteFrom, NOTE_MAX, type Action, type Diagnosis } from "@/lib/cases";
import { formatDateTime, formatDuration, formatNumber } from "@/lib/format";
import { button as landing, GLIDE, pop, presence, rise, shake, stage } from "./motion";
import { DiagnosisCard, useDiagnosis } from "./Diagnosis";
import { Timeline } from "./Timeline";
import { ACTION, ActionLabel, caseMeaning, cents, getJson, num, OUTCOME_LABEL, postJson, Sk, usd4, utc, Waiting, type Row } from "./shared";
import { Card, Stat } from "./ui";

type Detail = { run: Row; spans: Row[]; business: Row[]; ms: number; warehouse: string };
export type Resolution = { run_id: string; action: Action; correction_cents: number; decided_by: string };
type Me = { USER_NAME?: string; CAN_RESOLVE?: boolean };


export function CaseView({ runId, onClose, onResolved }: { runId: string; onClose: () => void; onResolved: (r: Resolution) => void }) {
  const detail = useQuery({ queryKey: ["case", runId], queryFn: () => getJson<Detail>(`/api/cases/${runId}`) });
  const me = useQuery({ queryKey: ["me"], queryFn: () => getJson<Me>("/api/me"), staleTime: Infinity });

  useEffect(() => {
    const esc = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", esc);
    return () => window.removeEventListener("keydown", esc);
  }, [onClose]);

  const r = detail.data?.run;
  // The issue's diagnosis, shared with the issue view (one query per issue)
  const { diagnosis } = useDiagnosis(String(r?.SIGNATURE ?? ""), !!r);
  const spans = detail.data?.spans ?? [];

  return (
    <motion.div className="overlay" onClick={onClose} initial={{ opacity: 0 }} animate={{ opacity: 1, transition: GLIDE }} exit={{ opacity: 0 }}>
      <motion.div className="overlay-body" onClick={(e) => e.stopPropagation()} variants={stage(0.07, 0.05)} {...presence}>
        <button className="ghost overlay-close" onClick={onClose} aria-label="Close"><X size={18} /></button>
        <motion.h2 variants={pop} style={{ fontSize: 18, marginBottom: 4 }}>
          {r ? <>Order <span className="mono">{String(r.ORDER_ID)}</span></> : <Sk w={220} h={18} />}
        </motion.h2>
        <motion.p variants={pop} className="muted small" style={{ margin: "0 0 16px" }}>
          {r ? <>{caseMeaning(r)} <span className="mono">run {runId}</span></> : <Sk w={420} h={10} />}
        </motion.p>

        {!r ? <CaseSkeleton error={detail.error?.message} /> : (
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

            <Evidence run={r} />
            <DiagnosisCard sig={String(r.SIGNATURE)} tour="diagnosis" message={diagnosis ? fillMessage(diagnosis.customer_message, r, fixOf(r)) : undefined} />
            <Resolve run={r} me={me.data} diagnosis={diagnosis} onResolved={onResolved} />

            <Card wide icon={<Layers size={16} />} title="What the agent did"
                  meta={`${spans.length} spans · hover a step for what happened · ${formatDuration(detail.data?.ms)} on ${detail.data?.warehouse}`}>
              <Timeline spans={spans} business={detail.data?.business ?? []} run={r} />
              <p className="muted small" style={{ margin: "10px 0 0" }}>
                {formatNumber(r.MODEL_CALLS, 0)} model calls · {formatNumber(num(r.INPUT_TOKENS) + num(r.OUTPUT_TOKENS), 0)} tokens · {usd4(r.COST_USD)} · {String(r.MODEL ?? "")}
              </p>
            </Card>
          </div>
        )}
      </motion.div>
    </motion.div>
  );
}

/** The fix: pick an action, say why, confirm. Or the decision, once there is one. */
/** The case's shape while it loads: the four facts, the evidence, the diagnosis, the fix. */
function CaseSkeleton({ error }: { error?: string }) {
  if (error) return <Waiting error={error} />;
  return (
    <div className="stack" role="status" aria-label="Loading">
      <div className="hero">
        {[0, 1, 2, 3].map((i) => (
          <div key={i} className="stat"><Sk w={110} h={9} /><div style={{ height: 10 }} /><Sk w={130} h={26} /><div style={{ height: 10 }} /><Sk w="80%" h={9} /></div>
        ))}
      </div>
      {[3, 4, 2].map((rows, i) => (
        <div key={i} className="card wide"><Sk w={180} h={13} /><div style={{ height: 14 }} /><Waiting kind="lines" rows={rows} /></div>
      ))}
    </div>
  );
}

/** The case's one fix, as an action (CASE_FACTS.FIX). */
const fixOf = (run: Row): Action => actionsFor(String(run.FIX))[0];

/** The facts side by side: what was asked, owed, posted and said, against the policy. */
function Evidence({ run: r }: { run: Row }) {
  const facts: [string, React.ReactNode][] = [
    ["Asked", cents(r.REQUESTED_CENTS)],
    ["Order total", cents(r.TOTAL_CENTS)],
    ["Already refunded", cents(r.PRIOR_REFUNDED_CENTS)],
    ["Policy", <>{String(r.POLICY_VERSION)}: {String(r.WINDOW_DAYS)}-day window; asked after {String(r.AGE_DAYS)} days</>],
    ["Payment", String(r.PAYMENT_STATUS)],
    ["Refund tool returned", String(r.TOOL_STATUS ?? "not called")],
    ["Ledger posted", cents(r.LEDGER_POSTED_CENTS)],
    ["Owed under the policy", <b key="o">{cents(r.OWED_CENTS)}</b>],
    ["Customer was told", `"${String(r.CLAIM).replace("_", " ")}"`],
  ];
  return (
    <Card wide icon={<Scale size={16} />} title="What the ledger shows" meta="CASE_FACTS: the ledger and the policy, not the agent's word">
      <p className="finding">{String(r.FINDING)}</p>
      <dl className="facts">
        {facts.map(([k, v]) => (
          <motion.div key={k} variants={rise}><dt>{k}</dt><dd>{v}</dd></motion.div>
        ))}
      </dl>
    </Card>
  );
}

function Resolve({ run, me, diagnosis, onResolved }: { run: Row; me?: Me; diagnosis: Diagnosis | null; onResolved: (r: Resolution) => void }) {
  const actions = actionsFor(String(run.FIX));
  const [action, setAction] = useState<Action>(actions[0]);
  const [note, setNote] = useState("");
  // The diagnosis's recommendation: the case's fix, the root cause, and this customer's message
  const recommend = () => {
    if (!diagnosis) return;
    setAction(fixOf(run));
    setNote(noteFrom(diagnosis, fillMessage(diagnosis.customer_message, run, fixOf(run))));
  };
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
          <b>{ACTION[run.ACTION as Action]?.label ?? String(run.ACTION)}</b> · {cents(run.CORRECTION_CENTS)} · "{String(run.NOTE)}"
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
          {me ? `${me.USER_NAME} can view cases but not resolve them: that takes TRACE_LAB_APP_RESOLVER_RL.` : <Sk w="60%" />}
        </p>
      ) : (
        <div className="stack resolve">
          <div className="seg" role="radiogroup" aria-label="Action">
            {actions.map((a) => (
              <button key={a} role="radio" aria-checked={a === action} className={a === action ? "on" : ""} onClick={() => setAction(a)}>
                <ActionLabel action={a} />
              </button>
            ))}
          </div>
          <textarea value={note} onChange={(e) => setNote(e.target.value)} maxLength={NOTE_MAX} rows={note.length > 160 ? 5 : 2}
                    placeholder="Why: what you checked, what you told the customer" aria-label="Note" />
          <div className="resolve-row">
            <button className="ghost" disabled={!diagnosis} onClick={recommend}
                    title={diagnosis ? "Fill in the fix, the cause, and this customer's message" : "Diagnose the issue first"}>
              <Sparkles size={15} /> Use the recommendation
            </button>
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
