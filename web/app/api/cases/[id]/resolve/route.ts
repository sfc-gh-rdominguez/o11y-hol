/**
 * Resolve one case through RESOLVE_CASE, on TRACE_LAB_WH. The body is
 * { action, note }; the procedure decides whether the action fits and what
 * it posts. 403 without the resolver role, 409 when the case isn't open or
 * the action doesn't fit.
 */
import { parseResolve } from '@/lib/cases';
import { failed, isRunId, runQuery, WAREHOUSES } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function POST(request: Request, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  if (!isRunId(id)) return Response.json({ error: 'Not a run ID' }, { status: 400 });
  const parsed = parseResolve(await request.json().catch(() => null));
  if ('error' in parsed) return Response.json(parsed, { status: 400 });
  try {
    const me = await runQuery('me', []);
    if (!me.rows[0]?.CAN_RESOLVE) {
      return Response.json({ error: 'This identity can view cases but not resolve them' }, { status: 403 });
    }
    const { rows, ms, warehouse } = await runQuery('resolve', [id, parsed.action, parsed.note], WAREHOUSES.standard, 'native');
    const raw = rows[0]?.RESOLVE_CASE;
    const result = (typeof raw === 'string' ? JSON.parse(raw) : raw) as { ok?: boolean; error?: string } | undefined;
    if (!result?.ok) return Response.json({ error: result?.error ?? 'Not resolved' }, { status: 409 });
    return Response.json({ ...result, ms, warehouse });
  } catch (e) {
    return failed('POST /api/cases/[id]/resolve', e);
  }
}
