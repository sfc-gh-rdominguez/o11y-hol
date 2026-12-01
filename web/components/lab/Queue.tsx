"use client";

/**
 * Support ops' screen. The queue is issues: cases with the same cause, a
 * handful instead of thousands. An issue (?issue=) leads with its cause, the
 * diagnosis and the one action; below, the customers it affected, one row per
 * order (the producer replays the same orders, so 2,500 runs are ~12 orders).
 * Opening an order opens its latest case (?case=).
 */
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { AlertTriangle, ArrowLeft, CheckCircle2, ChevronLeft, ChevronRight, CircleDollarSign, Inbox, Layers, RotateCw, Zap } from "lucide-react";
import { AnimatePresence, motion } from "motion/react";
import { useState } from "react";
import { actionsFor, ISSUE_TITLE, noteFrom, type Action } from "@/lib/cases";
import { formatDateTime, formatNumber } from "@/lib/format";
import { useDiagnosis, DiagnosisCard } from "./Diagnosis";
import { button as landing, pop, presence, rise, shake, stage } from "./motion";
import { ACTION, cents, FixIcon, getJson, num, postJson, Sk, usePlace, utc, Waiting, type Row } from "./shared";
import { Card, Stat, Swap } from "./ui";

type Issues = { rows: Row[]; stats: Row; ms: number; warehouse: string };
type Page = { rows: Row[]; page: number; pageSize: number; total: number; runs: number; ms: number; warehouse: string };
export type BulkResult = { action: Action; resolved: number; correction_cents: number; remaining: number; decided_by: string };


const age = (min: unknown) => {
  const m = num(min);
  return m < 60 ? `${m}m` : m < 1440 ? `${Math.floor(m / 60)}h ${m % 60}m` : `${Math.floor(m / 1440)}d`;
};

export function Queue({ onOpen, onIssue, onBulk, canResolve }: {
  onOpen: (id: string) => void; onIssue: () => void; onBulk: (r: BulkResult) => void; canResolve: boolean;
}) {
  // The issue and page live in the URL (usePlace): Back returns to the issue list
  const { issue: sig, go } = usePlace();
  const pick = (s: string) => { go({ issue: s, page: undefined }); onIssue(); };
  const issues = useQuery({ queryKey: ["issues"], queryFn: () => getJson<Issues>("/api/issues"), refetchInterval: 30_000 });
  const s = issues.data?.stats ?? {};
  // Until the numbers arrive, bars where they'll be; Stat's vkey swaps them in
  const ready = !!issues.data;
  const v = (x: string, w = 72) => (ready ? x : <Sk w={w} h={26} />);
  const c = (x: React.ReactNode) => (ready ? x : <Sk w="70%" h={10} />);
  const issue = issues.data?.rows.find((r) => r.SIGNATURE === sig);

  return (
    <motion.div className="stack" variants={stage(0.06, 0)} initial="hidden" animate="shown" exit="gone">
      <div className="hero" data-tour="queue-stats">
        <Stat label="Issues" icon={<Layers size={13} />} value={v(formatNumber(s.ISSUES, 0))} vkey={String(s.ISSUES)}
              caption={c("causes behind the open cases")} />
        <Stat label="Open cases" icon={<Inbox size={13} />} value={v(formatNumber(s.OPEN_CASES, 0))} vkey={String(s.OPEN_CASES)}
              caption={c("runs in the last 24 hours")} />
        <Stat label="Money at stake" icon={<CircleDollarSign size={13} />} value={v(cents(s.AT_STAKE_CENTS), 150)} vkey={String(s.AT_STAKE_CENTS)} tone="bad"
              caption={c("owed under the policy and not paid, or paid in error")} />
        <Stat label="Resolved today" icon={<CheckCircle2 size={13} />} value={v(formatNumber(s.RESOLVED_TODAY, 0))} vkey={String(s.RESOLVED_TODAY)} tone="ok"
              caption={c(<>refunded <b>{cents(s.REFUNDED_CENTS)}</b> · reversed <b>{cents(s.REVERSED_CENTS)}</b></>)} />
      </div>

      {sig && (
        <motion.div className="controls" variants={pop}>
          <button className="ghost" onClick={() => go({ issue: undefined, page: undefined })}><ArrowLeft size={15} /> All issues</button>
        </motion.div>
      )}

      <AnimatePresence mode="wait" initial={false}>
        {sig && issues.data && !issue ? (
          // The issue has nothing open: every case was resolved and none has come in since
          <motion.div key="clear" variants={rise} {...presence}>
            <Card wide icon={<CheckCircle2 size={16} />} title="Nothing open in this issue">
              <div className="resolve-row">
                <p className="muted small" style={{ margin: 0 }}>
                  Every case was resolved, and the agent hasn't made this mistake since. If it does, the issue comes back.
                </p>
                <button className="ghost" onClick={() => go({ issue: undefined, page: undefined })}><ArrowLeft size={15} /> All issues</button>
              </div>
            </Card>
          </motion.div>
        ) : sig ? (
          <IssueView key={sig} sig={sig} issue={issue} onOpen={onOpen} canResolve={canResolve}
                     onBulk={(r) => { onBulk(r); if (r.remaining === 0) go({ issue: undefined, page: undefined }, "replace"); }} />
        ) : (
          <motion.div key="list" variants={rise} {...presence}>
            <IssueList data={issues.data} error={issues.error?.message} onPick={pick} />
          </motion.div>
        )}
      </AnimatePresence>
    </motion.div>
  );
}

