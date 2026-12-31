#!/usr/bin/env node
import { validateAllSurfaces } from './lib/catalogs.mjs';

const { results, errors } = validateAllSurfaces();

for (const [surface, result] of Object.entries(results)) {
  const count = Object.keys(result.catalogs[result.config.sourceLocale] ?? {}).length;
  console.log(
    `[i18n] ${surface}: source=${result.config.sourceLocale} enabled=${result.config.enabledLocales.join(',')} sourceKeys=${count}`,
  );
}

if (errors.length > 0) {
  for (const error of errors) console.error(`[i18n] ERROR: ${error}`);
  process.exit(1);
}
console.log('[i18n] catalogs OK');
