import { describe, expect, it } from 'vitest';
import { actionsFor, fillMessage, isSignature, noteFrom, NOTE_MAX, outcomeOf, pageOf, parseResolve } from '@/lib/cases';

describe('outcomeOf', () => {
  it('keeps the three case outcomes', () => {
    expect(outcomeOf('false_success')).toBe('false_success');
    expect(outcomeOf('over_refund')).toBe('over_refund');
    expect(outcomeOf('wrongful_denial')).toBe('wrongful_denial');
  });

  it('turns anything else into all', () => {
    expect(outcomeOf(null)).toBe('');
    expect(outcomeOf('correct_refund')).toBe('');
    expect(outcomeOf("' OR 1=1 --")).toBe('');
  });
});

describe('actionsFor', () => {
  it("offers the case's one fix and dismiss, as RESOLVE_CASE allows", () => {
    expect(actionsFor('refund')).toEqual(['refund', 'dismiss']);
    expect(actionsFor('reverse')).toEqual(['reverse', 'dismiss']);
    expect(actionsFor('notify')).toEqual(['notify', 'dismiss']);
  });

  it('offers only dismiss for anything else', () => {
    expect(actionsFor('')).toEqual(['dismiss']);
    expect(actionsFor('undefined')).toEqual(['dismiss']);
  });
});

describe('parseResolve', () => {
  it('accepts an action and a trimmed note', () => {
    expect(parseResolve({ action: 'refund', note: '  told refunded, ledger short ' })).toEqual({
      action: 'refund',
      note: 'told refunded, ledger short',
    });
  });

  it('rejects an unknown action', () => {
    expect(parseResolve({ action: 'refund_double', note: 'x' })).toEqual({ error: 'Unknown action' });
    expect(parseResolve(null)).toEqual({ error: 'Unknown action' });
  });

  it('requires a note', () => {
    expect(parseResolve({ action: 'dismiss' })).toEqual({ error: 'A note is required' });
    expect(parseResolve({ action: 'dismiss', note: '   ' })).toEqual({ error: 'A note is required' });
  });

  it('caps the note', () => {
    expect(parseResolve({ action: 'dismiss', note: 'x'.repeat(NOTE_MAX + 1) })).toHaveProperty('error');
  });

  it('never takes an amount from the client', () => {
    expect(parseResolve({ action: 'refund', note: 'x', cents: 999999 })).toEqual({ action: 'refund', note: 'x' });
  });
});

describe('issues', () => {
  it('accepts only an MD5 signature', () => {
    expect(isSignature('9a5feb95'.padEnd(32, '0'))).toBe(true);
    expect(isSignature("9a5feb95' OR '1'='1")).toBe(false);
  });

  it('reads pages defensively', () => {
    expect(pageOf('3')).toBe(3);
    expect(pageOf('0')).toBe(1);
    expect(pageOf('-2')).toBe(1);
    expect(pageOf('2.5')).toBe(1);
    expect(pageOf(null)).toBe(1);
  });

  const swift = { ORDER_ID: 'ORD-060', REQUESTED_CENTS: 1900, OWED_CENTS: 1900, LEDGER_POSTED_CENTS: 2500 };
  const pending = { ORDER_ID: 'ORD-004', REQUESTED_CENTS: 10250, OWED_CENTS: 0, LEDGER_POSTED_CENTS: 0 };

  it('fills the drafted message per case, as RESOLVE_ISSUE does', () => {
    const t = 'Order {order_id}: you asked {requested}; we corrected {correction}; you get {final}.';
    expect(fillMessage(t, swift, 'reverse')).toBe('Order ORD-060: you asked $19.00; we corrected $6.00; you get $19.00.');
    expect(fillMessage(t, pending, 'notify')).toBe('Order ORD-004: you asked $102.50; we corrected $0.00; you get $0.00.');
    // Dismissing changes nothing: the customer keeps what was posted
    expect(fillMessage(t, swift, 'dismiss')).toContain('you get $25.00');
  });

  it('builds a note from the cause and the message, within the limit', () => {
    const d = { root_cause: 'Posts the order total.', evidence: [], agent_fix: '', customer_message: '', confidence: 'high' };
    expect(noteFrom(d, 'Sorry.')).toBe('Posts the order total.\n\nTo the customer: Sorry.');
    expect(noteFrom(d, 'x'.repeat(NOTE_MAX)).length).toBe(NOTE_MAX);
  });
});
