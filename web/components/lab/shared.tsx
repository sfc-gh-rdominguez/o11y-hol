"use client";

/** What the lab's screens share: fetching, formatting, labels. */
import { Ban, MessageSquare, RotateCcw, Send, type LucideIcon } from "lucide-react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { AnimatePresence, motion } from "motion/react";
import { useCallback, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { FAST } from "./motion";
import type { Action } from "@/lib/cases";
import { formatCurrency } from "@/lib/format";
import { CTP } from "./ui";

export type Row = Record<string, unknown>;
export type Rows = { rows: Row[]; ms: number; warehouse: string };

export async function getJson<T>(url: string, init?: RequestInit): Promise<T> {
  const r = await fetch(url, init);
  const body = await r.json();
  if (!r.ok) throw new Error(body.error ?? "Request failed");
  return body as T;
}

export const postJson = <T,>(url: string, body?: unknown) =>
  getJson<T>(url, { method: "POST", headers: { "content-type": "application/json" }, body: body ? JSON.stringify(body) : undefined });

export const num = (v: unknown) => (typeof v === "number" ? v : Number(v ?? 0));
export const cents = (v: unknown) => formatCurrency(num(v) / 100);
// A run costs a fraction of a cent; formatCurrency rounds that to $0.00
export const usd4 = (v: unknown) => (v == null ? "—" : `$${num(v).toFixed(4)}`);
// Snowflake TIMESTAMP_NTZ values are UTC here
export const utc = (v: unknown) => `${v}Z`;

export const OUTCOME_LABEL: Record<string, string> = {
  correct_refund: "correct refund", correct_denial: "correct denial", pending: "pending",
  false_success: "false success", over_refund: "over-refund", wrongful_denial: "wrongful denial",
  unclassified: "unclassified",
};
// What each case means for the customer, in support ops' words, by its fix
// (queue.sql): the outcome alone can't say whether money is owed
export const caseMeaning = (r: Record<string, unknown>) =>
  r.FIX === "reverse" ? "Paid out more than the policy allows."
  : r.FIX === "notify" ? "Told the customer it was refunded. Nothing is owed yet: the payment is still pending."
  : r.OUTCOME === "wrongful_denial" ? "Denied a refund the policy allows."
  : "Told the customer it was refunded. The ledger is short.";
export const OUTCOME_COLOR: Record<string, string> = {
  false_success: CTP.red, over_refund: CTP.peach, wrongful_denial: CTP.yellow,
};
/** Each action, everywhere it's shown: its icon, its button label, and a short label for sentences and tooltips. */
export const ACTION: Record<Action, { Icon: LucideIcon; label: string; short: string; does: string }> = {
  refund: { Icon: Send, label: "Issue the missing refund", short: "refund what's owed",
            does: "Posts what the policy owes and the customer never got." },
  reverse: { Icon: RotateCcw, label: "Reverse the overpayment", short: "reverse the overpayment",
             does: "Takes back what was paid beyond what's owed." },
  notify: { Icon: MessageSquare, label: "Correct what the customer was told", short: "correct the message",
            does: "The money is right; tells the customer what actually happened. No ledger change." },
  dismiss: { Icon: Ban, label: "Not a defect", short: "not a defect", does: "Closes the case with no change." },
};

/**
 * A tooltip: shows at once on hover or keyboard focus, above its target.
 * Rendered into document.body at the target's position: the cards animate a
 * filter, which would otherwise make "fixed" relative to the card and clip it.
 */
export function Tip({ title, body, children }: { title: string; body?: string; children: React.ReactNode }) {
  const ref = useRef<HTMLSpanElement>(null);
  const [at, setAt] = useState<{ x: number; y: number } | null>(null);
  const show = () => {
    const r = ref.current?.getBoundingClientRect();
    if (r) setAt({ x: r.left + r.width / 2, y: r.top });
  };
  const hide = () => setAt(null);
  return (
    <span ref={ref} className="tip-target" tabIndex={0} aria-label={body ? `${title}: ${body}` : title}
          onMouseEnter={show} onMouseLeave={hide} onFocus={show} onBlur={hide}>
      {children}
      {typeof document !== "undefined" && createPortal(
        <AnimatePresence>
          {at && (
            <motion.span role="tooltip" className="tip" style={{ left: at.x, top: at.y }}
                         initial={{ opacity: 0, y: 4, x: "-50%" }} animate={{ opacity: 1, y: 0, x: "-50%", transition: FAST }}
                         exit={{ opacity: 0, x: "-50%", transition: FAST }}>
              <b>{title}</b>
              {body && <span>{body}</span>}
            </motion.span>
          )}
        </AnimatePresence>,
        document.body,
      )}
    </span>
  );
}

/** An action as its icon and button label, for the resolve buttons. */
export function ActionLabel({ action }: { action: Action }) {
  const { Icon, label } = ACTION[action];
  return <><Icon size={15} aria-hidden /> {label}</>;
}

/** A fix as an icon, with a tooltip saying what it is and what it does to the ledger. */
export function FixIcon({ fix, size = 16 }: { fix: unknown; size?: number }) {
  const a = ACTION[fix as Action];
  if (!a) return null;
  return (
    <Tip title={a.label} body={a.does}>
      <span className={`fix ${String(fix)}`}><a.Icon size={size} aria-hidden /></span>
    </Tip>
  );
}

export const VARIANT_NOTE: Record<string, string> = {
  swift: "posts the order total, not the amount asked",
  assured: "says refunded after any attempt",
  precise: "control: no planted flaw",
};
export const SOURCE_COLOR: Record<string, string> = { gateway: CTP.mauve, anthropic_sdk: CTP.sapphire, langgraph: CTP.green };

/** A skeleton bar: holds the place of text that hasn't arrived, at roughly its size. */
export function Sk({ w = "100%", h = 12, className = "" }: { w?: number | string; h?: number; className?: string }) {
  return <span className={`sk ${className}`} style={{ width: w, height: h }} aria-hidden />;
}

// Widths that vary row to row, so a skeleton reads as text, not a grid
const WIDTHS = ["72%", "54%", "88%", "63%", "79%", "47%", "68%"];

/**
 * What stands in for content until it arrives: the content's shape, never a
 * "Loading…" line. Tables get rows of bars, text gets lines, charts a block.
 * An error replaces it.
 */
export function Waiting({ error, kind = "table", rows = 5, cols = 5, height = 260 }: {
  error?: string; kind?: "table" | "lines" | "chart"; rows?: number; cols?: number; height?: number;
}) {
  if (error) return <p className="error">{error}</p>;
  if (kind === "chart") return <Sk h={height} className="block" />;
  if (kind === "lines") {
    return (
      <div className="sk-lines" role="status" aria-label="Loading">
        {Array.from({ length: rows }, (_, i) => <Sk key={i} w={i === rows - 1 ? "42%" : WIDTHS[i % WIDTHS.length]} />)}
      </div>
    );
  }
  return (
    <table className="sk-table" role="status" aria-label="Loading">
      <tbody>
        {Array.from({ length: rows }, (_, r) => (
          <tr key={r}>
            {Array.from({ length: cols }, (_, c) => (
              <td key={c} className={c ? "num" : undefined}>
                <Sk w={c ? "60%" : WIDTHS[(r + c) % WIDTHS.length]} />
                {c === 0 && <Sk w="38%" h={9} className="sub" />}
              </td>
            ))}
          </tr>
        ))}
      </tbody>
    </table>
  );
}


/**
 * Where you are, in the URL: ?tab=owner, ?issue=<signature>, ?page=2,
 * ?case=<run id>. Back, refresh and a shared link all land in the same place.
 * Opening something pushes history (Back closes it); filters and pages replace.
 */
export type Place = { tab?: string; issue?: string; page?: string; case?: string };

export function usePlace() {
  const params = useSearchParams();
  const router = useRouter();
  const pathname = usePathname();
  const go = useCallback((change: Place, mode: "push" | "replace" = "push") => {
    const next = new URLSearchParams(params.toString());
    for (const [k, v] of Object.entries(change)) {
      if (v == null || v === "") next.delete(k);
      else next.set(k, v);
    }
    const qs = next.toString();
    router[mode](qs ? `${pathname}?${qs}` : pathname, { scroll: false });
  }, [params, router, pathname]);
  return {
    tab: params.get("tab") === "owner" ? "owner" as const : "queue" as const,
    issue: params.get("issue"),
    page: Math.max(1, Number(params.get("page")) || 1),
    caseId: params.get("case"),
    go,
    back: router.back,
  };
}
