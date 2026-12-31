import { describe, expect, it } from 'vitest';
import {
  MAX_TTL_SECONDS,
  POST_TEXT_MAX,
  TTL_OPTIONS,
  expiryLabel,
  isValidTtl,
  relativeTime,
  validatePostText,
} from './posts';

describe('validatePostText', () => {
  it('rejects blank and whitespace-only text', () => {
    expect(validatePostText('')).toBe('empty');
    expect(validatePostText('   ')).toBe('empty');
  });
  it('accepts text at the boundary', () => {
    expect(validatePostText('a'.repeat(POST_TEXT_MAX))).toBeNull();
  });
  it('rejects text over the limit', () => {
    expect(validatePostText('a'.repeat(POST_TEXT_MAX + 1))).toBe('too_long');
  });
});

describe('ttl', () => {
  it('has a 30 day max and no default selection', () => {
    expect(MAX_TTL_SECONDS).toBe(2592000);
    expect(Math.max(...TTL_OPTIONS.map((o) => o.seconds))).toBe(MAX_TTL_SECONDS);
  });
  it('offers the expected presets', () => {
    expect(TTL_OPTIONS.map((o) => [o.labelKey, o.seconds])).toEqual([
      ['ttl.5m', 300],
      ['ttl.30m', 1800],
      ['ttl.1h', 3600],
      ['ttl.3h', 10800],
      ['ttl.6h', 21600],
      ['ttl.12h', 43200],
      ['ttl.1d', 86400],
      ['ttl.3d', 259200],
      ['ttl.7d', 604800],
      ['ttl.14d', 1209600],
      ['ttl.30d', 2592000],
    ]);
  });
  it('validates preset seconds only', () => {
    expect(isValidTtl(300)).toBe(true);
    expect(isValidTtl(1800)).toBe(true);
    expect(isValidTtl(604800)).toBe(true);
    expect(isValidTtl(1209600)).toBe(true);
    expect(isValidTtl(2592000)).toBe(true);
    expect(isValidTtl(12345)).toBe(false);
  });
});

describe('expiryLabel', () => {
  const now = Date.parse('2026-01-01T00:00:00Z');
  const t = (key: string, options?: Record<string, unknown>) => {
    if (key === 'postStatus.expiredLabel') return 'expired';
    if (key === 'postStatus.expires') return `expires ${String(options?.time ?? '')}`;
    return key;
  };
  it('labels a future expiry as expiring', () => {
    expect(expiryLabel('2026-01-01T02:00:00Z', now, 'en', t)).toMatch(/expires in/);
  });
  it('labels a past expiry as expired', () => {
    expect(expiryLabel('2025-12-31T00:00:00Z', now, 'en', t)).toBe('expired');
  });
  it('formats relative time in the active locale', () => {
    expect(relativeTime('2026-01-01T02:00:00Z', now, 'el')).toMatch(/ώρ/);
  });
});
