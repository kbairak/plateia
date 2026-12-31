#!/usr/bin/env node
import { SURFACES, pullSurface, requireTxCli, requireTxToken } from './lib/transifex.mjs';

const modeIndex = process.argv.indexOf('--mode');
const mode = modeIndex >= 0 ? process.argv[modeIndex + 1] : null;

try {
  if (mode !== 'all' && mode !== 'reviewed') {
    throw new Error('Usage: node scripts/translations-pull.mjs --mode all|reviewed');
  }
  requireTxToken();
  requireTxCli();
  for (const surface of SURFACES) pullSurface(surface, { mode });
  console.log(`[tx] ${mode} pull complete`);
} catch (error) {
  console.error(`[tx] ERROR: ${error.message}`);
  process.exit(1);
}
