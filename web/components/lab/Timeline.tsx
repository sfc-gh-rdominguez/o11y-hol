"use client";

/**
 * What the agent did, as one timeline: every span from the three sources, with
 * the business rows folded into the steps they belong to. Hover or focus a
 * span for what happened there: the facts it fetched, the decision and its
 * reason, what the tool posted against what was asked, what the customer was
 * told. The spans it overlaps (its parent, its model calls) stay lit; the rest
 * dim.
 */
import { AnimatePresence, motion } from "motion/react";
import { useRef, useState } from "react";
import { createPortal } from "react-dom";
import { formatDuration, formatNumber } from "@/lib/format";
import { BASE, FAST, rise } from "./motion";
import { cents, num, OUTCOME_LABEL, SOURCE_COLOR, type Row } from "./shared";

type Payload = Record<string, unknown>;

const parse = (v: unknown): Payload => {
  if (v && typeof v === "object") return v as Payload;
  try { return JSON.parse(String(v ?? "{}")) as Payload; } catch { return {}; }
};

const SOURCE_NAME: Record<string, string> = { gateway: "Cortex AI Gateway", anthropic_sdk: "Anthropic SDK", langgraph: "LangGraph" };

/** A label and its value, one line of a span's card. */
function Fact({ k, children, bad }: { k: string; children: React.ReactNode; bad?: boolean }) {
  return <span className={`tl-fact ${bad ? "bad" : ""}`}><i>{k}</i><span>{children}</span></span>;
}

/** What a span's card says: the business side of the step, then the trace side. */
function Detail({ span: s, step, ledger, run }: { span: Row; step?: Payload; ledger: Row[]; run: Row }) {
  const name = String(s.SPAN_NAME);
  const trace = (
    <>
      {s.MODEL != null && <Fact k="Model">{String(s.MODEL)}</Fact>}
      {s.INPUT_TOKENS != null && <Fact k="Tokens">{formatNumber(s.INPUT_TOKENS, 0)} in · {formatNumber(s.OUTPUT_TOKENS, 0)} out</Fact>}
      {s.HTTP_STATUS != null && <Fact k="HTTP" bad={num(s.HTTP_STATUS) >= 400}>{String(s.HTTP_STATUS)}</Fact>}
      <Fact k="Took">{formatDuration(s.DURATION_MS)}</Fact>
    </>
  );
  let business: React.ReactNode = null;
  if (name.startsWith("refund.")) {
    business = (
      <>
        <Fact k="Agent">{String(run.VARIANT)} ({String(run.MODEL ?? "")})</Fact>
        <Fact k="Told customer">"{String(run.CLAIM).replace("_", " ")}"</Fact>
        <Fact k="Outcome" bad>{OUTCOME_LABEL[String(run.OUTCOME)]}</Fact>
      </>
    );
  } else if (name === "fetch_facts" && step) {
    business = (
      <>
        <Fact k="Order">{String(step.order_id)} · {String(step.request_id)}</Fact>
        <Fact k="Policy">{String(step.policy_version)}</Fact>
        <Fact k="Payment" bad={step.payment_status !== "settled"}>{String(step.payment_status)}</Fact>
      </>
    );
  } else if (name === "decide" && step) {
    business = (
      <>
        <Fact k="Decision" bad={step.decision === "deny" && run.EXPECTED_STATUS === "eligible"}>{String(step.decision)}</Fact>
        {step.reason != null && <span className="tl-quote">"{String(step.reason)}"</span>}
      </>
    );
  } else if (name === "refund_tool" && step) {
    const sent = num(step.amount_cents);
    const asked = step.requested_cents != null ? num(step.requested_cents) : num(run.REQUESTED_CENTS);
    const posted = ledger.reduce((t, l) => t + num(l.AMOUNT_CENTS), 0);
    business = (
      <>
        <Fact k="Asked">{cents(asked)}</Fact>
        <Fact k="Tool sent" bad={sent !== asked}>{cents(sent)}{sent !== asked ? "  ≠ asked" : ""}</Fact>
        <Fact k="Tool returned" bad={step.status !== "posted"}>{String(step.status)}</Fact>
        <Fact k="Ledger posted" bad={posted !== num(run.OWED_CENTS)}>{cents(posted)} · owed {cents(run.OWED_CENTS)}</Fact>
      </>
    );
  } else if (name === "respond" && step) {
    business = (
      <>
        <Fact k="Told customer" bad>"{String(step.claim).replace("_", " ")}"</Fact>
        <Fact k="Policy says">{String(run.EXPECTED_STATUS)} · owed {cents(run.OWED_CENTS)}</Fact>
      </>
    );
  }
  return (
    <>
      <b>{name}</b>
      <span className="tl-src">{SOURCE_NAME[String(s.SOURCE)] ?? String(s.SOURCE)}</span>
      {business && <span className="tl-facts">{business}</span>}
      <span className="tl-facts trace">{trace}</span>
    </>
  );
}

