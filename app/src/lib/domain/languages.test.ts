import { describe, expect, it } from 'vitest';
import {
  LANGUAGE_OPTIONS,
  isValidLanguage,
  labelForLanguage,
  languageSummary,
  localesToLanguageCodes,
  searchLanguages,
} from './languages';

describe('LANGUAGE_OPTIONS', () => {
  it('is the full ISO 639-1 set and shaped as { code, name }', () => {
    expect(LANGUAGE_OPTIONS.length).toBeGreaterThanOrEqual(180);
    for (const option of LANGUAGE_OPTIONS) {
      expect(option.code).toMatch(/^[a-z]{2}$/);
      expect(option.name.length).toBeGreaterThan(0);
    }
  });
  it('validates known codes', () => {
    expect(isValidLanguage('el')).toBe(true);
    expect(isValidLanguage('zz')).toBe(false);
  });
});

describe('localesToLanguageCodes', () => {
  it('maps BCP-47 locales to bare codes and drops unknowns', () => {
    expect(localesToLanguageCodes(['el-GR', 'en_US', 'zz-ZZ'])).toEqual(['el', 'en']);
  });
  it('dedupes', () => {
    expect(localesToLanguageCodes(['en-US', 'en-GB'])).toEqual(['en']);
  });
});

const t = (key: string) => (key === 'languages.any' ? 'Any language' : key);

describe('languageSummary', () => {
  it('describes any/none', () => {
    expect(languageSummary(null, t)).toBe('Any language');
    expect(languageSummary([], t)).toBe('Any language');
  });
  it('summarises a couple and collapses the rest', () => {
    expect(languageSummary(['el'], t)).toBe(labelForLanguage('el'));
    expect(languageSummary(['el', 'en', 'de'], t)).toContain('+1');
  });
});

describe('searchLanguages', () => {
  it('filters by name or code', () => {
    const byCode = searchLanguages('el');
    expect(byCode.some((o) => o.code === 'el')).toBe(true);
    expect(searchLanguages('zzzzz')).toHaveLength(0);
  });
});
