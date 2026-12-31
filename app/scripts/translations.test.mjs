import { afterEach, describe, expect, it } from 'vitest';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  buildPullArgs,
  buildPushArgs,
  findSurfaceResource,
  loadTxConfig,
  pullMode,
  pullSurface,
  pushSource,
  requireTxCli,
  requireTxToken,
} from './lib/transifex.mjs';
import { validateCatalogShape } from './lib/catalogs.mjs';

const tempDirs = [];
function tempDir() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plateia-tx-'));
  tempDirs.push(dir);
  return dir;
}
afterEach(() => {
  for (const dir of tempDirs.splice(0)) fs.rmSync(dir, { recursive: true, force: true });
});

const logger = { log() {}, warn() {} };
const txConfig = [
  {
    header: 'o:org:p:plateia-app:r:app',
    project: 'plateia-app',
    resource: 'app',
    resourceId: 'plateia-app.app',
    values: { resource_name: 'app' },
  },
  {
    header: 'o:org:p:plateia-landing-page:r:landing',
    project: 'plateia-landing-page',
    resource: 'landing',
    resourceId: 'plateia-landing-page.landing',
    values: { resource_name: 'landing' },
  },
];
const surfaceConfig = { sourceLocale: 'en', enabledLocales: ['en', 'el'] };

describe('transifex config and args', () => {
  it('maps the two surfaces to separate projects from .tx/config', () => {
    const parsed = loadTxConfig();
    expect(findSurfaceResource('app', parsed).resourceId).toBe('plateia-app.app');
    expect(findSurfaceResource('landing', parsed).resourceId).toBe(
      'plateia-landing-page.landing',
    );
  });

  it('builds push and pull commands with exact CLI flags', () => {
    expect(buildPushArgs('app', txConfig)).toEqual([
      'push',
      '--source',
      '--force',
      'plateia-app.app',
    ]);
    expect(
      buildPullArgs({
        surface: 'landing',
        mode: 'onlyreviewed',
        locales: ['el'],
        txConfig,
        logger,
      }),
    ).toEqual([
      'pull',
      '--force',
      '--mode',
      'onlyreviewed',
      '--languages',
      'el',
      'plateia-landing-page.landing',
    ]);
  });

  it('selects pull modes and allows proofread override', () => {
    expect(pullMode('all', {})).toBe('onlytranslated');
    expect(pullMode('reviewed', {})).toBe('onlyreviewed');
    expect(pullMode('reviewed', { TX_REVIEWED_MODE: 'onlyproofread' })).toBe('onlyproofread');
    expect(() => pullMode('bogus', {})).toThrow(/Unknown pull mode/);
  });

  it('fails clearly when token or CLI is missing', () => {
    expect(() => requireTxToken({})).toThrow(/TX_TOKEN/);
    expect(() =>
      requireTxCli({
        runner: () => {
          const error = new Error('spawn tx ENOENT');
          error.message = 'Transifex CLI (`tx`) not found.';
          throw error;
        },
      }),
    ).toThrow(/not found/);
  });
});

describe('transifex pull/push behavior', () => {
  it('pushes validated source catalogs', () => {
    const calls = [];
    const runner = (args) => {
      calls.push(args);
      return '';
    };
    pushSource('app', { runner, logger, txConfig });
    pushSource('landing', { runner, logger, txConfig });
    expect(calls).toEqual([
      ['push', '--source', '--force', 'plateia-app.app'],
      ['push', '--source', '--force', 'plateia-landing-page.landing'],
    ]);
  });

  it('pulls all translated output into enabled locale files', () => {
    const catalogDir = tempDir();
    const calls = [];
    const runner = (args) => {
      calls.push(args);
      fs.writeFileSync(
        path.join(catalogDir, 'el.json'),
        JSON.stringify({ 'nav.deck': 'Πλατεία' }),
      );
    };
    const result = pullSurface('app', {
      mode: 'all',
      runner,
      logger,
      surfaceConfig,
      catalogDir,
      txConfig,
    });
    expect(calls[0]).toEqual([
      'pull',
      '--force',
      '--mode',
      'onlytranslated',
      '--languages',
      'el',
      'plateia-app.app',
    ]);
    expect(result.locales).toEqual(['el']);
    expect(fs.existsSync(path.join(catalogDir, 'el.json'))).toBe(true);
  });

  it('pulls reviewed only and fails/restores when zero reviewed translations are returned', () => {
    const catalogDir = tempDir();
    const original = JSON.stringify({ 'nav.deck': 'Παλιό' });
    fs.writeFileSync(path.join(catalogDir, 'el.json'), original);
    const runner = () => {};
    expect(() =>
      pullSurface('app', {
        mode: 'reviewed',
        runner,
        logger,
        surfaceConfig,
        catalogDir,
        txConfig,
      }),
    ).toThrow(/zero reviewed/);
    expect(fs.readFileSync(path.join(catalogDir, 'el.json'), 'utf8')).toBe(original);

    const reviewedRunner = () => {
      fs.writeFileSync(
        path.join(catalogDir, 'el.json'),
        JSON.stringify({ 'nav.deck': 'Πλατεία' }),
      );
    };
    const result = pullSurface('app', {
      mode: 'reviewed',
      runner: reviewedRunner,
      logger,
      surfaceConfig,
      catalogDir,
      txConfig,
    });
    expect(result.locales).toEqual(['el']);
  });
});

describe('catalog shape validation', () => {
  it('rejects malformed ICU and ordinary HTML, but allows _html keys', () => {
    expect(validateCatalogShape('en', { 'a.b': '{count, plural,' }, 'x')).toEqual(
      expect.arrayContaining([expect.stringMatching(/invalid ICU/)]),
    );
    expect(validateCatalogShape('en', { 'a.b': '<b>no</b>' }, 'x')).toEqual(
      expect.arrayContaining([expect.stringMatching(/raw HTML/)]),
    );
    expect(validateCatalogShape('en', { 'a.b_html': '<b>yes</b>' }, 'x')).toEqual([]);
  });
});
