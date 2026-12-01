/** Who the app is signed in as, and whether it may resolve cases. */
import { failed, runQuery } from '@/lib/lab-queries';

export const dynamic = 'force-dynamic';

export async function GET() {
  try {
    const { rows } = await runQuery('me', []);
    return Response.json(rows[0] ?? {});
  } catch (e) {
    return failed('GET /api/me', e);
  }
}
