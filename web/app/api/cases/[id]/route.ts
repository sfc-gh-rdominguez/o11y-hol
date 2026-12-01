/** One case: the run, its calls and spans, its business rows, its decision once resolved. */
import { failed, isRunId, runQuery } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET(_request: Request, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!isRunId(id)) return Response.json({ error: 'Not a run ID' }, { status: 400 });
  try {
    const [run, spans, business] = await Promise.all([
      runQuery('case', [id]),
      runQuery('case_spans', [id, id]),
      runQuery('case_business', [id, id]),
    ]);
    if (!run.rows.length) return Response.json({ error: 'No run with that ID' }, { status: 404 });
    return Response.json({
      run: run.rows[0],
      spans: spans.rows,
      business: business.rows,
      ms: Math.max(run.ms, spans.ms, business.ms),
      warehouse: run.warehouse,
    });
  } catch (e) {
    return failed('GET /api/cases/[id]', e);
  }
}
