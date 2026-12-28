import { Router } from 'express';
import { z } from 'zod';
import { requireUser, type AuthedRequest } from '../lib/supabaseAuth.js';
import { rateLimit } from '../lib/rateLimit.js';
import { env } from '../lib/env.js';

const router = Router();

const requestSchema = z.object({
  query: z.string().trim().min(2).max(200),
});

// Fixed upstream — the browser can never make the server call an arbitrary URL.
const MAPBOX_URL = 'https://api.mapbox.com/search/geocode/v6/forward';

interface MapboxFeature {
  id?: string;
  properties?: Record<string, unknown>;
  geometry?: { coordinates?: [number, number] };
}

function pickName(properties: Record<string, unknown> | undefined, key: string): string {
  const context = properties?.context as Record<string, { name?: string }> | undefined;
  return context?.[key]?.name ?? '';
}

router.post('/geocode', requireUser, async (req, res) => {
  const parsed = requestSchema.safeParse(req.body);
  if (!parsed.success) {
    res.status(400).json({ error: 'invalid_query' });
    return;
  }

  const userId = (req as AuthedRequest).user?.id ?? 'anonymous';
  if (!rateLimit(`geocode:${userId}`, 10, 0.5)) {
    res.status(429).json({ error: 'rate_limited' });
    return;
  }

  if (!env.MAPBOX_SECRET_TOKEN) {
    res.status(503).json({ error: 'geocoding_unavailable' });
    return;
  }

  try {
    const url = new URL(MAPBOX_URL);
    url.searchParams.set('q', parsed.data.query);
    url.searchParams.set('limit', '5');
    url.searchParams.set('types', 'address,street,place,locality,neighborhood');
    url.searchParams.set('access_token', env.MAPBOX_SECRET_TOKEN);

    const response = await fetch(url, { signal: AbortSignal.timeout(8000) });
    if (!response.ok) {
      // Log the upstream status and message (never the query or token) so a
      // rejected request is diagnosable server-side instead of only surfacing
      // as the client's generic "geocoder_error".
      const detail = await response.text().catch(() => '');
      console.warn(`[geocode] upstream ${response.status}${detail ? `: ${detail.slice(0, 160)}` : ''}`);
      res.status(502).json({ error: 'geocoder_error' });
      return;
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

    res.json({ results });
  } catch {
    // Never log the query or token.
    res.status(502).json({ error: 'geocoder_error' });
  }
});

export default router;
