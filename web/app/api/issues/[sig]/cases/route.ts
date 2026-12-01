/** One issue's open cases by customer order, a page of orders at a time. ?page=1 */
import { isSignature, pageOf, PAGE_SIZE } from '@/lib/cases';
import { failed, runQuery } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET(request: Request, { params }: { params: Promise<{ sig: string }> }) {
  const { sig } = await params;
  if (!isSignature(sig)) return Response.json({ error: 'Not an issue' }, { status: 400 });
  const page = pageOf(new URL(request.url).searchParams.get('page'));
  try {
    const { rows, ms, warehouse } = await runQuery('issue_orders', [sig, PAGE_SIZE, (page - 1) * PAGE_SIZE]);
    return Response.json({
      rows, page, pageSize: PAGE_SIZE,
      total: Number(rows[0]?.ORDERS ?? 0), runs: Number(rows[0]?.TOTAL_RUNS ?? 0),
      ms, warehouse,
    });
  } catch (e) {
    return failed('GET /api/issues/[sig]/cases', e);
  }
}
