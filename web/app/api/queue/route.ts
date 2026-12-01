/** Support ops' queue and its header stats. ?outcome=false_success|over_refund|wrongful_denial */
import { outcomeOf } from '@/lib/cases';
import { failed, runQuery } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  const outcome = outcomeOf(new URL(request.url).searchParams.get('outcome'));
  try {
    const [queue, stats] = await Promise.all([runQuery('queue', [outcome, outcome]), runQuery('queue_stats', [])]);
    return Response.json({
      rows: queue.rows,
      stats: stats.rows[0] ?? {},
      ms: Math.max(queue.ms, stats.ms),
      warehouse: queue.warehouse,
    });
  } catch (e) {
    return failed('GET /api/queue', e);
  }
}
