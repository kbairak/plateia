#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInstance } from 'i18next';
import ICU from 'i18next-icu';
import nunjucks from 'nunjucks';
import {
  REPO_ROOT,
  loadCatalog,
  loadSurfaceConfig,
  missingKeys,
  validateCatalogShape,
} from './lib/catalogs.mjs';

const DEFAULT_OUT_DIR = path.join(REPO_ROOT, 'landing_page/dist');
const TEMPLATES_DIR = path.join(REPO_ROOT, 'landing_page/templates');
const ASSETS_DIR = path.join(REPO_ROOT, 'landing_page');
const DEFAULT_SITE_URL = 'https://getplateia.com';
const DECK_CARD_COUNT = 3;
const LEGAL_DOCUMENTS = ['privacy', 'terms'];

function escapeJsonForScript(value) {
  return JSON.stringify(value).replace(/</g, '\\u003c').replace(/>/g, '\\u003e');
}

async function translator(locale, sourceLocale, catalogs) {
  const resources = Object.fromEntries(
    Object.entries(catalogs).map(([lng, translation]) => [lng, { translation }]),
  );
  const instance = createInstance();
  await instance.use(ICU).init({
    resources,
    lng: locale,
    fallbackLng: sourceLocale,
    supportedLngs: Object.keys(catalogs),
    keySeparator: false,
    nsSeparator: false,
    returnEmptyString: false,
    interpolation: { escapeValue: false },
    missingKeyHandler: (_lngs, _ns, key) => {
      throw new Error(`landing i18n missing key "${key}" for ${locale}`);
    },
  });
  return (key, options = {}) => instance.t(key, options);
}

function localePath(locale, sourceLocale) {
  return locale === sourceLocale ? '/' : `/${locale}/`;
}

function legalPath(document, locale, sourceLocale) {
  return locale === sourceLocale ? `/${document}` : `/${locale}/${document}`;
}

