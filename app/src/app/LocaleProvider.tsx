/* eslint-disable react-refresh/only-export-components */
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  type ReactNode,
} from 'react';
import { useAuth } from './AuthProvider';
import { i18n, enabledLocales, sourceLocale } from '../i18n';
import {
  isEnabledLocale,
  readDeviceLocale,
  resolveLocale,
  writeDeviceLocale,
} from '../lib/i18n/locale';

interface LocaleState {
  locale: string;
  changeLocale: (next: string) => void;
}

const LocaleContext = createContext<LocaleState | undefined>(undefined);

function browserLocales(): readonly string[] {
  if (typeof navigator === 'undefined') return [];
  return navigator.languages?.length ? navigator.languages : [navigator.language];
}

function storedDeviceLocale(): string | null {
  if (typeof window === 'undefined') return null;
  return readDeviceLocale(window.localStorage);
}

export function LocaleProvider({ children }: { children: ReactNode }) {
  const { profile } = useAuth();
  const [locale, setLocale] = useState(() =>
    resolveLocale({
      profileLocale: profile?.locale,
      deviceLocale: storedDeviceLocale(),
      browserLocales: browserLocales(),
      enabledLocales,
      sourceLocale,
    }),
  );

  const applyLocale = useCallback((next: string) => {
    setLocale(next);
    void i18n.changeLanguage(next);
    if (typeof document !== 'undefined') {
      document.documentElement.lang = next;
    }
  }, []);

  useEffect(() => {
    const profileLocale = profile?.locale ?? null;
    if (isEnabledLocale(profileLocale, enabledLocales)) {
      applyLocale(profileLocale);
      return;
    }
    applyLocale(
      resolveLocale({
        profileLocale: null,
        deviceLocale: storedDeviceLocale(),
        browserLocales: browserLocales(),
        enabledLocales,
        sourceLocale,
      }),
    );
  }, [profile?.locale, applyLocale]);

  const changeLocale = useCallback(
    (next: string) => {
      if (!isEnabledLocale(next, enabledLocales)) return;
      if (typeof window !== 'undefined') {
        writeDeviceLocale(window.localStorage, next);
      }
      applyLocale(next);
    },
    [applyLocale],
  );

  const value = useMemo<LocaleState>(() => ({ locale, changeLocale }), [locale, changeLocale]);

  return <LocaleContext.Provider value={value}>{children}</LocaleContext.Provider>;
}

export function useLocale(): LocaleState {
  const ctx = useContext(LocaleContext);
  if (!ctx) throw new Error('useLocale must be used within LocaleProvider');
  return ctx;
}
