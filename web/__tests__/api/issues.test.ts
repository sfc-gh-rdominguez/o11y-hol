import { beforeEach, describe, expect, it, vi } from 'vitest';
import { GET as cases } from '../../app/api/issues/[sig]/cases/route';
import { POST as diagnose } from '../../app/api/issues/[sig]/diagnosis/route';
import { POST as resolve } from '../../app/api/issues/[sig]/resolve/route';

const mocks = vi.hoisted(() => ({ query: vi.fn() }));

// Every query goes through the viewer's caller view, never the app's own client
vi.mock('../../lib/snowflake', () => ({
  snowflake: { query: vi.fn(() => { throw new Error('ran as the app'); }) },
  asCaller: vi.fn(async () => ({ query: mocks.query })),
}));

const SIG = '9a5feb95e1c3d0a24b7f86c1d2e3f4a5';
const rows = (r: object[]) => ({ rows: r, columns: [] });
const ME = (can: boolean) => rows([{ USER_NAME: 'RDOMINGUEZ', CAN_RESOLVE: can }]);
const ctx = (sig: string) => ({ params: Promise.resolve({ sig }) });
const post = (body: unknown) => new Request('http://app/x', { method: 'POST', body: JSON.stringify(body) });

describe('issue routes', () => {
  beforeEach(() => vi.clearAllMocks());

  it('reject a malformed signature before touching Snowflake', async () => {
    expect((await cases(new Request('http://app/x'), ctx('nope'))).status).toBe(400);
    expect((await diagnose(post({}), ctx('nope'))).status).toBe(400);
    expect((await resolve(post({ action: 'reverse', note: 'x' }), ctx('nope'))).status).toBe(400);
    expect(mocks.query).not.toHaveBeenCalled();
  });

  it('page an issue\'s orders with LIMIT/OFFSET binds', async () => {
    mocks.query.mockResolvedValueOnce(rows([{ ORDER_ID: 'ORD-029', ORDERS: '12', TOTAL_RUNS: '612' }]));
    const response = await cases(new Request('http://app/x?page=3'), ctx(SIG));
    expect(await response.json()).toMatchObject({ page: 3, pageSize: 25, total: 12, runs: 612 });
    expect(mocks.query.mock.calls[0][1]).toMatchObject({ binds: [SIG, 25, 50] });
  });

  it('diagnose on the standard warehouse, natively, and pass regenerate only when asked', async () => {
    mocks.query.mockResolvedValue(rows([{ DIAGNOSE_ISSUE: { root_cause: 'r', evidence: ['e'], agent_fix: 'f', customer_message: 'm', confidence: 'high' } }]));
    expect((await diagnose(post({ regenerate: 'yes' }), ctx(SIG))).status).toBe(200);
    expect(mocks.query.mock.calls[0][1]).toMatchObject({ binds: [SIG, 'false'], warehouse: 'TRACE_LAB_WH', format: 'native' });
    await diagnose(post({ regenerate: true }), ctx(SIG));
    expect(mocks.query.mock.calls[1][1]).toMatchObject({ binds: [SIG, 'true'] });
  });

  it('bulk resolve: 403 without the resolver role, and the procedure is never called', async () => {
    mocks.query.mockResolvedValueOnce(ME(false));
    expect((await resolve(post({ action: 'reverse', note: 'x' }), ctx(SIG))).status).toBe(403);
    expect(mocks.query).toHaveBeenCalledTimes(1);
  });

  it("bulk resolve: 409 with the procedure's reason when the action doesn't fit", async () => {
    mocks.query.mockResolvedValueOnce(ME(true)).mockResolvedValueOnce(rows([{ RESOLVE_ISSUE: { ok: false, error: 'refund does not fit this issue (reverse)' } }]));
    const response = await resolve(post({ action: 'refund', note: 'x' }), ctx(SIG));
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ error: 'refund does not fit this issue (reverse)' });
  });

  it('bulk resolve: sends the action and the note template, never an amount', async () => {
    mocks.query.mockResolvedValueOnce(ME(true)).mockResolvedValueOnce(rows([{ RESOLVE_ISSUE: { ok: true, resolved: 49, remaining: 0 } }]));
    const response = await resolve(post({ action: 'reverse', note: 'Order {order_id}', cents: 1e9 }), ctx(SIG));
    expect(await response.json()).toMatchObject({ ok: true, resolved: 49 });
    expect(mocks.query.mock.calls[1][1]).toMatchObject({ binds: [SIG, 'reverse', 'Order {order_id}'], format: 'native' });
  });
});
