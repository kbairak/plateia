import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  REPO_ROOT,
  catalogPath,
  loadSurfaceConfig,
  surfacePaths,
  validateCatalogShape,
  validateSurface,
} from './catalogs.mjs';

const SURFACES = ['app', 'landing'];

export function requireTxToken(env = process.env) {
  if (!env.TX_TOKEN) {
    throw new Error(
      'TX_TOKEN is not set. Create a Transifex API token and export TX_TOKEN before running this target.',
    );
  }
}

function defaultRunner(args, { cwd = REPO_ROOT, env = process.env } = {}) {
  const result = spawnSync('tx', args, {
    cwd,
    env,
    encoding: 'utf8',
  });
  if (result.error) {
    if (result.error.code === 'ENOENT') {
      throw new Error(
        'Transifex CLI (`tx`) not found. Install it from https://github.com/transifex/cli and retry.',
      );
    }
    throw new Error(`Could not run tx: ${result.error.message}`);
  }
  if (result.status !== 0) {
    const details = (result.stderr || result.stdout || '').trim();
    throw new Error(`tx ${args.join(' ')} failed (exit ${result.status})${details ? `: ${details}` : ''}`);
  }
  return result.stdout ?? '';
}

export function requireTxCli({ runner } = {}) {
  try {
    const out = (runner ?? defaultRunner)(['--version']);
    return String(out).trim();
  } catch (error) {
    if (String(error.message).includes('tx`) not found')) throw error;
    throw new Error(`Transifex CLI is not usable: ${error.message}`);
  }
}

export function loadTxConfig(cwd = REPO_ROOT) {
  const file = path.join(cwd, '.tx/config');
  let raw;
  try {
    raw = fs.readFileSync(file, 'utf8');
  } catch {
    throw new Error('Missing .tx/config at repo root');
  }
  const sections = [];
  let current = null;
  for (const line of raw.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#')) continue;
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      const header = trimmed.slice(1, -1);
      const match = /^o:([^:]+):p:([^:]+):r:(.+)$/.exec(header);
      current = {
        header,
        organization: match?.[1] ?? null,
        project: match?.[2] ?? null,
        resource: match?.[3] ?? null,
        resourceId: match ? `${match[2]}.${match[3]}` : null,
        values: {},
      };
      if (match) sections.push(current);
      continue;
    }
    if (!current) continue;
    const eq = trimmed.indexOf('=');
    if (eq === -1) continue;
    current.values[trimmed.slice(0, eq).trim()] = trimmed.slice(eq + 1).trim();
  }
  return sections;
}

export function findSurfaceResource(surface, txConfig = loadTxConfig()) {
  const section = txConfig.find(
    (candidate) =>
      candidate.values.resource_name === surface ||
      candidate.values.file_filter?.includes(
        surface === 'app' ? 'app/src/i18n/locales' : 'landing_page/i18n',
      ),
  );
  if (!section?.resourceId) {
    throw new Error(`.tx/config has no resource entry for surface "${surface}"`);
  }
  return section;
}

function langMapFor(section, logger = console) {
  const raw = section?.values.lang_map;
  if (!raw) return {};
  const localToRemote = {};
  for (const pair of raw.split(',')) {
    const [remote, local] = pair.split(':').map((part) => part.trim());
    if (!remote || !local) {
      logger.warn(`[tx] ignoring malformed lang_map entry "${pair.trim()}"`);
      continue;
    }
    localToRemote[local] = remote;
  }
  return localToRemote;
}

export function buildPushArgs(surface, txConfig = loadTxConfig()) {
  const section = findSurfaceResource(surface, txConfig);
  return ['push', '--source', '--force', section.resourceId];
}

export function buildPullArgs({
  surface,
  mode,
  locales,
  txConfig = loadTxConfig(),
  logger = console,
}) {
  const section = findSurfaceResource(surface, txConfig);
  const localToRemote = langMapFor(section, logger);
  const remoteLocales = locales.map((locale) => localToRemote[locale] ?? locale);
  return ['pull', '--force', '--mode', mode, '--languages', remoteLocales.join(','), section.resourceId];
}

