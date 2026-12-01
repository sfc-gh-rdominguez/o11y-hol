"use client";

/**
 * The agent owner's screen: what the agents cost the business over time, by
 * failure type, and how much of it support ops has closed. Below, the same
 * runs by agent version and by OTel source, for finding the cause.
 */
import { useQuery } from "@tanstack/react-query";
import { CircleDollarSign, Layers, ListChecks, Radar, TrendingUp } from "lucide-react";
import { motion } from "motion/react";
import { useMemo, useState } from "react";
import { Area, AreaChart, CartesianGrid, Legend, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import { CASE_OUTCOMES } from "@/lib/cases";
import { formatCompact, formatCurrency, formatDuration, formatNumber, formatPercent } from "@/lib/format";
import { pop, rise, stage } from "./motion";
import { cents, getJson, num, OUTCOME_COLOR, OUTCOME_LABEL, Sk, usd4, VARIANT_NOTE, Waiting, type Rows } from "./shared";
import { Card, CTP, Stat, Swap, tooltip } from "./ui";

type Win = "1h" | "24h" | "7d" | "90d";
type Scope = "agent" | "all";
type Days = "7d" | "30d" | "90d";
const WINDOWS: Win[] = ["1h", "24h", "7d", "90d"];
const DAYS: Days[] = ["7d", "30d", "90d"];

export function OwnerTab() {
  const [days, setDays] = useState<Days>("30d");
  const [win, setWin] = useState<Win>("24h");
  // Every run: the real agent runs and the synthetic ones together
  const scope: Scope = "all";
  const q = `window=${win}&scope=${scope}`;
  // Changing a window keeps the last answer up until the next lands: a skeleton only on first load
  const exposure = useQuery({ queryKey: ["exposure", days], queryFn: () => getJson<Rows>(`/api/exposure?days=${days}`), refetchInterval: 60_000 , placeholderData: (prev) => prev });
  const leaderboard = useQuery({ queryKey: ["leaderboard", win, scope], queryFn: () => getJson<Rows>(`/api/leaderboard?${q}`), refetchInterval: 30_000 , placeholderData: (prev) => prev });
  const outcomes = useQuery({ queryKey: ["outcomes", win, scope], queryFn: () => getJson<Rows>(`/api/outcomes?${q}`), refetchInterval: 30_000 , placeholderData: (prev) => prev });
  const sources = useQuery({ queryKey: ["sources", win, scope], queryFn: () => getJson<Rows>(`/api/sources?${q}`), refetchInterval: 30_000 , placeholderData: (prev) => prev });

  return (
    <motion.div className="stack" variants={stage(0.06, 0)} initial="hidden" animate="shown" exit="gone">
      <Exposure data={exposure.data} error={exposure.error?.message} days={days} setDays={setDays} />

      <motion.h2 variants={pop} className="section">By agent version</motion.h2>
      <motion.div className="controls" variants={pop} data-tour="controls">
        <div className="seg" role="group" aria-label="Window">
          {WINDOWS.map((w) => <button key={w} className={w === win ? "on" : ""} onClick={() => setWin(w)}>{w}</button>)}
        </div>
      </motion.div>
      <Leaderboard data={leaderboard.data} error={leaderboard.error?.message} win={win} />
      <div className="grid">
        <OutcomeVsTrace data={outcomes.data} error={outcomes.error?.message} />
        <Sources data={sources.data} error={sources.error?.message} />
      </div>
    </motion.div>
  );
}

function Exposure({ data, error, days, setDays }: { data?: Rows; error?: string; days: Days; setDays: (d: Days) => void }) {
  // One point per day, one series per failure type, in dollars
  const { points, cases, stake, resolved } = useMemo(() => {
    const byDay = new Map<string, Record<string, number | string>>();
    let cases = 0, stake = 0, resolved = 0;
    for (const r of data?.rows ?? []) {
      const day = String(r.DAY);
      const p = byDay.get(day) ?? { day };
      p[String(r.OUTCOME)] = num(r.AT_STAKE_CENTS) / 100;
      byDay.set(day, p);
      cases += num(r.CASES); stake += num(r.AT_STAKE_CENTS); resolved += num(r.RESOLVED);
    }
    return { points: [...byDay.values()], cases, stake, resolved };
  }, [data]);
  // Bars until the numbers arrive; Stat's vkey swaps them in
  const v = (x: string, w = 90) => (data ? x : <Sk w={w} h={26} />);
  const c = (x: React.ReactNode) => (data ? x : <Sk w="65%" h={10} />);

  return (
    <>
      <div className="hero three" data-tour="exposure">
        <Stat label="Money the agents put at stake" icon={<CircleDollarSign size={13} />} value={v(cents(stake), 180)} vkey={`${days}-${stake}`} tone="bad"
              caption={c(`last ${days}, every origin`)} />
        <Stat label="Cases" icon={<ListChecks size={13} />} value={v(formatNumber(cases, 0))} vkey={`${days}-${cases}`}
              caption={c("runs whose claim and the ledger disagree")} />
        <Stat label="Resolved by support ops" icon={<TrendingUp size={13} />} value={v(formatPercent(cases ? resolved / cases : 0))} vkey={`${days}-${resolved}`}
              tone={resolved ? "ok" : undefined} caption={c(<><b>{formatNumber(resolved, 0)}</b> cases closed</>)} />
      </div>
      <Card wide icon={<TrendingUp size={16} />} title="Money at stake per day, by failure type" error={error}
            meta={<span className="controls" style={{ margin: 0 }}>
              <span className="seg" role="group" aria-label="Days">
                {DAYS.map((d) => <button key={d} className={d === days ? "on" : ""} onClick={() => setDays(d)}>{d}</button>)}
              </span>
              {data && <span>{data.ms} ms on {data.warehouse}</span>}
            </span>}>
        {!data ? <Waiting error={error} kind="chart" height={260} /> : (
          <motion.div variants={rise} style={{ height: 260 }}>
            <ResponsiveContainer>
              <AreaChart data={points} margin={{ top: 8, right: 8, left: 8, bottom: 0 }}>
                <CartesianGrid stroke={CTP.surface0} vertical={false} />
                <XAxis dataKey="day" stroke={CTP.overlay0} tickLine={false} fontSize={12} />
                <YAxis stroke={CTP.overlay0} tickLine={false} fontSize={12} width={64}
                       tickFormatter={(x) => `$${formatCompact(x)}`} />
                <Tooltip {...tooltip} formatter={(x, name) => [formatCurrency(Number(x)), OUTCOME_LABEL[String(name)] ?? name]} />
                <Legend formatter={(name) => OUTCOME_LABEL[String(name)] ?? name} />
                {CASE_OUTCOMES.map((o) => (
                  <Area key={o} type="monotone" dataKey={o} stackId="1" stroke={OUTCOME_COLOR[o]} fill={OUTCOME_COLOR[o]} fillOpacity={0.25}
                        isAnimationActive={false} />
                ))}
              </AreaChart>
            </ResponsiveContainer>
          </motion.div>
        )}
      </Card>
    </>
  );
}

function Leaderboard({ data, error, win }: { data?: Rows; error?: string; win: Win }) {
  const rows = data?.rows ?? [];
  const meta = data ? `${win} · ${formatDuration(data.ms)} on ${data.warehouse}` : undefined;
  return (
    <>
      <div className="hero three" data-tour="leaderboard">
        {rows.length ? rows.map((r) => {
          const self = num(r.SELF_REPORTED_SUCCESS_RATE);
          const real = num(r.BUSINESS_CORRECT_RATE);
          const tone = real >= 0.98 ? "ok" : real >= 0.85 ? "warn" : "bad";
          return (
            <Stat key={String(r.VARIANT)} label={String(r.VARIANT)} icon={<Layers size={13} />}
                  value={formatPercent(real)} vkey={`${r.VARIANT}-${real}`} tone={tone}
                  caption={<>
                    <span>actually correct, of <b>{formatNumber(r.RUNS, 0)}</b> runs · {VARIANT_NOTE[String(r.VARIANT)]}</span>
                    <span className="versus" style={{ width: "100%" }}>
                      <span>says it succeeded <b>{formatPercent(self)}</b></span>
                      <span>overpaid <b>{cents(r.OVERPAID_CENTS)}</b></span>
                      <span className="bar"><i style={{ width: `${real * 100}%`, background: CTP.green }} /></span>
                      <span className="bar"><i style={{ width: `${self * 100}%`, background: CTP.lavender }} /></span>
                    </span>
                  </>} />
          );
        }) : error ? <motion.div className="stat" variants={pop}><Waiting error={error} /></motion.div>
          : [0, 1, 2].map((i) => (
            // One per agent version, in its shape: name, rate, caption, the two bars
            <motion.div key={i} className="stat" variants={pop}>
              <Sk w={70} h={9} /><div style={{ height: 10 }} /><Sk w={90} h={26} /><div style={{ height: 10 }} />
              <Sk w="85%" h={9} /><div style={{ height: 12 }} /><Sk w="100%" h={6} /><div style={{ height: 6 }} /><Sk w="100%" h={6} />
            </motion.div>
          ))}
      </div>

      <Card wide icon={<ListChecks size={16} />} title="Self-reported success against the ledger" meta={meta} error={error}>
        {rows.length ? (
          <table>
            <thead>
              <tr>
                <th>Variant</th><th>Model</th><th className="num">Runs</th><th className="num">Says success</th>
                <th className="num">Actually correct</th><th className="num">False success</th><th className="num">Over-refund</th>
                <th className="num">Wrongful denial</th><th className="num">p50 run</th><th className="num">Avg cost</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <motion.tr key={String(r.VARIANT)} variants={rise}>
                  <td><b>{String(r.VARIANT)}</b></td>
                  <td className="mono muted-cell">{String(r.MODEL ?? "—")}</td>
                  <td className="num">{formatNumber(r.RUNS, 0)}</td>
                  <td className="num"><Swap k={String(r.SELF_REPORTED_SUCCESS_RATE)}>{formatPercent(r.SELF_REPORTED_SUCCESS_RATE)}</Swap></td>
                  <td className="num"><Swap k={String(r.BUSINESS_CORRECT_RATE)}><b>{formatPercent(r.BUSINESS_CORRECT_RATE)}</b></Swap></td>
                  <td className="num">{formatNumber(r.FALSE_SUCCESS, 0)}</td>
                  <td className="num">{formatNumber(r.OVER_REFUND, 0)}</td>
                  <td className="num">{formatNumber(r.WRONGFUL_DENIAL, 0)}</td>
                  <td className="num">{formatDuration(r.P50_RUN_MS)}</td>
                  <td className="num">{usd4(r.AVG_COST_USD)}</td>
                </motion.tr>
              ))}
            </tbody>
          </table>
        ) : <Waiting error={error} rows={3} cols={8} />}
      </Card>
    </>
  );
}

