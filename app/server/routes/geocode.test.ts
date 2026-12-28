import { beforeEach, describe, expect, it, vi } from 'vitest';
import request from 'supertest';

// Simulate the auth middleware: any bearer token is accepted, missing is 401.
vi.mock('../lib/supabaseAuth.js', () => ({
  requireUser: (
    req: import('express').Request & { user?: { id: string } },
    res: import('express').Response,
    next: import('express').NextFunction,
  ) => {
    const header = req.header('authorization') ?? '';
    if (!header.toLowerCase().startsWith('bearer ')) {
      res.status(401).json({ error: 'missing_token' });
      return;
    }
    req.user = { id: 'user-1' };
    next();
  },
}));

import { createApp } from '../index.js';
import { env } from '../lib/env.js';
import { resetRateLimits } from '../lib/rateLimit.js';

const app = createApp();
const AUTH = 'Bearer test-token';

function mockFetch(body: unknown) {
  const fn = vi.fn(async (_url: string | URL, _opts?: RequestInit) => new Response(JSON.stringify(body), { status: 200 }));
  vi.stubGlobal('fetch', fn);
  return fn;
}

beforeEach(() => {
  resetRateLimits();
  env.MAPBOX_SECRET_TOKEN = 'test-mapbox-token';
  vi.restoreAllMocks();
});

describe('POST /api/geocode', () => {
  it('401s without a bearer token', async () => {
    const res = await request(app).post('/api/geocode').send({ query: 'athens' });
    expect(res.status).toBe(401);
  });

  it('400s on an invalid query', async () => {
    const res = await request(app)
      .post('/api/geocode')
      .set('authorization', AUTH)
      .send({ query: 'a' });
    expect(res.status).toBe(400);
  });

  it('maps results and calls only the fixed Mapbox host with the server token', async () => {
    const fetchMock = mockFetch({
      features: [
        {
          id: 'f1',
          properties: { mapbox_id: 'm1', full_address: 'Exarchia, Athens', context: { place: { name: 'Athens' } } },
          geometry: { coordinates: [23.73, 37.98] },
        },
      ],
    });

    const res = await request(app)
      .post('/api/geocode')
      .set('authorization', AUTH)
      .send({ query: 'Exarchia' });

    expect(res.status).toBe(200);
    expect(res.body.results).toEqual([
      { id: 'm1', label: 'Exarchia, Athens', areaLabel: 'Athens', longitude: 23.73, latitude: 37.98 },
    ]);
    // Never leak the token or coordinates-as-secrets back to the client.
    expect(JSON.stringify(res.body)).not.toContain('test-mapbox-token');

    const calledUrl = String(fetchMock.mock.calls[0]?.[0]);
    expect(calledUrl.startsWith('https://api.mapbox.com/search/geocode/v6/forward')).toBe(true);
    expect(calledUrl).toContain('access_token=test-mapbox-token');
    // Geocoding v6 dropped `poi`; sending it 422s. Guard against it creeping back.
    expect(calledUrl).toContain('types=address');
    expect(calledUrl).not.toContain('poi');
  });

  it('502s when the upstream fails', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => new Response('err', { status: 500 })));
    const res = await request(app).post('/api/geocode').set('authorization', AUTH).send({ query: 'athens' });
    expect(res.status).toBe(502);
  });

  it('502s when fetch throws', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => {
        throw new Error('network');
      }),
    );
    const res = await request(app).post('/api/geocode').set('authorization', AUTH).send({ query: 'athens' });
    expect(res.status).toBe(502);
  });

  it('503s when the Mapbox token is not configured', async () => {
    env.MAPBOX_SECRET_TOKEN = '';
    const res = await request(app).post('/api/geocode').set('authorization', AUTH).send({ query: 'athens' });
    expect(res.status).toBe(503);
  });

  it('429s after the per-user burst is exhausted', async () => {
    mockFetch({ features: [] });
    let last = 0;
    for (let i = 0; i < 11; i++) {
      const res = await request(app).post('/api/geocode').set('authorization', AUTH).send({ query: 'athens' });
      last = res.status;
    }
    expect(last).toBe(429);
  });
});
