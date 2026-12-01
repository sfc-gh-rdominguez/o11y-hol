/**
 * Resolve every open case of an issue, up to now, through RESOLVE_ISSUE, on
 * TRACE_LAB_WH. The body is { action, note }; the note may carry the
 * diagnosis's placeholders, which the procedure fills per case. 403 without
 * the resolver role, 409 when the action doesn't fit the issue.
 */
import { isSignature, parseResolve } from '@/lib/cases';
import { canResolve, failed, procResult, runQuery, WAREHOUSES } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

type Result = { ok?: boolean; error?: string; resolved?: number; remaining?: number };

export async function POST(request: Request, { params }: { params: Promise<{ sig: string }> }) {
  const { sig } = await params;
  if (!isSignature(sig)) return Response.json({ error: 'Not an issue' }, { status: 400 });
  const parsed = parseResolve(await request.json().catch(() => null));
  if ('error' in parsed) return Response.json(parsed, { status: 400 });
  try {
    if (!(await canResolve())) {
      return Response.json({ error: 'You can view cases but not resolve them' }, { status: 403 });
    }
    const { rows, ms, warehouse } = await runQuery(
      'resolve_issue', [sig, parsed.action, parsed.note], WAREHOUSES.standard, 'native');
    const result = procResult<Result>(rows, 'RESOLVE_ISSUE');
    if (!result?.ok) return Response.json({ error: result?.error ?? 'Not resolved' }, { status: 409 });
    return Response.json({ ...result, ms, warehouse });
  } catch (e) {
    return failed('POST /api/issues/[sig]/resolve', e);
  }
}
