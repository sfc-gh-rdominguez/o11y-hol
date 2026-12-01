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
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Compass, Inbox, Radar, TrendingUp } from "lucide-react";
import { AnimatePresence, motion, MotionConfig } from "motion/react";
import { useCallback, useEffect, useRef, useState } from "react";
import { CaseView, type Resolution } from "./CaseView";
import { pop, presence, stage } from "./motion";
import { OwnerTab } from "./OwnerTab";
import { Queue, type BulkResult } from "./Queue";
import { cents, getJson, usePlace } from "./shared";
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
    title: "Support ops: issues, not thousands of rows",
    body: (
      <>
        Every run where what the customer was told and what the ledger shows disagree, grouped by cause, most money at
        stake first, from the interactive warehouse. <b>Open one.</b>
      </>
    ),
  },
  {
    target: "diagnosis",
    title: "Why it happens, and what to do",
    body: (
      <>
        Cortex reads the ledger's finding and a few cases, then names the cause, cites the evidence, says what to change in
        the agent, and drafts the customer message: structured output, cached per issue. It never picks the fix; the
        money does.
      </>
    ),
  },
  {
    target: "bulk",
    title: "Resolve it, on the record",
    body: (
      <>
        Apply the recommendation to the issue's cases. <code>RESOLVE_ISSUE</code> works out each case's correction, posts
        it, fills in each customer's message, and records you as the decider. Or open one case and do it by hand.
      </>
    ),
  },
  {
    target: "tab-owner",
    title: "The agent's owner: the cost",
    body: <>What the failures cost per day, how much support ops has closed, and which agent version is causing it.</>,
  },
];

export function Lab() {
  // The tab and the open case live in the URL (usePlace)
  const place = usePlace();
  const { tab, caseId: runId, go, back } = place;
  // A case opened here pushed a history entry, so closing it steps back; one
  // that arrived in the URL (a shared link) closes in place instead
  const pushedCase = useRef(false);
  const closeCase = useCallback(() => {
    if (pushedCase.current) back();
    else go({ case: undefined }, "replace");
    pushedCase.current = false;
  }, [back, go]);
  const setTab = (t: Tab) => go({ tab: t === "owner" ? "owner" : undefined, issue: undefined, page: undefined, case: undefined });
  const [toast, setToast] = useState<React.ReactNode>(null);
  const [touring, setTouring] = useState(false);
  const [opened, setOpened] = useState(0);
  // Tour (shared, verbatim) measures window during render, so it mounts in the browser only
  const [mounted, setMounted] = useState(false);
  const client = useQueryClient();

  useEffect(() => {
    setMounted(true);
    if (!tourSeen("trace-lab.issues-tour")) setTouring(true);
  }, []);

  const open = useCallback((id: string) => {
    pushedCase.current = true;
    go({ case: id });
    setOpened((n) => n + 1);
  }, [go]);
  const close = closeCase;
  // Opening an issue moves the tour on, as opening a case does
  const nudge = useCallback(() => setOpened((n) => n + 1), []);
  // Who's using the app; only the resolver role sees actions (RESOLVE_CASE and RESOLVE_ISSUE enforce it)
  const me = useQuery({ queryKey: ["me"], queryFn: () => getJson<{ CAN_RESOLVE?: boolean }>("/api/me"), staleTime: Infinity });
  const refresh = useCallback(() => {
    for (const key of ["issues", "issue-cases", "exposure"]) client.invalidateQueries({ queryKey: [key] });
  }, [client]);
  const done = useCallback((r: Resolution) => {
    closeCase();
    const what = r.action === "dismiss" ? <>Closed as not a defect.</>
      : r.action === "notify" ? <>Marked the customer as told. No ledger change.</>
      : <>{r.action === "refund" ? "Refunded" : "Reversed"} <b>{cents(Math.abs(r.correction_cents))}</b>.</>;
    // One span: Toast lays its children out as a column
    setToast(<span>{what} Recorded as <b>{r.decided_by}</b>.</span>);
    client.invalidateQueries({ queryKey: ["case", r.run_id] });
    refresh();
  }, [client, refresh, closeCase]);
  const bulkDone = useCallback((r: BulkResult) => {
    const n = (x: number) => x.toLocaleString("en-US");
    const money = r.correction_cents > 0 ? <>, refunding <b>{cents(r.correction_cents)}</b></>
      : r.correction_cents < 0 ? <>, reversing <b>{cents(-r.correction_cents)}</b></> : null;
    setToast(
      <span>
        Resolved <b>{n(r.resolved)}</b> cases{money}. Recorded as <b>{r.decided_by}</b>.
        {r.remaining > 0 ? <> {n(r.remaining)} new cases came in meanwhile: the agent still does this.</> : null}
      </span>,
    );
    refresh();
  }, [refresh]);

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
            ? <Queue key="queue" onOpen={open} onIssue={nudge} onBulk={bulkDone} canResolve={me.data?.CAN_RESOLVE === true} />
            : <OwnerTab key="owner" />}
        </AnimatePresence>

        <footer className="muted">
          <span>Reads on <code>TRACE_LAB_IWH</code>; resolving and diagnoses on <code>TRACE_LAB_WH</code>.</span>
          <span>Every tile is one SQL file in <code>web/queries/</code>.</span>
        </footer>
      </motion.div>

      <AnimatePresence>
        {runId && <CaseView key={runId} runId={runId} onClose={close} onResolved={done} />}
      </AnimatePresence>
      <Toast onClose={() => setToast(null)}>{toast}</Toast>
      {mounted && (
        <Tour steps={STEPS} storageKey="trace-lab.issues-tour" open={touring} onClose={() => setTouring(false)} advanceOn="queue" nudge={opened} />
      )}
    </MotionConfig>
  );
}
