import type { IncomingMessage, ServerResponse } from 'node:http';
import type { Plugin } from 'vite';

export const DEV_LOGIN_PATH = '/__dev-login';
export const DEV_USERS_PATH = '/__dev-users';

const MAX_BODY_BYTES = 4 * 1024;

export interface DevUser {
  email: string;
  handle: string;
}

export interface DevLoginConfig {
  supabaseUrl: string;
  serviceRoleKey: string;
  fetchImpl?: typeof fetch;
}

type Next = (err?: unknown) => void;

class RequestError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}

export function isLoopbackHostname(hostname: string): boolean {
  const normalized = hostname.toLowerCase();
  return (
    normalized === 'localhost' ||
    normalized === '127.0.0.1' ||
    normalized === '::1' ||
    normalized === '[::1]'
  );
}

function isLoopbackAddress(address: string | undefined): boolean {
  return (
    address === '127.0.0.1' ||
    address === '::1' ||
    address === '::ffff:127.0.0.1'
  );
}

function isAllowedOrigin(origin: string | undefined, host: string | undefined): boolean {
  if (!origin || !host) return false;
  try {
    const parsed = new URL(origin);
    return (
      (parsed.protocol === 'http:' || parsed.protocol === 'https:') &&
      parsed.host === host &&
      isLoopbackHostname(parsed.hostname)
    );
  } catch {
    return false;
  }
}

function isAllowedDevReadRequest(req: IncomingMessage): boolean {
  const host = req.headers.host;
  if (!host) return false;
  try {
    if (!isLoopbackHostname(new URL(`http://${host}`).hostname)) return false;
  } catch {
    return false;
  }
  const origin = req.headers.origin;
  if (origin) return isAllowedOrigin(origin, host);
  const fetchSite = req.headers['sec-fetch-site'];
  return fetchSite === undefined || fetchSite === 'same-origin' || fetchSite === 'none';
}

/**
 * Dev login can mint a session for any email, so it must never talk to a hosted
 * Supabase project. Refuse anything that is not loopback before using the key.
 */
export function localSupabaseUrl(raw: string | undefined): URL {
  if (!raw) throw new Error('VITE_DEV_LOGIN requires VITE_SUPABASE_URL');
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    throw new Error(`VITE_SUPABASE_URL is not a valid URL: ${raw}`);
  }
  if (!isLoopbackHostname(parsed.hostname)) {
    throw new Error(
      `VITE_DEV_LOGIN only works with local Supabase; refusing VITE_SUPABASE_URL=${parsed.origin}`,
    );
  }
  return parsed;
}

export function validateEmail(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const email = value.trim().toLowerCase();
  if (email.length > 320 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return null;
  return email;
}

async function readJson(req: IncomingMessage): Promise<unknown> {
  const contentType = req.headers['content-type'] ?? '';
  if (!contentType.toLowerCase().startsWith('application/json')) {
    throw new RequestError(415, 'Use application/json');
  }

  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of req) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk as string);
    size += buffer.length;
    if (size > MAX_BODY_BYTES) throw new RequestError(413, 'Request body too large');
    chunks.push(buffer);
  }

  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8')) as unknown;
  } catch {
    throw new RequestError(400, 'Invalid JSON');
  }
}

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  res.statusCode = status;
  res.setHeader('content-type', 'application/json; charset=utf-8');
  res.setHeader('cache-control', 'no-store');
  res.end(JSON.stringify(body));
}

type DevLoginToken = {
  hashedToken: string;
  verificationType: 'magiclink' | 'signup';
};

type AdminConfig = Required<Pick<DevLoginConfig, 'supabaseUrl' | 'serviceRoleKey'>> & {
  fetchImpl: typeof fetch;
};

async function fetchLocalDevUsers(config: AdminConfig): Promise<DevUser[]> {
  const headers = {
    apikey: config.serviceRoleKey,
    authorization: `Bearer ${config.serviceRoleKey}`,
  };
  const usersById = new Map<string, string>();
  let page = 1;
  while (page <= 1000) {
    const response = await config.fetchImpl(
      `${config.supabaseUrl}/auth/v1/admin/users?page=${page}&per_page=1000`,
      { headers },
    );
    if (!response.ok) {
      throw new Error(`Local Supabase admin API returned HTTP ${response.status}`);
    }
    const data = (await response.json()) as { users?: unknown };
    if (!Array.isArray(data.users)) {
      throw new Error('Local Supabase admin API returned invalid users payload');
    }
    const chunk = data.users;
    let newIds = 0;
    for (const rawUser of chunk) {
      if (!rawUser || typeof rawUser !== 'object') continue;
      const user = rawUser as { id?: unknown; email?: unknown };
      if (typeof user.id !== 'string' || typeof user.email !== 'string' || !user.email) continue;
      if (!usersById.has(user.id)) newIds += 1;
      usersById.set(user.id, user.email);
    }
    if (chunk.length === 0 || newIds === 0) break;
    page += 1;
  }

  const profileResponse = await config.fetchImpl(
    `${config.supabaseUrl}/rest/v1/profiles?select=id,handle&order=handle.asc`,
    { headers: { ...headers, accept: 'application/json' } },
  );
  if (!profileResponse.ok) {
    throw new Error(`Local Supabase profiles API returned HTTP ${profileResponse.status}`);
  }
  const rawProfiles = (await profileResponse.json()) as unknown;
  if (!Array.isArray(rawProfiles)) {
    throw new Error('Local Supabase profiles API returned invalid payload');
  }
  const users: DevUser[] = [];
  for (const rawProfile of rawProfiles) {
    if (!rawProfile || typeof rawProfile !== 'object') continue;
    const profile = rawProfile as { id?: unknown; handle?: unknown };
    if (typeof profile.id !== 'string' || typeof profile.handle !== 'string') continue;
    const email = usersById.get(profile.id);
    if (!email) continue;
    users.push({ email, handle: profile.handle });
  }
  users.sort((a, b) => a.handle.localeCompare(b.handle, undefined, { sensitivity: 'base' }));
  return users;
}

