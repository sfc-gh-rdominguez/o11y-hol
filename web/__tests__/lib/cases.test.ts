import { describe, expect, it } from 'vitest';
import { actionsFor, NOTE_MAX, outcomeOf, parseResolve } from '@/lib/cases';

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
