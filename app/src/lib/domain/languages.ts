import ISO6391 from 'iso-639-1';

export interface LanguageOption {
  code: string;
  name: string;
}

/** Full ISO 639-1 set (184 codes), sorted by native name. */
export const LANGUAGE_OPTIONS: LanguageOption[] = ISO6391.getAllCodes()
  .map((code) => ({ code, name: ISO6391.getNativeName(code) || ISO6391.getName(code) || code }))
  .sort((a, b) => a.name.localeCompare(b.name));

const BY_CODE = new Map(LANGUAGE_OPTIONS.map((option) => [option.code, option]));

export function isValidLanguage(code: string): boolean {
  return BY_CODE.has(code);
}

export function labelForLanguage(code: string): string {
  return BY_CODE.get(code)?.name ?? code;
}

/** Map BCP-47 locales ("el-GR", "en_US") to bare ISO 639-1 codes, dropping unknowns. */
export function localesToLanguageCodes(locales: readonly string[]): string[] {
  const codes = new Set<string>();
  for (const locale of locales) {
    const base = locale.split(/[-_]/)[0]?.toLowerCase();
    if (base && isValidLanguage(base)) codes.add(base);
  }
  return [...codes];
}

type Translate = (key: string) => string;

export function languageSummary(
  codes: string[] | null | undefined,
  t: Translate,
): string {
  if (!codes || codes.length === 0) return t('languages.any');
  if (codes.length <= 2) return codes.map(labelForLanguage).join(', ');
  return `${codes.slice(0, 2).map(labelForLanguage).join(', ')} +${codes.length - 2}`;
}

export function searchLanguages(query: string): LanguageOption[] {
  const q = query.trim().toLowerCase();
  if (!q) return LANGUAGE_OPTIONS;
  return LANGUAGE_OPTIONS.filter(
    (option) => option.name.toLowerCase().includes(q) || option.code.includes(q),
  );
}
