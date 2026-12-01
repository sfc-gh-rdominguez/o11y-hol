/** Screen 1: per-variant outcome mix beside self-reported success. ?window=24h&scope=agent */
import { failed, runQuery, scopeOf, windowOf } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  const q = new URL(request.url).searchParams;
  try {
    return Response.json(await runQuery('leaderboard', [windowOf(q.get('window')), scopeOf(q.get('scope'))]));
  } catch (e) {
    return failed('GET /api/leaderboard', e);
  }
}