export function Timeline({ spans, business, run }: { spans: Row[]; business: Row[]; run: Row }) {
  // The hovered span, and where its card goes: beside its bar, so the other spans stay in view
  const [hover, setHover] = useState<{ i: number; x: number; y: number; side: "right" | "left" } | null>(null);
  const bars = useRef<(HTMLElement | null)[]>([]);
  const total = Math.max(1, ...spans.map((s) => num(s.OFFSET_MS) + num(s.DURATION_MS)));
  // Each step's business row (REFUND_EVENTS, by step name), and the agent's own ledger postings
  const steps = new Map(business.filter((b) => b.KIND === "event").map((b) => [String(b.NAME), parse(b.PAYLOAD)]));
  const ledger = business.filter((b) => b.KIND === "ledger");
  const stepOf = (s: Row) => (s.SOURCE === "langgraph" ? steps.get(String(s.SPAN_NAME)) : undefined);
  const hasBusiness = (s: Row) => !!stepOf(s) || String(s.SPAN_NAME).startsWith("refund.");

  // Spans that overlap the hovered one in time: its parent, its children, its model calls
  const span = (s: Row) => [num(s.OFFSET_MS), num(s.OFFSET_MS) + num(s.DURATION_MS)];
  const related = (i: number) => {
    if (!hover) return true;
    const [a0, a1] = span(spans[hover.i]);
    const [b0, b1] = span(spans[i]);
    return (b0 < a1 && a0 < b1) || (b0 === a0 && b1 === a1);
  };
  const show = (i: number) => {
    const r = bars.current[i]?.getBoundingClientRect();
    if (!r) return;
    // Right of the bar when there's room for the card (360px), else left of it
    const right = r.right + 12 + 360 < window.innerWidth;
    setHover({ i, x: right ? r.right + 12 : r.left - 12, y: r.top + r.height / 2, side: right ? "right" : "left" });
  };

  if (!spans.length) return <p className="muted small">No spans for this run.</p>;
  const h = hover ? spans[hover.i] : null;
  return (
    <div className={`timeline ${hover ? "hovering" : ""}`} onMouseLeave={() => setHover(null)}>
      {spans.map((s, i) => (
        // The entrance animation owns the row's opacity, so dimming goes on the inner row
        <motion.div key={i} variants={rise}>
          <div className={`tl-row ${hover && !related(i) ? "dim" : ""} ${hover?.i === i ? "on" : ""}`}
               tabIndex={0} onMouseEnter={() => show(i)} onFocus={() => show(i)} onBlur={() => setHover(null)}
               aria-label={`${String(s.SPAN_NAME)}, ${formatDuration(s.DURATION_MS)}`}>
          <span className={`src ${s.SOURCE}`}>{String(s.SOURCE).replace("_", " ")}</span>
          <span className="tl-name" title={String(s.SPAN_NAME)}>
            {hasBusiness(s) && <i className="tl-mark" aria-hidden />}
            {String(s.SPAN_NAME)}{s.HTTP_STATUS != null ? ` · ${s.HTTP_STATUS}` : ""}
          </span>
          <span className="tl-track">
            <motion.i ref={(el) => { bars.current[i] = el; }}
                      style={{ left: `${(num(s.OFFSET_MS) / total) * 100}%`, background: SOURCE_COLOR[String(s.SOURCE)] }}
                      initial={{ width: 0 }} animate={{ width: `${(num(s.DURATION_MS) / total) * 100}%`, transition: BASE }} />
          </span>
          <span className="num mono">{formatDuration(s.DURATION_MS)}</span>
          </div>
        </motion.div>
      ))}
      {typeof document !== "undefined" && createPortal(
        <AnimatePresence>
          {hover && h && (
            <motion.span key={hover.i} role="tooltip" className={`tip tl-card ${hover.side}`} style={{ left: hover.x, top: hover.y }}
                         initial={{ opacity: 0, x: hover.side === "right" ? -4 : 4 }} animate={{ opacity: 1, x: 0, transition: FAST }}
                         exit={{ opacity: 0, transition: FAST }}>
              <Detail span={h} step={stepOf(h)} ledger={ledger} run={run} />
            </motion.span>
          )}
        </AnimatePresence>,
        document.body,
      )}
    </div>
  );
}
