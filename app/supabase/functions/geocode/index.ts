// Supabase Edge Function: authenticated Mapbox geocoding proxy.
//
// Same behaviour as the old Express `/api/geocode` route: verifies the caller's
// Supabase JWT, rate-limits per user, calls only the fixed Mapbox endpoint, and
// never leaks the secret token or logs the query.
//
// Secrets (set locally in supabase/functions/.env, hosted via `supabase secrets set`):
//   MAPBOX_SECRET_TOKEN
// SUPABASE_URL / SUPABASE_ANON_KEY are injected by the Edge Function runtime.

import { createClient } from 'npm:@supabase/supabase-js@2';

const MAPBOX_URL = 'https://api.mapbox.com/search/geocode/v6/forward';
const QUERY_MIN = 2;
const QUERY_MAX = 200;

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

// In-memory per-isolate token bucket. Good enough for local/playtest; Edge
// Functions can run many isolates, so swap for a shared store before relying on
// it for abuse protection at scale (tracked in ROADMAP M2).
interface Bucket {
  tokens: number;
  updated: number;
}

const buckets = new Map<string, Bucket>();

function rateLimit(key: string, capacity: number, refillPerSec: number): boolean {
  const now = Date.now();
  const bucket = buckets.get(key) ?? { tokens: capacity, updated: now };
  const elapsedSec = Math.max(0, (now - bucket.updated) / 1000);
  bucket.tokens = Math.min(capacity, bucket.tokens + elapsedSec * refillPerSec);
  bucket.updated = now;

  if (bucket.tokens < 1) {
    buckets.set(key, bucket);
    return false;
  }
  bucket.tokens -= 1;
  buckets.set(key, bucket);
  return true;
}

interface MapboxFeature {
  id?: string;
  properties?: Record<string, unknown>;
  geometry?: { coordinates?: [number, number] };
}

function pickName(properties: Record<string, unknown> | undefined, key: string): string {
  const context = properties?.context as Record<string, { name?: string }> | undefined;
  return context?.[key]?.name ?? '';
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);

  const supabaseUrl = Deno.env.get('SUPABASE_URL') ?? '';
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY') ?? '';
  const authHeader = req.headers.get('Authorization') ?? '';
  const token = authHeader.toLowerCase().startsWith('bearer ') ? authHeader.slice(7).trim() : '';
  if (!token) return json({ error: 'missing_token' }, 401);

  // Verify the caller explicitly rather than trusting only gateway JWT checks.
  const authClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await authClient.auth.getUser(token);
  if (authError || !authData?.user) return json({ error: 'invalid_token' }, 401);
  const userId = authData.user.id;

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json({ error: 'invalid_query' }, 400);
  }
  const rawQuery = (body as { query?: unknown } | null)?.query;
  const query = typeof rawQuery === 'string' ? rawQuery.trim() : '';
  if (query.length < QUERY_MIN || query.length > QUERY_MAX) {
    return json({ error: 'invalid_query' }, 400);
  }

  if (!rateLimit(`geocode:${userId}`, 10, 0.5)) {
    return json({ error: 'rate_limited' }, 429);
  }

  const mapboxToken = Deno.env.get('MAPBOX_SECRET_TOKEN') ?? '';
  if (!mapboxToken) {
    return json({ error: 'geocoding_unavailable' }, 503);
  }

  try {
    const url = new URL(MAPBOX_URL);
    url.searchParams.set('q', query);
    url.searchParams.set('limit', '5');
    // Area-level only: profiles/posts store a rough area label, not a street address.
    url.searchParams.set('types', 'place,locality,neighborhood');
    url.searchParams.set('access_token', mapboxToken);

    const response = await fetch(url, { signal: AbortSignal.timeout(8000) });
    if (!response.ok) {
      // Log the upstream status and message (never the query or token) so a
      // rejected request is diagnosable server-side instead of only surfacing
      // as the client's generic "geocoder_error".
      const detail = await response.text().catch(() => '');
      console.warn(`[geocode] upstream ${response.status}${detail ? `: ${detail.slice(0, 160)}` : ''}`);
      return json({ error: 'geocoder_error' }, 502);
    }

    const payload = (await response.json()) as { features?: MapboxFeature[] };
    const results = (payload.features ?? [])
      .map((feature) => {
        const props = feature.properties;
        const coords = feature.geometry?.coordinates;
        return {
          id: String(props?.mapbox_id ?? feature.id ?? ''),
          label: String(props?.full_address ?? props?.name ?? ''),
          areaLabel:
            pickName(props, 'place') ||
            pickName(props, 'locality') ||
            pickName(props, 'neighborhood') ||
            String(props?.name ?? ''),
          longitude: coords?.[0],
          latitude: coords?.[1],
        };
      })
      .filter(
        (r) => r.label && typeof r.longitude === 'number' && typeof r.latitude === 'number',
      );

    return json({ results });
  } catch {
    // Never log the query or token.
    return json({ error: 'geocoder_error' }, 502);
  }
});
