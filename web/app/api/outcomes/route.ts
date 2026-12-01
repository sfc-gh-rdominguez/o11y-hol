/** Screen 2: steps, tokens, latency and model by outcome. ?window=24h&scope=agent */
import { failed, runQuery, scopeOf, windowOf, WINDOWS } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  const q = new URL(request.url).searchParams;
  try {
    return Response.json(await runQuery('outcome_vs_trace', [WINDOWS[windowOf(q.get('window'))], scopeOf(q.get('scope'))]));
  } catch (e) {
    return failed('GET /api/outcomes', e);
  }
}
