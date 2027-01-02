#!/usr/bin/env node
import path from 'node:path';
import { fileURLToPath, pathToFileURL, URL } from 'node:url';
import dotenv from 'dotenv';
import { createClient } from '@supabase/supabase-js';

const APP_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const MAX_DEV_USERS = 26;
const DEFAULT_DEV_USERS = 3;
const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '::1', '[::1]']);
const DEV_PASSWORD = 'password123';

export function parseDevUserCount(raw) {
  if (raw === undefined || raw === null || String(raw).trim() === '') {
    return DEFAULT_DEV_USERS;
  }
  const text = String(raw).trim();
  if (!/^\d+$/.test(text)) {
    throw new Error(`COUNT must be an integer from 1 to ${MAX_DEV_USERS}`);
  }
  const count = Number(text);
  if (!Number.isInteger(count) || count < 1 || count > MAX_DEV_USERS) {
    throw new Error(`COUNT must be an integer from 1 to ${MAX_DEV_USERS}`);
  }
  return count;
}

export function devUsersForCount(count) {
  return Array.from({ length: count }, (_, index) => {
    const handle = String.fromCharCode(97 + index);
    return {
      handle,
      email: `${handle}@gmail.com`,
      moderator: index === 0,
    };
  });
}

export function validateLocalDevConfig(env = process.env) {
  if (env.NODE_ENV === 'production') {
    throw new Error('dev-users is only available in development mode');
  }
  if (env.VITE_DEV_LOGIN !== 'true') {
    throw new Error('dev-users requires VITE_DEV_LOGIN=true in app/.env.local');
  }
  if (!env.VITE_SUPABASE_URL) {
    throw new Error('dev-users requires VITE_SUPABASE_URL in app/.env.local');
  }
  let parsed;
  try {
    parsed = new URL(env.VITE_SUPABASE_URL);
  } catch {
    throw new Error(`VITE_SUPABASE_URL is not a valid URL: ${env.VITE_SUPABASE_URL}`);
  }
  if (!LOOPBACK_HOSTS.has(parsed.hostname.toLowerCase())) {
    throw new Error(
      `dev-users only works with local Supabase; refusing VITE_SUPABASE_URL=${parsed.origin}`,
    );
  }
  if (!env.SUPABASE_SERVICE_ROLE_KEY) {
    throw new Error('dev-users requires SUPABASE_SERVICE_ROLE_KEY in app/.env.local');
  }
  return {
    supabaseUrl: parsed.origin,
    serviceRoleKey: env.SUPABASE_SERVICE_ROLE_KEY,
  };
}

async function findUsersByEmail(admin) {
  const byEmail = new Map();
  for (let page = 1; page <= 100; page += 1) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
    if (error) throw error;
    const users = data.users ?? [];
    let added = 0;
    for (const user of users) {
      if (!user.email) continue;
      const email = user.email.toLowerCase();
      if (!byEmail.has(email)) added += 1;
      byEmail.set(email, user);
    }
    if (users.length === 0 || added === 0) break;
  }
  return byEmail;
}

async function main() {
  dotenv.config({ path: path.join(APP_ROOT, '.env.local') });
  const count = parseDevUserCount(process.argv[2]);
  const config = validateLocalDevConfig();
  const admin = createClient(config.supabaseUrl, config.serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const usersByEmail = await findUsersByEmail(admin);
  const seeds = devUsersForCount(count);

  for (const seed of seeds) {
    let user = usersByEmail.get(seed.email);
    if (!user) {
      const { data, error } = await admin.auth.admin.createUser({
        email: seed.email,
        password: DEV_PASSWORD,
        email_confirm: true,
      });
      if (error || !data.user) {
        throw error ?? new Error(`could not create ${seed.email}`);
      }
      user = data.user;
    }

    const { error: profileError } = await admin.from('profiles').upsert(
      {
        id: user.id,
        handle: seed.handle,
        languages: ['en'],
        area_label: 'Athens',
        locale: 'en',
      },
      { onConflict: 'id' },
    );
    if (profileError) throw profileError;

    if (seed.moderator) {
      const { error: moderatorError } = await admin
        .from('moderation_allowlist')
        .upsert({ user_id: user.id }, { onConflict: 'user_id' });
      if (moderatorError) throw moderatorError;
    }

    console.log(
      `${seed.handle} <${seed.email}>${seed.moderator ? ' [moderator]' : ''}`,
    );
  }

  console.log(`[dev-users] ready: ${count} local user${count === 1 ? '' : 's'}`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  main().catch((error) => {
    console.error(`[dev-users] ERROR: ${error instanceof Error ? error.message : String(error)}`);
    process.exitCode = 1;
  });
}
