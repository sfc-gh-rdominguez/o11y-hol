/**
 * An issue's Cortex diagnosis (DIAGNOSE_ISSUE, 016). GET returns the cached
 * one, or null. POST asks for one, on TRACE_LAB_WH: the cached answer unless
 * the body says { regenerate: true }. The diagnosis explains and drafts; it
 * never chooses the action, which is the issue's FIX.
 */
import { isSignature, type Diagnosis } from '@/lib/cases';
import { failed, procResult, runQuery, WAREHOUSES } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

const LABEL = 'Hypotheses from correlation, grounded in the ledger and the policy';

export async function GET(_request: Request, { params }: { params: Promise<{ sig: string }> }) {
  const { sig } = await params;
  if (!isSignature(sig)) return Response.json({ error: 'Not an issue' }, { status: 400 });
  try {
    const { rows, ms, warehouse } = await runQuery('diagnosis', [sig]);
    const r = rows[0];
    return Response.json({
      diagnosis: r ? (JSON.parse(String(r.DIAGNOSIS)) as Diagnosis) : null,
      createdBy: r?.CREATED_BY ?? null,
      createdAt: r?.CREATED_AT ?? null,
      label: LABEL,
      ms,
      warehouse,
    });
  } catch (e) {
    return failed('GET /api/issues/[sig]/diagnosis', e);
  }
}

export async function POST(request: Request, { params }: { params: Promise<{ sig: string }> }) {
  const { sig } = await params;
  if (!isSignature(sig)) return Response.json({ error: 'Not an issue' }, { status: 400 });
  const body = (await request.json().catch(() => null)) as { regenerate?: unknown } | null;
  try {
    const { rows, ms, warehouse } = await runQuery(
      'diagnose', [sig, body?.regenerate === true ? 'true' : 'false'], WAREHOUSES.standard, 'native');
    const result = procResult<Diagnosis & { error?: string }>(rows, 'DIAGNOSE_ISSUE');
    if (!result || result.error) return Response.json({ error: result?.error ?? 'No diagnosis' }, { status: 404 });
    return Response.json({ diagnosis: result, label: LABEL, ms, warehouse });
  } catch (e) {
    return failed('POST /api/issues/[sig]/diagnosis', e);
  }
}
