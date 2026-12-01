"use client";

/**
 * An issue's Cortex diagnosis, shared by the issue view and the case overlay
 * (one query per issue, cached on the server by DIAGNOSE_ISSUE). It explains
 * the cause, cites the evidence, says what to change in the agent, and drafts
 * the customer message. It never picks the action: that's the issue's fix.
 */
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { RefreshCw, Sparkles, Wrench } from "lucide-react";
import { AnimatePresence, motion } from "motion/react";
import type { Diagnosis } from "@/lib/cases";
import { formatDuration } from "@/lib/format";
import { button as landing, nod, presence, rise, shake } from "./motion";
import { getJson, postJson, Sk, Waiting } from "./shared";
import { Card } from "./ui";

type Cached = { diagnosis: Diagnosis | null; label: string };
type Fresh = { diagnosis: Diagnosis; label: string; ms: number; warehouse: string };

export function useDiagnosis(sig: string, enabled = true) {
  const client = useQueryClient();
  const cached = useQuery({
    queryKey: ["diagnosis", sig],
    queryFn: () => getJson<Cached>(`/api/issues/${sig}/diagnosis`),
    staleTime: Infinity,
    enabled,
  });
  const ask = useMutation({
    mutationFn: (regenerate: boolean) => postJson<Fresh>(`/api/issues/${sig}/diagnosis`, { regenerate }),
    onSuccess: (r) => {
      client.setQueryData(["diagnosis", sig], { diagnosis: r.diagnosis, label: r.label });
      client.invalidateQueries({ queryKey: ["issues"] });
    },
  });
  return { diagnosis: cached.data?.diagnosis ?? null, label: cached.data?.label, loading: cached.isPending, error: cached.error?.message, ask };
}

// Placeholders in the drafted message, shown as chips until a case fills them
function Template({ text }: { text: string }) {
  return (
    <>
      {text.split(/(\{[a-z_]+\})/g).map((part, i) =>
        /^\{[a-z_]+\}$/.test(part) ? <code key={i} className="ph">{part.slice(1, -1)}</code> : <span key={i}>{part}</span>)}
    </>
  );
}

export function DiagnosisCard({ sig, message, tour }: { sig: string; message?: string; tour?: string }) {
  const { diagnosis: d, label, loading, error, ask } = useDiagnosis(sig);
  const meta = loading ? <Sk w={220} h={10} /> : ask.isPending && !d ? "Cortex is reading the evidence…"
    : ask.data ? `${label} · ${formatDuration(ask.data.ms)} on ${ask.data.warehouse}` : d ? label : "Cortex, AI_COMPLETE, structured output";

  return (
    <Card wide tour={tour} icon={<Sparkles size={16} />} title="Why the agent gets this wrong" meta={meta} error={error}>
      <AnimatePresence mode="wait" initial={false}>
        {loading || (ask.isPending && !d) ? (
          // The diagnosis's own shape: the cause, its evidence, then the two boxes. Also
          // while Cortex writes the first one, which takes several seconds
          <motion.div key="sk" className="diagnosis" {...presence} exit={{ opacity: 0, transition: { duration: 0.12 } }}>
            <Sk w="86%" h={15} />
            <Waiting kind="lines" rows={3} />
            <div className="dx-row">
              <div><Sk w={90} h={9} /><div style={{ height: 8 }} /><Waiting kind="lines" rows={3} /></div>
              <div><Sk w={110} h={9} /><div style={{ height: 8 }} /><Waiting kind="lines" rows={3} /></div>
            </div>
          </motion.div>
        ) : d ? (
          <motion.div key={`d-${d.root_cause}`} className="diagnosis" variants={rise} {...presence}>
            {/* A small yes when a fresh answer lands */}
            <motion.div animate={ask.isSuccess ? nod : undefined}>
              <p className="root"><b>{d.root_cause}</b> <span className={`conf ${d.confidence}`}>{d.confidence} confidence</span></p>
              <ul className="evidence">{d.evidence.map((e, i) => <li key={i}>{e}</li>)}</ul>
              <div className="dx-row">
                <div>
                  <h4><Wrench size={13} /> Fix the agent</h4>
                  <p>{d.agent_fix}</p>
                </div>
                <div>
                  <h4>Tell the customer</h4>
                  <p className="message">{message ?? <Template text={d.customer_message} />}</p>
                </div>
              </div>
            </motion.div>
            <button className="ghost small-btn" disabled={ask.isPending} onClick={() => ask.mutate(true)}>
              <RefreshCw size={13} /> {ask.isPending ? "Asking Cortex…" : "Ask again"}
            </button>
          </motion.div>
        ) : (
          <motion.div key="ask" variants={rise} {...presence} className="stack" style={{ alignItems: "flex-start" }}>
            <p className="muted small" style={{ margin: 0 }}>
              Cortex reads the ledger's finding and a few of this issue's cases, then names the cause, cites the evidence,
              says what to change in the agent, and drafts what to tell customers. Once per issue.
            </p>
            {/* Remount on each failure so the shake replays */}
            <motion.span key={ask.failureCount} animate={ask.isError ? shake : undefined}>
              <motion.button className="primary" variants={landing} whileHover={{ y: -1 }} whileTap={{ scale: 0.96 }}
                             disabled={ask.isPending} onClick={() => ask.mutate(false)}>
                <Sparkles size={16} /> {ask.isPending ? "Diagnosing…" : "Diagnose this issue"}
              </motion.button>
            </motion.span>
            {ask.error && <p className="error">{ask.error.message}</p>}
          </motion.div>
        )}
      </AnimatePresence>
    </Card>
  );
}