function OutcomeVsTrace({ data, error }: { data?: Rows; error?: string }) {
  return (
    <Card tour="trace" icon={<Radar size={16} />} title="Can the trace tell them apart?" meta={data && `${formatDuration(data.ms)}`} error={error}>
      {data?.rows.length ? (
        <table>
          <thead>
            <tr><th>Variant</th><th>Outcome</th><th className="num">Runs</th><th className="num">Steps</th><th className="num">Tokens</th><th className="num">p50</th></tr>
          </thead>
          <tbody>
            {data.rows.map((r) => (
              <motion.tr key={`${r.VARIANT}-${r.OUTCOME}`} variants={rise}>
                <td>{String(r.VARIANT)}</td>
                <td><span className={`oc ${r.OUTCOME}`}>{OUTCOME_LABEL[String(r.OUTCOME)] ?? String(r.OUTCOME)}</span></td>
                <td className="num">{formatNumber(r.RUNS, 0)}</td>
                <td className="num">{formatNumber(r.AVG_STEPS, 1)}</td>
                <td className="num">{formatNumber(r.AVG_TOKENS, 0)}</td>
                <td className="num">{formatDuration(r.P50_RUN_MS)}</td>
              </motion.tr>
            ))}
          </tbody>
        </table>
      ) : data ? <p className="muted small">No runs in this window.</p> : <Waiting error={error} rows={6} cols={5} />}
    </Card>
  );
}

