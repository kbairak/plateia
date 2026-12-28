import { describe, expect, it } from 'vitest';
import {
  RADIUS_DEFAULT,
  RADIUS_MAX,
  RADIUS_MIN,
  clampRadius,
  isNearestValid,
  normalizeLanguages,
  parseReach,
  parseSort,
  parseView,
} from './deck';

describe('clampRadius', () => {
  it('clamps to the 1..100 range', () => {
    expect(clampRadius(0)).toBe(RADIUS_MIN);
    expect(clampRadius(1000)).toBe(RADIUS_MAX);
    expect(clampRadius(25.4)).toBe(25);
  });
  it('falls back to the default for non-numbers', () => {
    expect(clampRadius(Number.NaN)).toBe(RADIUS_DEFAULT);
  });
});

describe('parsers', () => {
  it('parses reach with a near default', () => {
    expect(parseReach('remote')).toBe('remote');
    expect(parseReach('all')).toBe('all');
    expect(parseReach('nonsense')).toBe('near');
  });
  it('parses sort with a recent default', () => {
    expect(parseSort('nearest')).toBe('nearest');
    expect(parseSort('x')).toBe('recent');
  });
  it('parses view with a cards default', () => {
    expect(parseView('list')).toBe('list');
    expect(parseView(undefined)).toBe('cards');
  });
});

describe('isNearestValid', () => {
  it('is invalid only for remote-only', () => {
    expect(isNearestValid('near')).toBe(true);
    expect(isNearestValid('all')).toBe(true);
    expect(isNearestValid('remote')).toBe(false);
  });
});

describe('normalizeLanguages', () => {
  it('treats null/empty as any language', () => {
    expect(normalizeLanguages(null)).toBeNull();
    expect(normalizeLanguages([])).toBeNull();
  });
  it('passes a non-empty set through', () => {
    expect(normalizeLanguages(['el', 'en'])).toEqual(['el', 'en']);
  });
});
