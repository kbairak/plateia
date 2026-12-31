import { describe, expect, it } from 'vitest';
import {
  DEVICE_LOCALE_KEY,
  detectBrowserLocale,
  normalizeLocale,
  readDeviceLocale,
  resolveLocale,
  resolveSeedLocale,
  writeDeviceLocale,
} from './locale';

const enabled = ['en', 'el'];

describe('locale normalization', () => {
  it('normalizes BCP-47 tags to base codes', () => {
    expect(normalizeLocale('el-GR')).toBe('el');
    expect(normalizeLocale('en_US')).toBe('en');
    expect(normalizeLocale('  EL ')).toBe('el');
    expect(normalizeLocale('')).toBeNull();
    expect(normalizeLocale(null)).toBeNull();
  });
});

describe('locale resolution', () => {
  it('prefers a valid enabled profile locale', () => {
    expect(
      resolveLocale({
        profileLocale: 'el',
        deviceLocale: 'en',
        browserLocales: ['en-US'],
        enabledLocales: enabled,
        sourceLocale: 'en',
      }),
    ).toBe('el');
  });

  it('ignores unsupported/disabled profile and device values', () => {
    expect(
      resolveLocale({
        profileLocale: 'fr',
        deviceLocale: 'de',
        browserLocales: ['el-GR', 'en-US'],
        enabledLocales: enabled,
        sourceLocale: 'en',
      }),
    ).toBe('el');
    expect(
      resolveLocale({
        profileLocale: 'el',
        deviceLocale: 'en',
        browserLocales: ['el-GR'],
        enabledLocales: ['en'],
        sourceLocale: 'en',
      }),
    ).toBe('en');
  });

  it('uses device preference before browser and falls back to English', () => {
    expect(
      resolveLocale({
        deviceLocale: 'en',
        browserLocales: ['el-GR'],
        enabledLocales: enabled,
        sourceLocale: 'en',
      }),
    ).toBe('en');
    expect(
      resolveLocale({
        browserLocales: ['fr-FR', 'el-GR'],
        enabledLocales: enabled,
        sourceLocale: 'en',
      }),
    ).toBe('el');
    expect(
      resolveLocale({
        browserLocales: ['fr-FR'],
        enabledLocales: enabled,
        sourceLocale: 'en',
      }),
    ).toBe('en');
  });

  it('detects the first enabled browser language in order', () => {
    expect(detectBrowserLocale(['fr-FR', 'en-GB', 'el-GR'], enabled)).toBe('en');
    expect(detectBrowserLocale(['fr-FR'], enabled)).toBeNull();
  });

  it('seeds onboarding from device then browser', () => {
    expect(
      resolveSeedLocale({
        deviceLocale: 'el',
        browserLocales: ['en-US'],
        enabledLocales: enabled,
        sourceLocale: 'en',
      }),
    ).toBe('el');
  });
});

describe('device preference storage', () => {
  it('reads/writes valid locales and ignores bad values', () => {
    const map = new Map<string, string>();
    const storage = {
      getItem: (key: string) => map.get(key) ?? null,
      setItem: (key: string, value: string) => void map.set(key, value),
    };
    expect(readDeviceLocale(storage)).toBeNull();
    writeDeviceLocale(storage, 'el-GR');
    expect(map.get(DEVICE_LOCALE_KEY)).toBe('el');
    expect(readDeviceLocale(storage)).toBe('el');
    map.set(DEVICE_LOCALE_KEY, 'not a locale!');
    expect(readDeviceLocale(storage)).toBeNull();
  });
});
