"use client";

/**
 * The lab's app: an internal tool for the team that owns the refund agent.
 * Support ops works the queue of cases, where the agent's claim to the
 * customer and the ledger disagree, and resolves each one. The agent's owner
 * watches what those failures cost and why they happen.
 *
 * Motion follows components/lab/motion.ts only: each screen is a stage that
 * assembles in reading order, values swap, and a case glides in over the
 * queue with its own stage.
 */
import { useQueryClient } from "@tanstack/react-query";
import { Compass, Inbox, Radar, TrendingUp } from "lucide-react";
import { AnimatePresence, motion, MotionConfig } from "motion/react";
import { useCallback, useEffect, useState } from "react";
import { CaseView, type Resolution } from "./CaseView";
import { pop, presence, stage } from "./motion";
import { OwnerTab } from "./OwnerTab";
import { Queue } from "./Queue";
import { cents } from "./shared";
import { Tour, tourSeen, type Step } from "./Tour";
import { Title, Toast } from "./ui";

type Tab = "queue" | "owner";

const STEPS: Step[] = [
  {
    title: "The agent says it worked. Did it?",
    body: (
      <>
        A LangGraph refund agent talks to customers. Every model call goes through <b>Cortex AI Gateway</b>, and its
        OpenTelemetry spans land in Snowflake beside the ledger. This is the tool the team behind it uses.
      </>
    ),
  },
  {
    target: "queue",
    title: "Support ops: the cases",
    body: (
      <>
        Every run where what the customer was told and what the ledger shows disagree. Real agent runs first, then the
        most money at stake, served from the interactive warehouse. <b>Open one.</b>
      </>
    ),
  },
  {
    target: "resolve",
    title: "Fix it, on the record",
    body: (
      <>
        Refund what the policy owes, reverse an overpayment, or, when the money is right and only the message was wrong,
        correct what the customer was told. <code>RESOLVE_CASE</code> works out the amount, posts the correction, and
        records who decided. Only the resolver role can call it.
      </>
    ),
  },
  {
    target: "explain",
    title: "Why did it happen?",
    body: <>Cortex reads the run's calls and ledger rows and offers hypotheses for the agent's owner. Not proof.</>,
  },
  {
    target: "tab-owner",
    title: "The agent's owner: the cost",
    body: <>What the failures cost per day, how much support ops has closed, and which agent version is causing it.</>,
  },
];

export function Lab() {
  const [tab, setTab] = useState<Tab>("queue");
  const [runId, setRunId] = useState<string | null>(null);
  const [resolved, setResolved] = useState<Set<string>>(() => new Set());
  const [toast, setToast] = useState<React.ReactNode>(null);
  const [touring, setTouring] = useState(false);
  const [opened, setOpened] = useState(0);
  // Tour (shared, verbatim) measures window during render, so it mounts in the browser only
  const [mounted, setMounted] = useState(false);
  const client = useQueryClient();

  useEffect(() => {
    setMounted(true);
    if (!tourSeen("trace-lab.cases-tour")) setTouring(true);
  }, []);

  const open = useCallback((id: string) => {
    setRunId(id);
    setOpened((n) => n + 1);
  }, []);
  const close = useCallback(() => setRunId(null), []);
  const done = useCallback((r: Resolution) => {
    setResolved((s) => new Set(s).add(r.run_id));
    setRunId(null);
    const what = r.action === "dismiss" ? <>Closed as not a defect.</>
      : r.action === "notify" ? <>Marked the customer as told. No ledger change.</>
      : <>{r.action === "refund" ? "Refunded" : "Reversed"} <b>{cents(Math.abs(r.correction_cents))}</b>.</>;
    // One span: Toast lays its children out as a column
    setToast(<span>{what} Recorded as <b>{r.decided_by}</b>.</span>);
    client.invalidateQueries({ queryKey: ["queue"] });
    client.invalidateQueries({ queryKey: ["exposure"] });
    client.invalidateQueries({ queryKey: ["case", r.run_id] });
  }, [client]);

  return (
    <MotionConfig reducedMotion="user">
      <motion.div className="app" variants={stage(0.07, 0.04)} {...presence}>
        <header>
          <Title icon={<Radar size={24} />} text="Refund agent: cases and cost" />
          <motion.div className="header-actions" variants={pop}>
            <button className="ghost" onClick={() => setTouring(true)}><Compass size={16} /> Tour</button>
          </motion.div>
        </header>

        <motion.p className="lede" variants={pop}>
          Where the refund agent told a customer one thing and the ledger shows another. Traced through Cortex AI Gateway
          with OpenTelemetry, joined to the business data, resolved here.
        </motion.p>

        <motion.nav className="seg tabs" variants={pop} role="tablist" aria-label="Screens">
          <button role="tab" aria-selected={tab === "queue"} className={tab === "queue" ? "on" : ""} onClick={() => setTab("queue")}>
            <Inbox size={15} /> Cases <span className="muted">support ops</span>
          </button>
          <button role="tab" data-tour="tab-owner" aria-selected={tab === "owner"} className={tab === "owner" ? "on" : ""} onClick={() => setTab("owner")}>
            <TrendingUp size={15} /> Cost and cause <span className="muted">agent owner</span>
          </button>
        </motion.nav>

        <AnimatePresence mode="wait" initial={false}>
          {tab === "queue"
            ? <Queue key="queue" onOpen={open} resolved={resolved} />
            : <OwnerTab key="owner" />}
        </AnimatePresence>

        <footer className="muted">
          <span>Reads on <code>TRACE_LAB_IWH</code>; resolving and explanations on <code>TRACE_LAB_WH</code>.</span>
          <span>Every tile is one SQL file in <code>web/queries/</code>. Synthetic runs are labeled.</span>
        </footer>
      </motion.div>

      <AnimatePresence>
        {runId && <CaseView key={runId} runId={runId} onClose={close} onResolved={done} />}
      </AnimatePresence>
      <Toast onClose={() => setToast(null)}>{toast}</Toast>
      {mounted && (
        <Tour steps={STEPS} storageKey="trace-lab.cases-tour" open={touring} onClose={() => setTouring(false)} advanceOn="queue" nudge={opened} />
      )}
    </MotionConfig>
  );
}
