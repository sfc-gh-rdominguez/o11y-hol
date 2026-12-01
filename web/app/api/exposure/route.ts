/** The agent owner's trend: cases and money at stake per day and failure type. ?days=7d|30d|90d */
import { failed, runQuery, TREND_DAYS, trendOf } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  const days = TREND_DAYS[trendOf(new URL(request.url).searchParams.get('days'))];
  try {
    return Response.json(await runQuery('exposure', [days]));
  } catch (e) {
    return failed('GET /api/exposure', e);
  }
}