function adminGenerateLink(
  config: Required<Pick<DevLoginConfig, 'supabaseUrl' | 'serviceRoleKey'>> & {
    fetchImpl: typeof fetch;
  },
  email: string,
): Promise<DevLoginToken> {
  return config
    .fetchImpl(`${config.supabaseUrl}/auth/v1/admin/generate_link`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        apikey: config.serviceRoleKey,
        authorization: `Bearer ${config.serviceRoleKey}`,
      },
      body: JSON.stringify({ type: 'magiclink', email }),
    })
    .then(async (response) => {
      if (!response.ok) {
        throw new Error(`Local Supabase admin API returned HTTP ${response.status}`);
      }
      const data = (await response.json()) as {
        hashed_token?: unknown;
        verification_type?: unknown;
      };
      if (typeof data.hashed_token !== 'string' || !data.hashed_token) {
        throw new Error('Local Supabase admin API did not return a sign-in token');
      }
      // A brand-new account gets a one-time "signup" token; existing accounts
      // get a "magiclink" token. The browser must pass the matching OTP type.
      if (data.verification_type !== 'signup' && data.verification_type !== 'magiclink') {
        throw new Error('Local Supabase admin API returned an unsupported token type');
      }
      return {
        hashedToken: data.hashed_token,
        verificationType: data.verification_type,
      };
    });
}

/**
 * Handles the dev-only passwordless login endpoint. The caller's dev server
 * creates the local account if needed and returns a one-time token hash; the
 * browser exchanges it through the ordinary Supabase client for a normal
 * session, so app auth, RLS and profile routing stay unchanged.
 */
export function createDevLoginHandler(config: DevLoginConfig) {
  const supabaseUrl = localSupabaseUrl(config.supabaseUrl);
  if (!config.serviceRoleKey) {
    throw new Error('VITE_DEV_LOGIN requires SUPABASE_SERVICE_ROLE_KEY');
  }
  const adminConfig = {
    supabaseUrl: supabaseUrl.origin,
    serviceRoleKey: config.serviceRoleKey,
    fetchImpl: config.fetchImpl ?? fetch,
  };

  return (req: IncomingMessage, res: ServerResponse, next: Next): void => {
    const pathname = new URL(req.url ?? '/', 'http://localhost').pathname;
    if (pathname !== DEV_LOGIN_PATH && pathname !== DEV_USERS_PATH) {
      next();
      return;
    }

    void (async () => {
      if (!isLoopbackAddress(req.socket.remoteAddress)) {
        sendJson(res, 403, { error: 'Dev login is only available on loopback' });
        return;
      }
      if (pathname === DEV_USERS_PATH) {
        if (req.method !== 'GET') {
          res.setHeader('allow', 'GET');
          sendJson(res, 405, { error: 'Method not allowed' });
          return;
        }
        if (!isAllowedDevReadRequest(req)) {
          sendJson(res, 403, { error: 'Dev users require the local app origin' });
          return;
        }
        try {
          const users = await fetchLocalDevUsers(adminConfig);
          sendJson(res, 200, { users });
        } catch (error) {
          const message =
            error instanceof Error ? error.message : 'Could not reach local Supabase';
          sendJson(res, 502, { error: message });
        }
        return;
      }
      if (req.method !== 'POST') {
        res.setHeader('allow', 'POST');
        sendJson(res, 405, { error: 'Method not allowed' });
        return;
      }
      if (!isAllowedOrigin(req.headers.origin, req.headers.host)) {
        sendJson(res, 403, { error: 'Dev login requires the local app origin' });
        return;
      }

      try {
        const body = await readJson(req);
        const email = validateEmail(
          body && typeof body === 'object' ? (body as { email?: unknown }).email : null,
        );
        if (!email) throw new RequestError(400, 'Enter a valid email address');

        const token = await adminGenerateLink(adminConfig, email);
        sendJson(res, 200, {
          token_hash: token.hashedToken,
          verification_type: token.verificationType,
        });
      } catch (error) {
        if (error instanceof RequestError) {
          sendJson(res, error.status, { error: error.message });
          return;
        }
        const message =
          error instanceof Error ? error.message : 'Could not reach local Supabase';
        sendJson(res, 502, { error: message });
      }
    })();
  };
}

/**
 * Only mounted under Vite's dev server (`apply: 'serve'`). There is deliberately
 * no Edge Function or SQL RPC behind this feature: production builds must not
 * contain any endpoint that can mint sessions.
 */
export function devLoginPlugin(config: DevLoginConfig): Plugin {
  const handler = createDevLoginHandler(config);
  return {
    name: 'plateia-dev-login',
    apply: 'serve',
    configureServer(server) {
      server.middlewares.use(handler);
    },
  };
}
