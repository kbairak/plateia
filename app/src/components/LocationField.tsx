import { useState } from 'react';
import { geocode, GeocodeError, type GeocodeResult } from '../lib/geo/geocode';
import { Banner, Button } from './ui';

export interface LocationValue {
  areaLabel: string;
  longitude: number | null;
  latitude: number | null;
}

/**
 * One location field. Whatever you type becomes the area label; picking a
 * suggestion from the address search also attaches coordinates to it. Editing
 * the text after a pick drops the coordinates (label and pin stay in sync).
 * If the geocoder is unavailable (no Mapbox token) the field quietly degrades
 * to a plain label input, so an area can always be set. Coordinates are used
 * for distance filtering only — never rendered.
 */
export function LocationField({
  value,
  onChange,
}: {
  value: LocationValue;
  onChange: (next: LocationValue) => void;
}) {
  const [results, setResults] = useState<GeocodeResult[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [searchable, setSearchable] = useState(true);

  const pinned = value.longitude != null && value.latitude != null;

  async function search() {
    setError(null);
    setResults([]);
    if (value.areaLabel.trim().length < 2) {
      setError('Type at least two characters.');
      return;
    }
    setLoading(true);
    try {
      const found = await geocode(value.areaLabel.trim());
      if (found.length === 0) setError('No matches — your text is saved as the area.');
      setResults(found);
    } catch (e) {
      const code = e instanceof GeocodeError ? e.code : 'geocoder_error';
      if (code === 'geocoding_unavailable') {
        // No Mapbox token configured: become a plain label field.
        setSearchable(false);
      } else {
        setError(
          code === 'rate_limited'
            ? 'Too many searches — wait a moment.'
            : 'Could not reach the geocoder. Try again.',
        );
      }
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="space-y-2">
      <div className="flex gap-2">
        <input
          value={value.areaLabel}
          onChange={(e) => onChange({ areaLabel: e.target.value, longitude: null, latitude: null })}
          onKeyDown={(e) => {
            if (e.key === 'Enter' && searchable) {
              e.preventDefault();
              void search();
            }
          }}
          placeholder={searchable ? 'Your area — e.g. Exarchia, Athens' : 'Your area — e.g. Exarchia'}
          className="flex-1 rounded-xl border border-slate-200 bg-white px-3 py-3 text-[15px] outline-none focus:border-teal-600"
        />
        {searchable && (
          <Button type="button" size="sm" variant="ghost" onClick={() => void search()} disabled={loading}>
            {loading ? '…' : 'Search'}
          </Button>
        )}
      </div>

      {pinned ? (
        <p className="text-xs text-slate-500">
          Pinned — coordinates stored for distance only, never shown.
        </p>
      ) : searchable ? (
        <p className="text-xs text-slate-500">
          Type an area, or search an address to pin it for distance matching.
        </p>
      ) : (
        <p className="text-xs text-slate-400">Address search is off; your area is saved as text.</p>
      )}

      {error && <Banner kind="error">{error}</Banner>}

      {results.length > 0 && (
        <ul className="divide-y divide-slate-100 rounded-xl border border-slate-200 bg-white">
          {results.map((result) => (
            <li key={result.id || result.label}>
              <button
                type="button"
                className="w-full px-3 py-2.5 text-left text-[14px] hover:bg-slate-50"
                onClick={() => {
                  onChange({
                    areaLabel: result.areaLabel || result.label,
                    longitude: result.longitude,
                    latitude: result.latitude,
                  });
                  setResults([]);
                }}
              >
                {result.label}
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
