import type { DeckSort, DeckView, Reach } from '../types';

export const RADIUS_MIN = 1;
export const RADIUS_MAX = 100;
export const RADIUS_DEFAULT = 25;

export function clampRadius(km: number): number {
  if (!Number.isFinite(km)) return RADIUS_DEFAULT;
  return Math.min(RADIUS_MAX, Math.max(RADIUS_MIN, Math.round(km)));
}

export function parseReach(value: unknown): Reach {
  return value === 'remote' || value === 'all' ? value : 'near';
}

export function parseSort(value: unknown): DeckSort {
  return value === 'nearest' ? 'nearest' : 'recent';
}

export function parseView(value: unknown): DeckView {
  return value === 'list' ? 'list' : 'cards';
}

/** "Nearest" sort only makes sense when local posts are in the mix. */
export function isNearestValid(reach: Reach): boolean {
  return reach !== 'remote';
}

/** A null/empty language selection means "any language". */
export function normalizeLanguages(languages: string[] | null): string[] | null {
  if (!languages || languages.length === 0) return null;
  return languages;
}