/**
 * An issue that was resolved and came back: resolving clears its cases, but
 * the agent keeps making the mistake until someone fixes the agent.
 */
function Recurring({ issue: r, long = false }: { issue: Row; long?: boolean }) {
  if (!r.LAST_RESOLVED_AT) return null;
  const when = new Date(utc(r.LAST_RESOLVED_AT)).toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
  return (
    <div className={`recurring ${long ? "long" : ""}`}>
      <RotateCw size={12} aria-hidden />
      <span>
        {String(r.LAST_RESOLVED_BY)} resolved {formatNumber(r.LAST_RESOLVED_CASES, 0)} at {when};{" "}
        <b>{formatNumber(r.NEW_SINCE, 0)} new since</b>
        {long ? <>. Resolving clears the cases, not the cause: the agent keeps doing this until it's changed. See <i>Fix the agent</i> below.</> : ": the agent still does this"}
      </span>
    </div>
  );
}

function IssueList({ data, error, onPick }: { data?: Issues; error?: string; onPick: (sig: string) => void }) {
  return (
    <Card wide tour="queue" icon={<AlertTriangle size={16} />} title="Issues to resolve" error={error}
          meta={data && `${data.rows.length} issues · ${data.ms} ms on ${data.warehouse}`}>
      {data && !data.rows.length ? <p className="muted small">Nothing open. The agents are behaving, or someone was busy.</p> : !data ? <Waiting error={error} rows={5} cols={5} /> : (
        <table>
          <thead>
            <tr><th>Issue</th><th className="num">Fix</th><th className="num">Cases</th><th className="num">At stake</th><th className="num">Last seen</th></tr>
          </thead>
          <tbody>
            {data.rows.map((r) => (
              <motion.tr key={String(r.SIGNATURE)} variants={rise} className="clickable" tabIndex={0}
                         onClick={() => onPick(String(r.SIGNATURE))} onKeyDown={(e) => e.key === "Enter" && onPick(String(r.SIGNATURE))}>
                <td>
                  <b>{ISSUE_TITLE[String(r.FINDING_KEY)] ?? String(r.FINDING_KEY)}</b>
                  {/* The variant tells apart issues with the same title, such as the three kinds of wrongful denial */}
                  <div className="muted-cell small">
                    <span className="variant">{String(r.VARIANT)}</span> · {r.ROOT_CAUSE ? String(r.ROOT_CAUSE) : `e.g. ${String(r.LATEST_FINDING)}`}
                  </div>
                  <Recurring issue={r} />
                </td>
                <td className="num"><FixIcon fix={r.FIX} /></td>
                <td className="num">
                  <b><Swap k={String(r.CASES)}>{formatNumber(r.CASES, 0)}</Swap></b>
                </td>
                <td className="num"><b><Swap k={String(r.AT_STAKE_CENTS)}>{cents(r.AT_STAKE_CENTS)}</Swap></b></td>
                <td className="num muted-cell">{formatDateTime(utc(r.LAST_AT))}</td>
              </motion.tr>
            ))}
          </tbody>
        </table>
      )}
    </Card>
  );
}

function IssueView({ sig, issue, onOpen, onBulk, canResolve }: {
  sig: string; issue?: Row; onOpen: (id: string) => void; onBulk: (r: BulkResult) => void; canResolve: boolean;
}) {
  const { page, go } = usePlace();
  const setPage = (p: number) => go({ page: p > 1 ? String(p) : undefined }, "replace");
  const orders = useQuery({
    queryKey: ["issue-cases", sig, page],
    queryFn: () => getJson<Page>(`/api/issues/${sig}/cases?page=${page}`),
    refetchInterval: 30_000,
    placeholderData: (prev) => prev,
  });
  const total = orders.data?.total ?? 0;
  const size = orders.data?.pageSize ?? 25;
  const last = Math.max(1, Math.ceil(total / size));

  return (
    <motion.div className="stack" variants={stage(0.06, 0)} {...presence}>
      <motion.div variants={pop}>
        <h2 className="issue-title">{issue ? ISSUE_TITLE[String(issue.FINDING_KEY)] : <Sk w={420} h={20} />}</h2>
        {!issue && <p style={{ margin: "8px 0 0" }}><Sk w={560} h={10} /></p>}
        {issue && (
          <p className="muted small" style={{ margin: "4px 0 0" }}>
            {String(issue.VARIANT)} ({String(issue.MODEL ?? "")}) · {cents(issue.AT_STAKE_CENTS)} at stake across{" "}
            {formatNumber(issue.CASES, 0)} runs{orders.data ? <> for {formatNumber(total, 0)} customers</> : null} · fix: {ACTION[issue.FIX as Action]?.short}
          </p>
        )}
      </motion.div>

      {issue && <motion.div variants={pop}><Recurring issue={issue} long /></motion.div>}
      <DiagnosisCard sig={sig} tour="diagnosis" />
      {issue && canResolve && <BulkResolve sig={sig} issue={issue} customers={orders.data?.total} onDone={onBulk} />}

      <Card wide icon={<Inbox size={16} />} title="Customers affected" error={orders.error?.message}
            meta={orders.data && (total
              ? `${formatNumber(total, 0)} orders, ${formatNumber(orders.data.runs, 0)} runs · ${orders.data.ms} ms on ${orders.data.warehouse}`
              : "none open")}>
        {!orders.data ? <Waiting error={orders.error?.message} rows={6} cols={6} /> : (
          <>
            <AnimatePresence mode="wait" initial={false}>
              <motion.table key={page} variants={stage(0.02, 0)} {...presence}>
                <thead>
                  <tr><th>Order</th><th>What the ledger shows</th><th className="num">Runs</th><th className="num">Owed</th><th className="num">At stake</th><th className="num">Last run</th></tr>
                </thead>
                <tbody>
                  {orders.data.rows.map((r) => (
                    <motion.tr key={String(r.ORDER_ID)} variants={rise} className="clickable" tabIndex={0}
                               onClick={() => onOpen(String(r.OPEN_RUN_ID))} onKeyDown={(e) => e.key === "Enter" && onOpen(String(r.OPEN_RUN_ID))}>
                      <td><span className="mono"><b>{String(r.ORDER_ID)}</b></span></td>
                      <td className="small">{String(r.FINDING)}</td>
                      <td className="num">{formatNumber(r.RUNS, 0)}</td>
                      <td className="num">{cents(r.OWED_CENTS)}</td>
                      <td className="num"><b>{cents(r.AT_STAKE_CENTS)}</b></td>
                      <td className="num muted-cell">{age(r.AGE_MIN)} ago</td>
                    </motion.tr>
                  ))}
                </tbody>
              </motion.table>
            </AnimatePresence>
            {last > 1 && (
              <div className="pager">
                <button className="ghost" disabled={page <= 1} onClick={() => setPage(page - 1)}><ChevronLeft size={15} /> Prev</button>
                <span className="muted small">page <Swap k={page}>{page}</Swap> of {formatNumber(last, 0)}</span>
                <button className="ghost" disabled={page >= last} onClick={() => setPage(page + 1)}>Next <ChevronRight size={15} /></button>
              </div>
            )}
          </>
        )}
      </Card>
    </motion.div>
  );
}

/** Resolve the issue's open cases with the diagnosis's recommendation, after one confirm. */
function BulkResolve({ sig, issue, customers, onDone }: { sig: string; issue: Row; customers?: number; onDone: (r: BulkResult) => void }) {
  const { diagnosis, loading } = useDiagnosis(sig);
  const [confirming, setConfirming] = useState(false);
  const client = useQueryClient();
  const action = actionsFor(String(issue.FIX))[0];
  const n = num(issue.CASES);
  const resolve = useMutation({
    mutationFn: () => postJson<BulkResult>(`/api/issues/${sig}/resolve`, {
      action,
      // The procedure fills {order_id}, {requested}, {correction} and {final} per case
      note: diagnosis ? noteFrom(diagnosis, diagnosis.customer_message) : "",
    }),
    onSuccess: (r) => {
      setConfirming(false);
      client.invalidateQueries({ queryKey: ["issue-cases", sig] });
      onDone(r);
    },
  });

  return (
    <Card wide tour="bulk" icon={<Zap size={16} />} title="Resolve the issue"
          meta={loading ? <Sk w={260} h={10} /> : diagnosis ? "through RESOLVE_ISSUE · one decision and correction per case, in your name" : "diagnose it first"}>
      <AnimatePresence mode="wait" initial={false}>
        {!confirming ? (
          <motion.div key="offer" variants={rise} {...presence} className="resolve-row">
            <motion.button className="primary" variants={landing} whileHover={{ y: -1 }} whileTap={{ scale: 0.96 }}
                           disabled={!diagnosis} onClick={() => setConfirming(true)}>
              <Zap size={16} /> Apply the recommendation
            </motion.button>
            <span className="muted small">
              {ACTION[action].short} on all {formatNumber(n, 0)} open runs
              {customers ? `, for ${formatNumber(customers, 0)} customers,` : ""} and send each the drafted message
            </span>
          </motion.div>
        ) : (
          <motion.div key="confirm" variants={rise} {...presence} className="stack resolve">
            <p style={{ margin: 0 }}>
              {ACTION[action].short[0].toUpperCase() + ACTION[action].short.slice(1)} on <b>{formatNumber(n, 0)}</b> cases
              {action === "refund" || action === "reverse" ? ", each for its own amount" : ", with no ledger change"}.
              Each gets a decision with the root cause and its customer's message, in your name.
            </p>
            <div className="resolve-row">
              {/* Remount on each failure so the shake replays */}
              <motion.span key={resolve.failureCount} animate={resolve.isError ? shake : undefined}>
                <motion.button className="primary" variants={landing} whileTap={{ scale: 0.96 }}
                               disabled={resolve.isPending} onClick={() => resolve.mutate()}>
                  <CheckCircle2 size={16} /> {resolve.isPending ? "Resolving…" : "Confirm"}
                </motion.button>
              </motion.span>
              <button className="ghost" disabled={resolve.isPending} onClick={() => setConfirming(false)}>Cancel</button>
            </div>
            {resolve.error && <p className="error">{resolve.error.message}</p>}
          </motion.div>
        )}
      </AnimatePresence>
    </Card>
  );
}