function Sources({ data, error }: { data?: Rows; error?: string }) {
  return (
    <Card tour="sources" icon={<Layers size={16} />} title="By OTel source" meta={data && `${formatDuration(data.ms)}`} error={error}>
      {data?.rows.length ? (
        <table>
          <thead>
            <tr><th>Variant</th><th>Source</th><th className="num">Coverage</th><th className="num">Spans</th><th className="num">p50</th><th className="num">Mismatches</th></tr>
          </thead>
          <tbody>
            {data.rows.map((r) => (
              <motion.tr key={`${r.VARIANT}-${r.SOURCE}`} variants={rise}>
                <td>{String(r.VARIANT)}</td>
                <td><span className={`src ${r.SOURCE}`}>{String(r.SOURCE).replace("_", " ")}</span></td>
                <td className="num">{formatPercent(r.COVERAGE)}</td>
                <td className="num">{formatNumber(r.SPANS, 0)}</td>
                <td className="num">{formatDuration(r.P50_MS)}</td>
                <td className="num">{formatNumber(r.MISMATCHES, 0)}</td>
              </motion.tr>
            ))}
          </tbody>
        </table>
      ) : data ? <p className="muted small">No runs in this window.</p> : <Waiting error={error} rows={6} cols={5} />}
    </Card>
  );
}
