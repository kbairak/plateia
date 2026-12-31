import { forwardRef, useEffect, useImperativeHandle, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { geocode, GeocodeError, type GeocodeErrorCode, type GeocodeResult } from '../lib/geo/geocode';
import { Banner, Button } from './ui';

export interface LocationValue {
  areaLabel: string;
  longitude: number | null;
  latitude: number | null;
}

export type LocationStatus =
  | 'idle'
  | 'searching'
  | 'results'
  | 'resolved'
  | 'failed'
  | 'unavailable';

export interface LocationFieldHandle {
  /** Run a geocode lookup for the current typed area. Returns the resulting status. */
  resolve: () => Promise<LocationStatus>;
}

interface LocationFieldProps {
  value: LocationValue;
  onChange: (next: LocationValue) => void;
  onStatusChange?: (status: LocationStatus) => void;
  /** Existing profile pin loaded from the server (coords are not exposed to the client). */
  initialResolved?: boolean;
  /** Show a secondary Resolve button inside the field (Settings, composer). */
  showResolveButton?: boolean;
}

/**
 * One location field. Whatever you type becomes the area label; resolving it
 * shows geocoder suggestions, and picking one attaches coordinates. Editing
 * the text after a pick drops the coordinates (label and pin stay in sync).
 * If the geocoder is unavailable the field degrades to a plain label input, so
 * an area can always be set. Coordinates are used for distance filtering only —
 * never rendered.
 */
export const LocationField = forwardRef<LocationFieldHandle, LocationFieldProps>(
  function LocationField(
    { value, onChange, onStatusChange, initialResolved = false, showResolveButton = false },
    ref,
  ) {
    const { t } = useTranslation();
    const [status, setStatus] = useState<LocationStatus>(initialResolved ? 'resolved' : 'idle');
    const [results, setResults] = useState<GeocodeResult[]>([]);
    const [error, setError] = useState<string | null>(null);

    useEffect(() => {
      onStatusChange?.(status);
    }, [status, onStatusChange]);

    const pinned = status === 'resolved';
    const searchable = status !== 'unavailable';

    function resetAfterEdit(nextLabel: string) {
      onChange({ areaLabel: nextLabel, longitude: null, latitude: null });
      setResults([]);
      setError(null);
      if (status !== 'unavailable') {
        setStatus('idle');
      }
    }

    function changeArea() {
      onChange({ areaLabel: value.areaLabel, longitude: null, latitude: null });
      setResults([]);
      setError(null);
      setStatus('idle');
    }

    async function resolve(): Promise<LocationStatus> {
      const query = value.areaLabel.trim();
      if (query.length < 2) {
        setError(t('location.errorShort'));
        setStatus('idle');
        return 'idle';
      }

      setError(null);
      setResults([]);
      setStatus('searching');

      try {
        const found = await geocode(query);
        if (found.length === 0) {
          setStatus('failed');
          return 'failed';
        }
        setResults(found);
        setStatus('results');
        return 'results';
      } catch (e) {
        const code: GeocodeErrorCode =
          e instanceof GeocodeError ? e.code : 'geocoder_error';
        if (code === 'geocoding_unavailable') {
          setStatus('unavailable');
          return 'unavailable';
        }
        setStatus('failed');
        return 'failed';
      }
    }

    useImperativeHandle(ref, () => ({ resolve }));

    function selectResult(result: GeocodeResult) {
      onChange({
        areaLabel: result.areaLabel || result.label,
        longitude: result.longitude,
        latitude: result.latitude,
      });
      setResults([]);
      setError(null);
      setStatus('resolved');
    }

    const failed = status === 'failed' || status === 'unavailable';

    return (
      <div className="space-y-2">
        <div className="relative">
          <input
            value={value.areaLabel}
            disabled={status === 'searching'}
            onChange={(e) => resetAfterEdit(e.target.value)}
            onKeyDown={(e) => {
              if (
                e.key === 'Enter' &&
                searchable &&
                (status === 'idle' || status === 'failed')
              ) {
                e.preventDefault();
                void resolve();
              }
            }}
            placeholder={searchable ? t('location.placeholderSearchable') : t('location.placeholderPlain')}
            className="w-full rounded-xl border border-slate-200 bg-white px-3 py-3 pr-9 text-[15px] outline-none focus:border-teal-600 disabled:opacity-60"
          />
          {pinned && (
            <span
              aria-hidden="true"
              className="pointer-events-none absolute right-3 top-1/2 -translate-y-1/2 text-teal-700"
            >
              ✓
            </span>
          )}
        </div>

        {showResolveButton && (status === 'idle' || status === 'searching' || status === 'failed') && (
          <Button
            type="button"
            size="sm"
            variant="ghost"
            disabled={status === 'searching'}
            onClick={() => void resolve()}
          >
            {status === 'searching' ? t('location.searching') : t('location.resolve')}
          </Button>
        )}

        {pinned ? (
          <div className="flex items-start justify-between gap-2">
            <p className="text-xs text-slate-500">{t('location.pinned')}</p>
            <button
              type="button"
              className="shrink-0 text-xs font-semibold text-teal-700"
              onClick={changeArea}
            >
              {t('location.change')}
            </button>
          </div>
        ) : status === 'idle' ? (
          <p className="text-xs text-slate-500">
            {searchable ? t('location.hintSearchable') : t('location.hintPlain')}
          </p>
        ) : null}

        {status === 'results' && results.length > 0 && (
          <ul
            aria-label={t('location.results')}
            className="divide-y divide-slate-100 rounded-xl border border-slate-200 bg-white"
          >
            {results.map((result, index) => (
              <li key={`${result.id}-${index}`}>
                <button
                  type="button"
                  className="w-full px-3 py-2.5 text-left text-[14px] hover:bg-slate-50"
                  onClick={() => selectResult(result)}
                >
                  {result.label}
                </button>
              </li>
            ))}
          </ul>
        )}

        {failed && status === 'unavailable' && (
          <p className="text-xs text-slate-400">{t('location.hintPlain')}</p>
        )}

        {failed && <Banner kind="info">{t('location.resolveWarning')}</Banner>}
        {error && <Banner kind="error">{error}</Banner>}
      </div>
    );
  },
);
