import type { Plugin } from 'vite';
import fs from 'node:fs';
import path from 'node:path';

const VIRTUAL_ID = 'virtual:i18n-catalogs';
const RESOLVED_ID = `\0${VIRTUAL_ID}`;

/**
 * Bundles only the locales listed in app/i18n.config.json. Emitting the
 * catalogs as module data (rather than importing every JSON file) keeps
 * disabled locales out of the build and keeps the catalogs in the JS chunks
 * that the service worker precaches.
 */
function i18nCatalogsPlugin(appRoot: string = process.cwd()): Plugin {
  const configPath = path.join(appRoot, 'i18n.config.json');
  const catalogDir = path.join(appRoot, 'src/i18n/locales');

  return {
    name: 'plateia-i18n-catalogs',
    resolveId(id) {
      if (id === VIRTUAL_ID) return RESOLVED_ID;
      return null;
    },
    load(id) {
      if (id !== RESOLVED_ID) return null;
      const config = JSON.parse(fs.readFileSync(configPath, 'utf8')) as {
        sourceLocale: string;
        enabledLocales: string[];
      };
      if (!config.enabledLocales.includes(config.sourceLocale)) {
        throw new Error('i18n.config.json: sourceLocale must be in enabledLocales');
      }
      const catalogs: Record<string, Record<string, string>> = {};
      for (const locale of config.enabledLocales) {
        const file = path.join(catalogDir, `${locale}.json`);
        if (!fs.existsSync(file)) {
          throw new Error(`i18n: missing catalog for enabled locale "${locale}" at ${file}`);
        }
        catalogs[locale] = JSON.parse(fs.readFileSync(file, 'utf8')) as Record<string, string>;
      }
      return `
export const sourceLocale = ${JSON.stringify(config.sourceLocale)};
export const enabledLocales = ${JSON.stringify(config.enabledLocales)};
export const catalogs = ${JSON.stringify(catalogs)};
`;
    },
  };
}

export { i18nCatalogsPlugin };
