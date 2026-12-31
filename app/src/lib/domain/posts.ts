export const POST_TEXT_MAX = 500;

export interface TtlOption {
  labelKey: string;
  seconds: number;
}

export const TTL_OPTIONS: TtlOption[] = [
  { labelKey: 'ttl.5m', seconds: 300 },
  { labelKey: 'ttl.30m', seconds: 1800 },
  { labelKey: 'ttl.1h', seconds: 3600 },
  { labelKey: 'ttl.3h', seconds: 10800 },
  { labelKey: 'ttl.6h', seconds: 21600 },
  { labelKey: 'ttl.12h', seconds: 43200 },
  { labelKey: 'ttl.1d', seconds: 86400 },
  { labelKey: 'ttl.3d', seconds: 259200 },
  { labelKey: 'ttl.7d', seconds: 604800 },
  { labelKey: 'ttl.14d', seconds: 1209600 },
  { labelKey: 'ttl.30d', seconds: 2592000 },
];

export const MAX_TTL_SECONDS = 2592000;

export function isValidTtl(seconds: number): boolean {
  return TTL_OPTIONS.some((option) => option.seconds === seconds);
}

/** Returns an error code, or null when valid. */
export function validatePostText(text: string): string | null {
  const trimmed = text.trim();
  if (trimmed.length === 0) return "empty";
  if (text.length > POST_TEXT_MAX) return "too_long";
  return null;
}

const UNITS: Array<[Intl.RelativeTimeFormatUnit, number]> = [
  ["day", 86400000],
  ["hour", 3600000],
  ["minute", 60000],
];

export function relativeTime(iso: string, nowMs: number = Date.now(), locale = 'en'): string {
  const then = new Date(iso).getTime();
  if (Number.isNaN(then)) return "";
  const diff = then - nowMs;
  const rtf = new Intl.RelativeTimeFormat(locale, { numeric: "auto" });
  const abs = Math.abs(diff);
  for (const [unit, ms] of UNITS) {
    if (abs >= ms) return rtf.format(Math.round(diff / ms), unit);
  }
  return rtf.format(Math.round(diff / 1000), "second");
}

/** Human label for how long until a post expires. */
export function expiryLabel(
  iso: string,
  nowMs: number,
  locale: string,
  t: (key: string, options?: Record<string, unknown>) => string,
): string {
  const ms = new Date(iso).getTime() - nowMs;
  if (Number.isNaN(ms)) return "";
  if (ms <= 0) return t('postStatus.expiredLabel');
  return t('postStatus.expires', { time: relativeTime(iso, nowMs, locale) });
}
