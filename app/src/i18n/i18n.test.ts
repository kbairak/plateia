import { describe, expect, it } from 'vitest';
import { i18n, initI18n } from './index';

describe('app i18n', () => {
  it('initializes and resolves flat dotted keys', () => {
    initI18n('en');
    expect(i18n.t('nav.deck')).toBe('Deck');
  });

  it('formats ICU plurals in English and Greek', async () => {
    initI18n('en');
    await i18n.changeLanguage('en');
    expect(i18n.t('postMeta.interestCount', { count: 1 })).toBe('1 interested');
    expect(i18n.t('postMeta.interestCount', { count: 2 })).toBe('2 interested');

    await i18n.changeLanguage('el');
    expect(i18n.t('postMeta.interestCount', { count: 1 })).toContain('ενδιαφέρεται');
    expect(i18n.t('postMeta.interestCount', { count: 2 })).toContain('ενδιαφέρονται');
  });

  it('falls back per key to English when Greek is missing a key', async () => {
    initI18n('el');
    await i18n.changeLanguage('el');
    i18n.addResource('en', 'translation', 'test.fallbackOnly', 'Fallback only');
    expect(i18n.t('nav.deck')).toBe('Πλατεία');
    expect(i18n.t('test.fallbackOnly')).toBe('Fallback only');
  });
});
