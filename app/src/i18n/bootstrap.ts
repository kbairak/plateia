import { initI18n } from './index';
import { readDeviceLocale, resolveLocale } from '../lib/i18n/locale';
import { enabledLocales, sourceLocale } from 'virtual:i18n-catalogs';

export function initialLocale(): string {
  const deviceLocale =
    typeof window !== 'undefined' ? readDeviceLocale(window.localStorage) : null;
  const browserLocales =
    typeof navigator !== 'undefined'
      ? navigator.languages?.length
        ? navigator.languages
        : [navigator.language]
      : [];
  return resolveLocale({
    profileLocale: null,
    deviceLocale,
    browserLocales,
    enabledLocales,
    sourceLocale,
  });
}

export function initAppI18n(): string {
  const locale = initialLocale();
  initI18n(locale);
  if (typeof document !== 'undefined') {
    document.documentElement.lang = locale;
  }
  return locale;
}
