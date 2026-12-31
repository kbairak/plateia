export const DEVICE_LOCALE_KEY = 'plateia.uiLocale';

export interface LocaleStorage {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
}

export interface LocaleResolutionInput {
  profileLocale?: string | null;
  deviceLocale?: string | null;
  browserLocales?: readonly string[];
  enabledLocales: readonly string[];
  sourceLocale: string;
}

export function normalizeLocale(input: string | null | undefined): string | null {
  if (!input) return null;
  const base = input.trim().toLowerCase().split(/[-_]/)[0] ?? '';
  return /^[a-z]{2,3}$/.test(base) ? base : null;
}

export function isEnabledLocale(
  code: string | null | undefined,
  enabledLocales: readonly string[],
): code is string {
  return !!code && enabledLocales.includes(code);
}

export function detectBrowserLocale(
  browserLocales: readonly string[],
  enabledLocales: readonly string[],
): string | null {
  for (const raw of browserLocales) {
    const code = normalizeLocale(raw);
    if (isEnabledLocale(code, enabledLocales)) return code;
  }
  return null;
}

export function resolveLocale({
  profileLocale,
  deviceLocale,
  browserLocales = [],
  enabledLocales,
  sourceLocale,
}: LocaleResolutionInput): string {
  const profile = normalizeLocale(profileLocale);
  if (isEnabledLocale(profile, enabledLocales)) return profile;

  const device = normalizeLocale(deviceLocale);
  if (isEnabledLocale(device, enabledLocales)) return device;

  const browser = detectBrowserLocale(browserLocales, enabledLocales);
  if (browser) return browser;

  return isEnabledLocale(sourceLocale, enabledLocales) ? sourceLocale : enabledLocales[0] ?? 'en';
}

export function resolveSeedLocale({
  deviceLocale,
  browserLocales = [],
  enabledLocales,
  sourceLocale,
}: Omit<LocaleResolutionInput, 'profileLocale'>): string {
  return resolveLocale({ deviceLocale, browserLocales, enabledLocales, sourceLocale });
}

export function readDeviceLocale(storage: Pick<LocaleStorage, 'getItem'>): string | null {
  try {
    return normalizeLocale(storage.getItem(DEVICE_LOCALE_KEY));
  } catch {
    return null;
  }
}

export function writeDeviceLocale(storage: Pick<LocaleStorage, 'setItem'>, locale: string): void {
  const normalized = normalizeLocale(locale);
  if (!normalized) return;
  try {
    storage.setItem(DEVICE_LOCALE_KEY, normalized);
  } catch {
    // Device preference is best-effort (private mode/storage quota).
  }
}
