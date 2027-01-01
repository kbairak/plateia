import { afterEach, describe, expect, it } from 'vitest';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { buildLanding } from './build-landing.mjs';
import { loadCatalog } from './lib/catalogs.mjs';

const tempDirs = [];
function tempDir() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plateia-landing-'));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  for (const dir of tempDirs.splice(0)) fs.rmSync(dir, { recursive: true, force: true });
});

describe('landing build', () => {
  it('produces static English root and Greek /el/ pages with SEO metadata and switcher', async () => {
    const outDir = tempDir();
    await buildLanding({ outDir, enabledLocales: ['en', 'el'], logger: { log() {}, warn() {} } });

    const en = fs.readFileSync(path.join(outDir, 'index.html'), 'utf8');
    const el = fs.readFileSync(path.join(outDir, 'el/index.html'), 'utf8');

    expect(en).toContain('<html lang="en">');
    expect(el).toContain('<html lang="el">');
    expect(en).toContain('Make new friends');
    expect(el).toContain('Κάντε νέες φιλίες');
    expect(en).toContain('rel="canonical" href="https://getplateia.com/"');
    expect(el).toContain('rel="canonical" href="https://getplateia.com/el/"');
    expect(el).toContain('hreflang="en" href="https://getplateia.com/"');
    expect(el).toContain('hreflang="el" href="https://getplateia.com/el/"');
    expect(el).toContain('hreflang="x-default" href="https://getplateia.com/"');
    expect(el).toContain('href="/"');
    expect(el).toContain('href="/el/"');
    expect(el).toContain('lang="el"');
    expect(el).toContain('Αποθηκεύτηκε στα Ενδιαφέροντα');
    expect(el).toContain('1 από 3');
    expect(fs.readFileSync(path.join(outDir, 'script.js'), 'utf8')).not.toContain(
      'Saved to Interested',
    );
    expect(fs.existsSync(path.join(outDir, 'styles.css'))).toBe(true);
    expect(fs.existsSync(path.join(outDir, 'favicon.svg'))).toBe(true);
    expect(el).not.toMatch(/https?:\/\/(?:rest\.)?api\.transifex\.com/);

    const privacyEn = fs.readFileSync(path.join(outDir, 'privacy.html'), 'utf8');
    const privacyEl = fs.readFileSync(path.join(outDir, 'el/privacy.html'), 'utf8');
    const termsEn = fs.readFileSync(path.join(outDir, 'terms.html'), 'utf8');
    const termsEl = fs.readFileSync(path.join(outDir, 'el/terms.html'), 'utf8');
    expect(privacyEn).toContain('<html lang="en">');
    expect(privacyEl).toContain('<html lang="el">');
    expect(privacyEn).toContain('Privacy Policy');
    expect(privacyEl).toContain('Πολιτική Απορρήτου');
    expect(termsEn).toContain('Terms of Use');
    expect(termsEl).toContain('Όροι Χρήσης');
    const docsEn = fs.readFileSync(path.join(outDir, 'docs/index.html'), 'utf8');
    const docsEl = fs.readFileSync(path.join(outDir, 'el/docs/index.html'), 'utf8');
    expect(docsEn).toContain('<html lang="en">');
    expect(docsEn).toContain('The Plateia guide');
    expect(docsEn).toContain('rel="canonical" href="https://getplateia.com/docs/"');
    expect(docsEn).toContain('hreflang="en" href="https://getplateia.com/docs/"');
    expect(docsEn).toContain('hreflang="el" href="https://getplateia.com/el/docs/"');
    expect(docsEn).toContain('hreflang="x-default" href="https://getplateia.com/docs/"');
    expect(docsEn).toContain('href="/el/docs/"');
    expect(docsEn).toContain('href="/privacy"');
    expect(docsEn).toContain('href="/terms"');
    expect(docsEn).toContain('src="/docs/img/en/deck.png"');
    expect(docsEl).toContain('<html lang="el">');
    expect(docsEl).toContain('Ο οδηγός του Plateia');
    expect(docsEl).toContain('rel="canonical" href="https://getplateia.com/el/docs/"');
    expect(docsEl).toContain('hreflang="en" href="https://getplateia.com/docs/"');
    expect(docsEl).toContain('hreflang="el" href="https://getplateia.com/el/docs/"');
    expect(docsEl).toContain('href="/docs/"');
    expect(docsEl).toContain('href="/el/privacy"');
    expect(docsEl).toContain('src="/docs/img/el/deck.png"');
    expect(fs.existsSync(path.join(outDir, 'docs/img/en/deck.png'))).toBe(true);
    expect(fs.existsSync(path.join(outDir, 'docs/img/el/deck.png'))).toBe(true);
    expect(fs.existsSync(path.join(outDir, 'docs/img/en/onboarding.png'))).toBe(true);
    expect(fs.existsSync(path.join(outDir, 'docs/img/el/onboarding.png'))).toBe(true);
    expect(en).toContain('href="/docs/"');
    expect(el).toContain('href="/el/docs/"');
    expect(privacyEn).toContain('href="/docs/"');
    expect(privacyEl).toContain('href="/el/docs/"');
    expect(termsEn).toContain('href="/docs/"');
    expect(privacyEn).toContain('rel="canonical" href="https://getplateia.com/privacy"');
    expect(privacyEl).toContain('rel="canonical" href="https://getplateia.com/el/privacy"');
    expect(privacyEn).toContain('hreflang="el" href="https://getplateia.com/el/privacy"');
    expect(privacyEl).toContain('href="/privacy"');
    expect(termsEl).toContain('href="/el/privacy"');
    expect(en).toContain('href="/privacy"');
    expect(el).toContain('href="/el/privacy"');
    expect(el).toContain('href="/el/terms"');
    expect(en).toContain('href="mailto:info@getplateia.com"');
    expect(fs.existsSync(path.join(outDir, 'fonts/dm-sans-latin.woff2'))).toBe(true);
    expect(fs.readFileSync(path.join(outDir, 'styles.css'), 'utf8')).toContain(
      "url('/fonts/dm-sans-latin.woff2')",
    );
    for (const html of [en, el, privacyEn, privacyEl, termsEn, termsEl]) {
      expect(html).not.toContain('fonts.googleapis.com');
      expect(html).not.toContain('fonts.gstatic.com');
    }
  });

  it('docs pages have unique ids, identical section anchors, and resolving fragments', async () => {
    const outDir = tempDir();
    await buildLanding({ outDir, enabledLocales: ['en', 'el'], logger: { log() {}, warn() {} } });
    const docsEn = fs.readFileSync(path.join(outDir, 'docs/index.html'), 'utf8');
    const docsEl = fs.readFileSync(path.join(outDir, 'el/docs/index.html'), 'utf8');
    for (const docs of [docsEn, docsEl]) {
      const ids = [...docs.matchAll(/\sid="([^"]+)"/g)].map((match) => match[1]);
      expect(new Set(ids).size).toBe(ids.length);
      const fragmentHrefs = [...docs.matchAll(/href="#([^"]+)"/g)].map((match) => match[1]);
      for (const fragment of fragmentHrefs) expect(ids).toContain(fragment);
      const sectionIds = [...docs.matchAll(/<section class="docs-section" id="([^"]+)"/g)].map(
        (match) => match[1],
      );
      expect(sectionIds.length).toBeGreaterThan(1);
      for (const sectionId of sectionIds) expect(fragmentHrefs).toContain(sectionId);
    }
    const sectionIds = (docs) =>
      [...docs.matchAll(/<section class="docs-section" id="([^"]+)"/g)].map((match) => match[1]);
    expect(sectionIds(docsEl)).toEqual(sectionIds(docsEn));
  });

  it('keeps autoescaping for normal strings and allows trusted _html only', async () => {
    const outDir = tempDir();
    const en = loadCatalog('landing', 'en');
    const el = loadCatalog('landing', 'el');
    await buildLanding({
      outDir,
      enabledLocales: ['en', 'el'],
      catalogs: {
        en: { ...en, 'meta.description': 'A & B' },
        el,
      },
      logger: { log() {}, warn() {} },
    });
    const html = fs.readFileSync(path.join(outDir, 'index.html'), 'utf8');
    expect(html).toContain('content="A &amp; B"');
    expect(html).toContain('<em>square</em>');
  });

  it('omits /el and Greek from the switcher when Greek is disabled', async () => {
    const outDir = tempDir();
    await buildLanding({ outDir, enabledLocales: ['en'], logger: { log() {}, warn() {} } });
    const html = fs.readFileSync(path.join(outDir, 'index.html'), 'utf8');
    expect(fs.existsSync(path.join(outDir, 'el/index.html'))).toBe(false);
    expect(fs.existsSync(path.join(outDir, 'privacy.html'))).toBe(true);
    expect(fs.existsSync(path.join(outDir, 'el/privacy.html'))).toBe(false);
    expect(html).not.toContain('hreflang="el"');
    expect(html).not.toContain('lang="el"');
    expect(html).toContain('href="/"');
  });

  it('rejects malformed ICU or raw HTML in normal keys', async () => {
    const outDir = tempDir();
    const en = loadCatalog('landing', 'en');
    await expect(
      buildLanding({
        outDir,
        enabledLocales: ['en'],
        catalogs: { en: { ...en, 'hero.lede_html': '{count, plural,' } },
        logger: { log() {}, warn() {} },
      }),
    ).rejects.toThrow(/invalid ICU/);
    await expect(
      buildLanding({
        outDir,
        enabledLocales: ['en'],
        catalogs: { en: { ...en, 'meta.title': '<b>x</b>' } },
        logger: { log() {}, warn() {} },
      }),
    ).rejects.toThrow(/raw HTML/);
  });
});
