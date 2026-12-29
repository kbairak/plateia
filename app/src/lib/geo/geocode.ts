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

/**
 * Calls the Supabase `geocode` Edge Function. supabase-js attaches the caller's
 * access token; the Mapbox token stays server-side as a function secret.
 */
export async function geocode(query: string): Promise<GeocodeResult[]> {
  const { data, error } = await supabase.functions.invoke<{ results?: GeocodeResult[] }>('geocode', {
    body: { query },
  });

  if (error) {
    const context = (error as { context?: Response }).context;
    const status = context?.status;
    if (status === 429) throw new GeocodeError('rate_limited');
    if (status === 503) throw new GeocodeError('geocoding_unavailable');
    throw new GeocodeError('geocoder_error');
  }

  return data?.results ?? [];
}
