import { supabase } from '../supabase/client';

export interface GeocodeResult {
  id: string;
  label: string;
  areaLabel: string;
  longitude: number;
  latitude: number;
}

export type GeocodeErrorCode = 'rate_limited' | 'geocoder_error' | 'geocoding_unavailable';

export class GeocodeError extends Error {
  constructor(public code: GeocodeErrorCode) {
    super(code);
  }
}

/** Calls the Node geocode proxy. The Mapbox token never reaches the browser. */
export async function geocode(query: string): Promise<GeocodeResult[]> {
  const {
    data: { session },
  } = await supabase.auth.getSession();
  const token = session?.access_token;

  const response = await fetch('/api/geocode', {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: JSON.stringify({ query }),
  });

  if (response.status === 429) throw new GeocodeError('rate_limited');
  if (response.status === 503) throw new GeocodeError('geocoding_unavailable');
  if (!response.ok) throw new GeocodeError('geocoder_error');

  const payload = (await response.json()) as { results?: GeocodeResult[] };
  return payload.results ?? [];
}
