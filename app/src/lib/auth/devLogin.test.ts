import { afterEach, describe, expect, it } from 'vitest';
import { createServer, type Server } from 'node:http';
import {
  DEV_LOGIN_PATH,
  DEV_USERS_PATH,
  createDevLoginHandler,
  localSupabaseUrl,
  type DevLoginConfig,
} from '../../dev/devLoginPlugin';
import { isDevLoginEnabled } from './devLogin';

type TestServer = {
  server: Server;
  baseUrl: string;
};

const servers: TestServer[] = [];

async function startHandler(config: DevLoginConfig): Promise<TestServer> {
  const handler = createDevLoginHandler(config);
  const server = createServer((req, res) => {
    handler(req, res, () => {
      res.statusCode = 404;
      res.end('not found');
    });
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('no test port');
  const baseUrl = `http://127.0.0.1:${address.port}`;
  servers.push({ server, baseUrl });
  return { server, baseUrl };
}

afterEach(async () => {
  await Promise.all(
    servers.splice(0).map(
      ({ server }) =>
        new Promise<void>((resolve, reject) =>
          server.close((error) => (error ? reject(error) : resolve())),
        ),
    ),
  );
});

describe('dev login availability', () => {
  it('requires dev mode, the explicit flag, and a loopback host', () => {
    expect(isDevLoginEnabled({ dev: true, flag: 'true', hostname: 'localhost' })).toBe(true);
    expect(isDevLoginEnabled({ dev: true, flag: 'true', hostname: '127.0.0.1' })).toBe(true);
    expect(isDevLoginEnabled({ dev: false, flag: 'true', hostname: 'localhost' })).toBe(false);
    expect(isDevLoginEnabled({ dev: true, flag: 'false', hostname: 'localhost' })).toBe(false);
    expect(isDevLoginEnabled({ dev: true, flag: 'true', hostname: 'app.getplateia.com' })).toBe(
      false,
    );
  });

  it('refuses a hosted Supabase URL', () => {
    expect(() => localSupabaseUrl('https://example.supabase.co')).toThrow(/local Supabase/);
    expect(localSupabaseUrl('http://127.0.0.1:54321').origin).toBe('http://127.0.0.1:54321');
  });
});

describe('dev login endpoint', () => {
  it('turns an email into a one-time token hash via local admin API', async () => {
    let requestedUrl = '';
    let requestedBody = '';
    const fetchImpl: typeof fetch = async (input, init) => {
      requestedUrl = String(input);
      requestedBody = String(init?.body ?? '');
      return new Response(
        JSON.stringify({ hashed_token: 'token-hash', verification_type: 'magiclink' }),
        {
          status: 200,
          headers: { 'content-type': 'application/json' },
        },
      );
    };
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl,
    });

    const response = await fetch(`${baseUrl}${DEV_LOGIN_PATH}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', origin: baseUrl },
      body: JSON.stringify({ email: 'New.User@Example.com' }),
    });

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      token_hash: 'token-hash',
      verification_type: 'magiclink',
    });
    expect(requestedUrl).toBe('http://127.0.0.1:54321/auth/v1/admin/generate_link');
    expect(JSON.parse(requestedBody)).toEqual({
      type: 'magiclink',
      email: 'new.user@example.com',
    });
  });

  it('rejects cross-origin requests', async () => {
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl: async () => {
        throw new Error('should not call Supabase');
      },
    });
    const response = await fetch(`${baseUrl}${DEV_LOGIN_PATH}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', origin: 'https://evil.example' },
      body: JSON.stringify({ email: 'new@example.com' }),
    });
    expect(response.status).toBe(403);
  });

  it('rejects invalid emails and non-POST methods', async () => {
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl: async () => {
        throw new Error('should not call Supabase');
      },
    });
    const invalid = await fetch(`${baseUrl}${DEV_LOGIN_PATH}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', origin: baseUrl },
      body: JSON.stringify({ email: 'nope' }),
    });
    expect(invalid.status).toBe(400);

    const get = await fetch(`${baseUrl}${DEV_LOGIN_PATH}`, { headers: { origin: baseUrl } });
    expect(get.status).toBe(405);
  });

  it('is not mounted when disabled', async () => {
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl: async () => {
        throw new Error('should not call Supabase');
      },
    });
    const response = await fetch(`${baseUrl}/some-other-path`);
    expect(response.status).toBe(404);
  });

  it('lists sorted profile users with emails from local Supabase', async () => {
    let adminPage = 0;
    const seenAuthHeaders: string[] = [];
    const fetchImpl: typeof fetch = async (input, init) => {
      const url = String(input);
      const headers = init?.headers as Record<string, string> | undefined;
      if (url.includes('/auth/v1/admin/users?')) {
        adminPage += 1;
        seenAuthHeaders.push(headers?.authorization ?? '');
        if (adminPage === 1) {
          return new Response(
            JSON.stringify({
              users: [
                { id: 'u2', email: 'zoe@example.com' },
                { id: 'u1', email: 'alice@example.com' },
                { id: 'u3', email: '' },
              ],
            }),
            { status: 200, headers: { 'content-type': 'application/json' } },
          );
        }
        return new Response(JSON.stringify({ users: [] }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (url.includes('/rest/v1/profiles')) {
        return new Response(
          JSON.stringify([
            { id: 'u2', handle: 'zoe' },
            { id: 'u1', handle: 'alice' },
            { id: 'missing', handle: 'ghost' },
          ]),
          { status: 200, headers: { 'content-type': 'application/json' } },
        );
      }
      throw new Error(`unexpected fetch ${url}`);
    };
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl,
    });
    const response = await fetch(`${baseUrl}${DEV_USERS_PATH}`, {
      headers: { origin: baseUrl },
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      users: [
        { email: 'alice@example.com', handle: 'alice' },
        { email: 'zoe@example.com', handle: 'zoe' },
      ],
    });
    expect(seenAuthHeaders.every((value) => value === 'Bearer local-service-key')).toBe(true);
  });

  it('rejects cross-origin and non-GET dev user requests', async () => {
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl: async () => {
        throw new Error('should not call Supabase');
      },
    });
    const crossOrigin = await fetch(`${baseUrl}${DEV_USERS_PATH}`, {
      headers: { origin: 'https://evil.example' },
    });
    expect(crossOrigin.status).toBe(403);
    const post = await fetch(`${baseUrl}${DEV_USERS_PATH}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', origin: baseUrl },
      body: '{}',
    });
    expect(post.status).toBe(405);
  });

  it('returns 502 when local profile lookup fails', async () => {
    const fetchImpl: typeof fetch = async (input) => {
      if (String(input).includes('/auth/v1/admin/users?')) {
        return new Response(JSON.stringify({ users: [] }), { status: 200 });
      }
      return new Response('nope', { status: 500 });
    };
    const { baseUrl } = await startHandler({
      supabaseUrl: 'http://127.0.0.1:54321',
      serviceRoleKey: 'local-service-key',
      fetchImpl,
    });
    const response = await fetch(`${baseUrl}${DEV_USERS_PATH}`, {
      headers: { origin: baseUrl },
    });
    expect(response.status).toBe(502);
  });
});
