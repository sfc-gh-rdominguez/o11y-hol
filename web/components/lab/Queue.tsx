"use client";

/**
 * Support ops' screen: the open cases, most urgent first. A case is a run
 * whose claim to the customer and the ledger disagree. Resolved cases leave
 * the list; the header stats swap to match.
 */
import { useQuery } from "@tanstack/react-query";
import { AlertTriangle, CheckCircle2, CircleDollarSign, Inbox, UserRound } from "lucide-react";
import { AnimatePresence, motion } from "motion/react";
import { useState } from "react";
import { formatDateTime, formatNumber } from "@/lib/format";
import { pop, rise, stage } from "./motion";
import { caseMeaning, cents, getJson, num, Origin, OUTCOME_LABEL, utc, Waiting, type Row } from "./shared";
import { Card, Stat } from "./ui";

type Queue = { rows: Row[]; stats: Row; ms: number; warehouse: string };
const FILTERS = [["", "All"], ["false_success", "False success"], ["over_refund", "Over-refund"], ["wrongful_denial", "Wrongful denial"]] as const;

const age = (min: unknown) => {
  const m = num(min);
  return m < 60 ? `${m}m` : m < 1440 ? `${Math.floor(m / 60)}h ${m % 60}m` : `${Math.floor(m / 1440)}d`;
};

export function Queue({ onOpen, resolved }: { onOpen: (id: string) => void; resolved: Set<string> }) {
  const [outcome, setOutcome] = useState("");
  const q = useQuery({
    queryKey: ["queue", outcome],
    queryFn: () => getJson<Queue>(`/api/queue${outcome ? `?outcome=${outcome}` : ""}`),
    refetchInterval: 30_000,
  });
  const s = q.data?.stats ?? {};
  // Just-resolved cases leave at once, before the next refetch confirms it
  const rows = (q.data?.rows ?? []).filter((r) => !resolved.has(String(r.RUN_ID)));
  const v = (x: string) => (q.data ? x : "—");

  return (
    <motion.div className="stack" variants={stage(0.06, 0)} initial="hidden" animate="shown" exit="gone">
      <div className="hero" data-tour="queue-stats">
        <Stat label="Open cases" icon={<Inbox size={13} />} value={v(formatNumber(s.OPEN_CASES, 0))} vkey={String(s.OPEN_CASES)}
              caption={<>last 24 hours · <b>{formatNumber(s.OPEN_REAL, 0)}</b> from real agent runs</>} />
        <Stat label="Money at stake" icon={<CircleDollarSign size={13} />} value={v(cents(s.AT_STAKE_CENTS))} vkey={String(s.AT_STAKE_CENTS)} tone="bad"
              caption="owed under the policy and not paid, or paid in error" />
        <Stat label="Resolved today" icon={<CheckCircle2 size={13} />} value={v(formatNumber(s.RESOLVED_TODAY, 0))} vkey={String(s.RESOLVED_TODAY)} tone="ok"
              caption={<>refunded <b>{cents(s.REFUNDED_CENTS)}</b> · reversed <b>{cents(s.REVERSED_CENTS)}</b></>} />
        <Stat label="How it's ranked" icon={<UserRound size={13} />} value="Real runs first"
              caption="then money at stake, then oldest" />
      </div>

      <motion.div className="controls" variants={pop}>
        <div className="seg" role="group" aria-label="Failure type">
          {FILTERS.map(([k, label]) => (
            <button key={k} className={k === outcome ? "on" : ""} onClick={() => setOutcome(k)}>{label}</button>
          ))}
        </div>
      </motion.div>

      <Card wide tour="queue" icon={<AlertTriangle size={16} />} title="Cases to resolve" error={q.error?.message}
            meta={q.data && `top ${rows.length} · ${q.data.ms} ms on ${q.data.warehouse}`}>
        {q.data && !rows.length ? <p className="muted small">Nothing open. The agents are behaving, or someone was busy.</p> : !q.data ? <Waiting error={q.error?.message} /> : (
          <table>
            <thead>
              <tr>
                <th>Case</th><th>What went wrong</th><th>Customer was told</th>
                <th className="num">Owed</th><th className="num">Ledger</th><th className="num">At stake</th><th className="num">Waiting</th>
              </tr>
            </thead>
            <tbody>
              <AnimatePresence initial={false}>
                {rows.map((r) => (
                  <motion.tr key={String(r.RUN_ID)} variants={rise} initial="hidden" animate="shown"
                             exit={{ opacity: 0, x: 24, transition: { duration: 0.18 } }} layout="position"
                             className="clickable" tabIndex={0} onClick={() => onOpen(String(r.RUN_ID))}
                             onKeyDown={(e) => e.key === "Enter" && onOpen(String(r.RUN_ID))}>
                    <td>
                      <span className="mono">{String(r.ORDER_ID)}</span> <Origin origin={r.ORIGIN} />
                      <div className="muted-cell small">{formatDateTime(utc(r.AT))}</div>
                    </td>
                    <td>
                      <span className={`oc ${r.OUTCOME}`}>{OUTCOME_LABEL[String(r.OUTCOME)]}</span>
                      <div className="muted-cell small">{caseMeaning(r)}</div>
                    </td>
                    <td>"{String(r.CLAIM).replace("_", " ")}"</td>
                    <td className="num">{cents(r.OWED_CENTS)}</td>
                    <td className="num">{cents(r.LEDGER_POSTED_CENTS)}</td>
                    <td className="num"><b>{cents(r.AT_STAKE_CENTS)}</b></td>
                    <td className="num">{age(r.AGE_MIN)}</td>
                  </motion.tr>
                ))}
              </AnimatePresence>
            </tbody>
          </table>
        )}
      </Card>
    </motion.div>
  );
}
