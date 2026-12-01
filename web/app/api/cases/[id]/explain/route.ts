/** Cortex hypotheses for one case (PRD 9.2), on TRACE_LAB_WH. */
import { failed, isRunId, runQuery, WAREHOUSES } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function POST(_request: Request, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!isRunId(id)) return Response.json({ error: 'Not a run ID' }, { status: 400 });
  try {
    const { rows, ms, warehouse } = await runQuery('explain', [id, id, id, id], WAREHOUSES.standard);
    if (!rows.length || rows[0].EXPLANATION == null) return Response.json({ error: 'No run with that ID' }, { status: 404 });
    // AI_COMPLETE returns its text as a JSON string
    const raw = String(rows[0].EXPLANATION);
    let explanation = raw;
    try {
      explanation = JSON.parse(raw);
    } catch {
      // already plain text
    }
    return Response.json({
      explanation,
      prompt: rows[0].PROMPT,
      label: 'Hypotheses from correlation, not a proven cause',
      ms,
      warehouse,
    });
  } catch (e) {
    return failed('POST /api/cases/[id]/explain', e);
  }
}
