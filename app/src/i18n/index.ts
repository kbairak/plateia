import i18n from 'i18next';
import { initReactI18next } from 'react-i18next';
import ICU from 'i18next-icu';
import { catalogs, enabledLocales, sourceLocale } from 'virtual:i18n-catalogs';

let initialized = false;

export function initI18n(locale: string) {
  if (initialized) {
    void i18n.changeLanguage(locale);
    return i18n;
  }

  const resources = Object.fromEntries(
    Object.entries(catalogs).map(([lng, translation]) => [lng, { translation }]),
  );

  void i18n
    .use(ICU)
    .use(initReactI18next)
    .init({
      resources,
      lng: locale,
      fallbackLng: sourceLocale,
      supportedLngs: enabledLocales,
      keySeparator: false,
      nsSeparator: false,
      returnEmptyString: false,
      interpolation: { escapeValue: false },
      react: { useSuspense: false },
      missingKeyHandler: (lngs, _ns, key) => {
        const message = `[i18n] missing key "${key}" for ${lngs.join(',')}`;
        if (import.meta.env.MODE === 'test') throw new Error(message);
        if (import.meta.env.DEV) console.error(message);
      },
    });

  initialized = true;
  return i18n;
}

export { i18n, enabledLocales, sourceLocale };
