#!/usr/bin/env node
import { SURFACES, pushSource, requireTxCli, requireTxToken } from './lib/transifex.mjs';

try {
  requireTxToken();
  requireTxCli();
  for (const surface of SURFACES) pushSource(surface);
  console.log('[tx] source push complete');
} catch (error) {
  console.error(`[tx] ERROR: ${error.message}`);
  process.exit(1);
}
