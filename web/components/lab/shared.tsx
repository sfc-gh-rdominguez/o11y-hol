"use client";

/** What the lab's screens share: fetching, formatting, labels. */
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
export const VARIANT_NOTE: Record<string, string> = {
  swift: "posts the order total, not the amount asked",
  assured: "says refunded after any attempt",
  precise: "control: no planted flaw",
};
export const SOURCE_COLOR: Record<string, string> = { gateway: CTP.mauve, anthropic_sdk: CTP.sapphire, langgraph: CTP.green };

export function Waiting({ error }: { error?: string }) {
  return error ? <p className="error">{error}</p> : <p className="muted small">Loading…</p>;
}

export function Origin({ origin }: { origin: unknown }) {
  return origin === "agent"
    ? <span className="origin real">real run</span>
    : <span className="origin syn" title="Synthetic: the background producer">synthetic</span>;
}