export function pullMode(mode, env = process.env) {
  if (mode === 'all') return 'onlytranslated';
  if (mode === 'reviewed') return env.TX_REVIEWED_MODE || 'onlyreviewed';
  throw new Error(`Unknown pull mode "${mode}" (expected all or reviewed)`);
}

function readCatalog(file) {
  if (!fs.existsSync(file)) return null;
  try {
    const data = JSON.parse(fs.readFileSync(file, 'utf8'));
    return data && typeof data === 'object' && !Array.isArray(data) ? data : null;
  } catch {
    return null;
  }
}

function restoreSnapshots(snapshots) {
  for (const [file, content] of snapshots) {
    if (content === null) {
      fs.rmSync(file, { force: true });
    } else {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, content, 'utf8');
    }
  }
}

export function pushSource(surface, options = {}) {
  const { runner, logger = console } = options;
  const { errors, config, catalogs } = validateSurface(surface, { logger });
  if (errors.length > 0) throw new Error(errors.join('\n'));
  const txConfig = options.txConfig ?? loadTxConfig();
  const args = buildPushArgs(surface, txConfig);
  logger.log(
    `[tx] pushing ${surface} source (${Object.keys(catalogs[config.sourceLocale]).length} keys): ${args.at(-1)}`,
  );
  return (runner ?? defaultRunner)(args);
}

export function pullSurface(surface, options = {}) {
  const {
    mode,
    runner,
    logger = console,
    env = process.env,
  } = options;
  const config = options.surfaceConfig ?? loadSurfaceConfig(surface);
  const txConfig = options.txConfig ?? loadTxConfig();
  const catalogDir = options.catalogDir ?? surfacePaths(surface).catalogDir;
  const resource = findSurfaceResource(surface, txConfig);
  const locales = config.enabledLocales.filter((locale) => locale !== config.sourceLocale);
  if (locales.length === 0) {
    logger.log(`[tx] ${surface}: no non-source enabled locales; nothing to pull`);
    return { locales: [], files: [] };
  }

  const txMode = pullMode(mode, env);
  const args = buildPullArgs({ surface, mode: txMode, locales, txConfig, logger });
  const files = new Map(locales.map((locale) => [locale, path.join(catalogDir, `${locale}.json`)]));
  const snapshots = new Map();
  for (const file of files.values()) {
    snapshots.set(file, fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null);
  }
  if (mode === 'reviewed') {
    for (const file of files.values()) fs.rmSync(file, { force: true });
  }

  try {
    logger.log(
      `[tx] pulling ${surface} (${mode}; ${txMode}) for ${locales.join(',')} from ${resource.resourceId}`,
    );
    (runner ?? defaultRunner)(args);
    const pulled = [];
    const errors = [];
    for (const [locale, file] of files) {
      const catalog = readCatalog(file);
      if (!catalog || Object.keys(catalog).length === 0) {
        errors.push(
          `[tx] ${surface}: enabled locale "${locale}" has zero ${mode === 'reviewed' ? 'reviewed ' : ''}translations after pull (${path.relative(REPO_ROOT, file)})`,
        );
        continue;
      }
      const shapeErrors = validateCatalogShape(locale, catalog, `${surface}/${locale}.json`);
      errors.push(...shapeErrors);
      pulled.push(locale);
    }
    if (errors.length > 0) throw new Error(errors.join('\n'));
    logger.log(`[tx] pulled ${surface}: ${pulled.join(',')}`);
    return { locales: pulled, files: [...files.values()] };
  } catch (error) {
    restoreSnapshots(snapshots);
    throw error;
  }
}

export function runForSurfaces(fn) {
  for (const surface of SURFACES) fn(surface);
}

export { SURFACES, catalogPath };
