import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import IntlMessageFormat from 'intl-messageformat';

const HERE = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(HERE, '../../..');

export const SURFACES = {
  app: {
    config: 'app/i18n.config.json',
    catalogDir: 'app/src/i18n/locales',
  },
  landing: {
    config: 'landing_page/i18n.config.json',
    catalogDir: 'landing_page/i18n',
  },
};

const KEY_RE = /^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)*$/;
const HTML_KEY_SUFFIX = '_html';

function readJsonFile(filePath) {
  let raw;
  try {
    raw = fs.readFileSync(filePath, 'utf8');
  } catch {
    throw new Error(`Missing file: ${path.relative(REPO_ROOT, filePath)}`);
  }
  try {
    return JSON.parse(raw);
  } catch (err) {
    throw new Error(`Malformed JSON in ${path.relative(REPO_ROOT, filePath)}: ${err.message}`);
  }
}

export function surfacePaths(surface) {
  const spec = SURFACES[surface];
  if (!spec) throw new Error(`Unknown surface: ${surface}`);
  return {
    configPath: path.join(REPO_ROOT, spec.config),
    catalogDir: path.join(REPO_ROOT, spec.catalogDir),
  };
}

export function loadSurfaceConfig(surface) {
  const { configPath } = surfacePaths(surface);
  const config = readJsonFile(configPath);
  if (!config || typeof config !== 'object' || Array.isArray(config)) {
    throw new Error(`Invalid surface config: ${path.relative(REPO_ROOT, configPath)}`);
  }
  const { sourceLocale, enabledLocales } = config;
  if (typeof sourceLocale !== 'string' || !sourceLocale) {
    throw new Error(`Missing sourceLocale in ${path.relative(REPO_ROOT, configPath)}`);
  }
  if (!Array.isArray(enabledLocales) || enabledLocales.length === 0) {
    throw new Error(`Missing enabledLocales in ${path.relative(REPO_ROOT, configPath)}`);
  }
  if (!enabledLocales.every((locale) => typeof locale === 'string' && locale.length > 0)) {
    throw new Error(`Invalid enabledLocales in ${path.relative(REPO_ROOT, configPath)}`);
  }
  if (!enabledLocales.includes(sourceLocale)) {
    throw new Error(`sourceLocale "${sourceLocale}" must be included in enabledLocales`);
  }
  if (new Set(enabledLocales).size !== enabledLocales.length) {
    throw new Error(`Duplicate entries in enabledLocales in ${path.relative(REPO_ROOT, configPath)}`);
  }
  return { ...config, enabledLocales: [...enabledLocales] };
}

export function catalogPath(surface, locale) {
  return path.join(surfacePaths(surface).catalogDir, `${locale}.json`);
}

export function loadCatalog(surface, locale) {
  const filePath = catalogPath(surface, locale);
  const data = readJsonFile(filePath);
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    throw new Error(`Catalog must be a JSON object: ${path.relative(REPO_ROOT, filePath)}`);
  }
  return data;
}

export function validateCatalogShape(locale, catalog, label) {
  const errors = [];
  for (const [key, value] of Object.entries(catalog)) {
    if (!KEY_RE.test(key)) {
      errors.push(`${label}: invalid key "${key}"`);
      continue;
    }
    if (typeof value !== 'string' || value.trim().length === 0) {
      errors.push(`${label}: key "${key}" must be a non-empty string`);
      continue;
    }
    if (!key.endsWith(HTML_KEY_SUFFIX) && /[<>]/.test(value)) {
      errors.push(`${label}: key "${key}" contains raw HTML; use a *_html key for trusted markup`);
      continue;
    }
    try {
      new IntlMessageFormat(value, locale);
    } catch (err) {
      errors.push(`${label}: key "${key}" has invalid ICU message: ${err.message}`);
    }
  }
  return errors;
}

export function missingKeys(source, catalog) {
  return Object.keys(source).filter((key) => !(key in catalog));
}

export function validateSurface(surface, { logger = console } = {}) {
  const config = loadSurfaceConfig(surface);
  const catalogs = {};
  const errors = [];
  const missing = {};

  for (const locale of config.enabledLocales) {
    let catalog;
    try {
      catalog = loadCatalog(surface, locale);
    } catch (err) {
      errors.push(err.message);
      continue;
    }
    catalogs[locale] = catalog;
    errors.push(...validateCatalogShape(locale, catalog, `${surface}/${locale}.json`));
  }

  const source = catalogs[config.sourceLocale];
  if (!source) {
    errors.push(`${surface}: missing source catalog ${config.sourceLocale}.json`);
  }

  for (const locale of config.enabledLocales) {
    if (locale === config.sourceLocale) continue;
    const catalog = catalogs[locale];
    if (!catalog) continue;
    if (Object.keys(catalog).length === 0) {
      errors.push(
        `${surface}: enabled locale "${locale}" has zero translations; remove it from enabledLocales or pull reviewed translations`,
      );
    }
    if (source) {
      const keys = missingKeys(source, catalog);
      missing[locale] = keys;
      if (keys.length > 0) {
        logger.warn(`${surface}/${locale}: ${keys.length} missing key(s), falling back to ${config.sourceLocale}`);
      }
    }
  }

  return { config, catalogs, errors, missing };
}

export function validateAllSurfaces({ logger = console } = {}) {
  const results = {};
  const errors = [];
  for (const surface of Object.keys(SURFACES)) {
    const result = validateSurface(surface, { logger });
    results[surface] = result;
    errors.push(...result.errors);
  }
  return { results, errors };
}
