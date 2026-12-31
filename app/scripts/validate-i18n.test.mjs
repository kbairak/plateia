import { describe, expect, it } from 'vitest';
import { validateCatalogShape } from './lib/catalogs.mjs';

describe('catalog validation', () => {
  it('accepts valid ICU and _html keys', () => {
    expect(
      validateCatalogShape(
        'el',
        {
          'chats.count': '{count, plural, one {# συνομιλία} other {# συνομιλίες}}',
          'hero.copy_html': 'Plateia <strong>βοηθά</strong>',
        },
        'test',
      ),
    ).toEqual([]);
  });

  it('rejects malformed ICU, non-string values, invalid keys, and raw HTML in normal keys', () => {
    const errors = validateCatalogShape(
      'en',
      {
        'Bad Key': 'x',
        empty: '',
        num: 3,
        broken: '{count, plural,',
        html: '<em>x</em>',
      },
      'test',
    );
    expect(errors.length).toBeGreaterThanOrEqual(5);
    expect(errors.join('\n')).toMatch(/invalid key/);
    expect(errors.join('\n')).toMatch(/non-empty string/);
    expect(errors.join('\n')).toMatch(/invalid ICU/);
    expect(errors.join('\n')).toMatch(/raw HTML/);
  });
});
