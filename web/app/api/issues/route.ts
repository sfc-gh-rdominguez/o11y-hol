/** Support ops' queue as issues, and its header stats. */
import { failed, runQuery } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET() {
  try {
    const [issues, stats] = await Promise.all([runQuery('issues', []), runQuery('queue_stats', [])]);
    return Response.json({
      rows: issues.rows,
      stats: stats.rows[0] ?? {},
      ms: Math.max(issues.ms, stats.ms),
      warehouse: issues.warehouse,
    });
  } catch (e) {
    return failed('GET /api/issues', e);
  }
}