export async function buildLanding(options = {}) {
  const config = loadSurfaceConfig('landing');
  const sourceLocale = options.sourceLocale ?? config.sourceLocale;
  const enabledLocales = options.enabledLocales ?? config.enabledLocales;
  const outDir = path.resolve(options.outDir ?? DEFAULT_OUT_DIR);
  const templatesDir = options.templatesDir ?? TEMPLATES_DIR;
  const assetsDir = options.assetsDir ?? ASSETS_DIR;
  const siteUrl = (options.siteUrl ?? process.env.LANDING_SITE_URL ?? DEFAULT_SITE_URL).replace(
    /\/+$/,
    '',
  );
  const logger = options.logger ?? console;

  if (!enabledLocales.includes(sourceLocale)) {
    throw new Error('landing build: source locale must be included in enabledLocales');
  }

  const catalogs = {};
  for (const locale of enabledLocales) {
    const catalog = options.catalogs?.[locale] ?? loadCatalog('landing', locale);
    const errors = validateCatalogShape(locale, catalog, `landing/${locale}.json`);
    if (errors.length > 0) throw new Error(errors.join('\n'));
    catalogs[locale] = catalog;
  }

  const sourceCatalog = catalogs[sourceLocale];
  for (const locale of enabledLocales) {
    if (locale === sourceLocale) continue;
    if (Object.keys(catalogs[locale]).length === 0) {
      throw new Error(`landing build: enabled locale "${locale}" has zero translations`);
    }
    const missing = missingKeys(sourceCatalog, catalogs[locale]);
    if (missing.length > 0) {
      logger.warn(
        `[landing] ${locale}: ${missing.length} missing key(s), falling back to ${sourceLocale}`,
      );
    }
  }

  fs.rmSync(outDir, { recursive: true, force: true });

  const env = new nunjucks.Environment(new nunjucks.FileSystemLoader(templatesDir), {
    autoescape: true,
    throwOnUndefined: true,
  });

  const outputs = [];
  for (const locale of enabledLocales) {
    const t = await translator(locale, sourceLocale, catalogs);
    env.addGlobal('t', t);

    const legalLinks = Object.fromEntries(
      LEGAL_DOCUMENTS.map((document) => [document, legalPath(document, locale, sourceLocale)]),
    );
    const pathForLocale = localePath(locale, sourceLocale);
    const canonicalUrl = `${siteUrl}${pathForLocale}`;
    const alternates = [
      ...enabledLocales.map((alt) => ({
        hreflang: alt,
        href: `${siteUrl}${localePath(alt, sourceLocale)}`,
      })),
      { hreflang: 'x-default', href: `${siteUrl}${localePath(sourceLocale, sourceLocale)}` },
    ];
    const languageLinks = enabledLocales.map((alt) => ({
      code: alt,
      href: localePath(alt, sourceLocale),
      label: catalogs[alt][`language.${alt}`] ?? alt,
      current: alt === locale,
    }));
    const countLabels = Array.from({ length: DECK_CARD_COUNT }, (_, index) =>
      t('deck.count', { current: index + 1, total: DECK_CARD_COUNT }),
    );
    const scriptI18n = {
      saved: t('script.saved'),
      skipped: t('script.skipped'),
      countLabels,
    };

    const html = env.render('index.njk', {
      locale,
      canonicalUrl,
      alternates,
      languageLinks,
      legalLinks,
      scriptI18nJson: escapeJsonForScript(scriptI18n),
      countLabelInitial: countLabels[0],
    });

    const fileOut = path.join(outDir, locale === sourceLocale ? 'index.html' : `${locale}/index.html`);
    fs.mkdirSync(path.dirname(fileOut), { recursive: true });
    fs.writeFileSync(fileOut, html, 'utf8');
    outputs.push({
      locale,
      file: fileOut,
      canonicalUrl,
      alternates,
      languageLinks,
      scriptI18n,
    });

    for (const document of LEGAL_DOCUMENTS) {
      const legalCanonicalPath = legalPath(document, locale, sourceLocale);
      const legalCanonicalUrl = `${siteUrl}${legalCanonicalPath}`;
      const legalAlternates = [
        ...enabledLocales.map((alt) => ({
          hreflang: alt,
          href: `${siteUrl}${legalPath(document, alt, sourceLocale)}`,
        })),
        {
          hreflang: 'x-default',
          href: `${siteUrl}${legalPath(document, sourceLocale, sourceLocale)}`,
        },
      ];
      const legalLanguageLinks = enabledLocales.map((alt) => ({
        code: alt,
        href: legalPath(document, alt, sourceLocale),
        label: catalogs[alt][`language.${alt}`] ?? alt,
        current: alt === locale,
      }));
      const legalHtml = env.render(`legal/${document}-${locale}.njk`, {
        locale,
        document,
        canonicalUrl: legalCanonicalUrl,
        alternates: legalAlternates,
        languageLinks: legalLanguageLinks,
        legalLinks,
        localeHome: pathForLocale,
        pageTitle: t(`legal.${document}.metaTitle`),
        heading: t(`legal.${document}.heading`),
        metaDescription: t(`legal.${document}.metaDescription`),
      });
      const legalOut = path.join(
        outDir,
        locale === sourceLocale ? `${document}.html` : `${locale}/${document}.html`,
      );
      fs.mkdirSync(path.dirname(legalOut), { recursive: true });
      fs.writeFileSync(legalOut, legalHtml, 'utf8');
      outputs.push({
        locale,
        document,
        file: legalOut,
        canonicalUrl: legalCanonicalUrl,
        alternates: legalAlternates,
        languageLinks: legalLanguageLinks,
      });
    }
  }

  for (const asset of ['styles.css', 'script.js', 'favicon.svg']) {
    const src = path.join(assetsDir, asset);
    if (fs.existsSync(src)) {
      fs.mkdirSync(outDir, { recursive: true });
      fs.copyFileSync(src, path.join(outDir, asset));
    }
  }

  const fontsDir = path.join(assetsDir, 'fonts');
  if (fs.existsSync(fontsDir)) {
    fs.cpSync(fontsDir, path.join(outDir, 'fonts'), { recursive: true });
  }

  logger.log(
    `[landing] built ${enabledLocales.join(', ')} -> ${path.relative(REPO_ROOT, outDir) || outDir}`,
  );
  return outputs;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const outIndex = process.argv.indexOf('--out');
  const outDir = outIndex >= 0 ? process.argv[outIndex + 1] : undefined;
  buildLanding({ outDir }).catch((error) => {
    console.error(`[landing] ERROR: ${error.message}`);
    process.exit(1);
  });
}
