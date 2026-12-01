import { beforeEach, describe, expect, it, vi } from 'vitest';
import { POST } from '../../app/api/cases/[id]/resolve/route';

const mocks = vi.hoisted(() => ({ query: vi.fn() }));

// Every query goes through the viewer's caller view, never the app's own client
vi.mock('../../lib/snowflake', () => ({
  snowflake: { query: vi.fn(() => { throw new Error('ran as the app'); }) },
  asCaller: vi.fn(async () => ({ query: mocks.query })),
}));

const RUN = '0123456789abcdef0123456789abcdef';
const ME = (can: boolean) => ({ rows: [{ USER_NAME: 'RDOMINGUEZ', CAN_RESOLVE: can }], columns: [] });
const CALL = (result: object) => ({ rows: [{ RESOLVE_CASE: result }], columns: [] });

function post(id: string, body: unknown) {
  const request = new Request(`http://app/api/cases/${id}/resolve`, { method: 'POST', body: JSON.stringify(body) });
  return POST(request, { params: Promise.resolve({ id }) });
}

describe('POST /api/cases/[id]/resolve', () => {
  beforeEach(() => vi.clearAllMocks());

  it('rejects a bad run ID or body before touching Snowflake', async () => {
    expect((await post('nope', { action: 'refund', note: 'x' })).status).toBe(400);
    expect((await post(RUN, { action: 'refund' })).status).toBe(400);
    expect((await post(RUN, { action: 'pay_double', note: 'x' })).status).toBe(400);
    expect(mocks.query).not.toHaveBeenCalled();
  });

  it('returns 403 without the resolver role, and never calls the procedure', async () => {
    mocks.query.mockResolvedValueOnce(ME(false));
    const response = await post(RUN, { action: 'refund', note: 'x' });
    expect(response.status).toBe(403);
    expect(mocks.query).toHaveBeenCalledTimes(1);
  });

  it('calls RESOLVE_CASE with binds on the standard warehouse, natively', async () => {
    mocks.query.mockResolvedValueOnce(ME(true)).mockResolvedValueOnce(
      CALL({ ok: true, run_id: RUN, action: 'refund', correction_cents: 2270, decided_by: 'RDOMINGUEZ' }),
    );
    const response = await post(RUN, { action: 'refund', note: '  ledger short  ' });
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ ok: true, correction_cents: 2270 });
    const [sql, options] = mocks.query.mock.calls[1];
    expect(sql).toMatch(/CALL RESOLVE_CASE\(\?, \?, \?\)/);
    expect(options).toMatchObject({ binds: [RUN, 'refund', 'ledger short'], warehouse: 'TRACE_LAB_WH', format: 'native' });
  });

  it("returns 409 with the procedure's reason when it refuses", async () => {
    mocks.query.mockResolvedValueOnce(ME(true)).mockResolvedValueOnce(CALL({ ok: false, error: 'not an open case' }));
    const response = await post(RUN, { action: 'refund', note: 'x' });
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ error: 'not an open case' });
  });

  it("keeps Snowflake's error text out of the response", async () => {
    mocks.query.mockResolvedValueOnce(ME(true)).mockRejectedValueOnce(new Error('SQL compilation error: secret detail'));
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const response = await post(RUN, { action: 'refund', note: 'x' });
    expect(response.status).toBe(500);
    expect(JSON.stringify(await response.json())).not.toContain('secret detail');
  });
});
