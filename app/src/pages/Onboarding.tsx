import { useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Navigate, useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { localesToLanguageCodes } from '../lib/domain/languages';
import { useLocale } from '../app/LocaleProvider';
import { useAuth } from '../app/AuthProvider';
import { LanguagePicker } from '../components/LanguagePicker';
import {
  LocationField,
  type LocationFieldHandle,
  type LocationStatus,
  type LocationValue,
} from '../components/LocationField';
import { Banner, Button, TextField } from '../components/ui';

export default function Onboarding() {
  const { t } = useTranslation();
  const { locale } = useLocale();
  const { profile, refreshProfile, user } = useAuth();
  const navigate = useNavigate();
  const locationRef = useRef<LocationFieldHandle>(null);

  const [handle, setHandle] = useState('');
  const [place, setPlace] = useState<LocationValue>({ areaLabel: '', longitude: null, latitude: null });
  const [languages, setLanguages] = useState<string[] | null>(null);
  const [locationStatus, setLocationStatus] = useState<LocationStatus>('idle');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    const codes = localesToLanguageCodes(navigator.languages ?? []);
    if (codes.length) setLanguages(codes.slice(0, 3));
  }, []);

  // Prefill the display name from the email's local part (kbairak@gmail.com →
  // kbairak). Only ever fills a blank field, so it can't clobber typing, and it
  // is capped at the handle limit the database enforces.
  useEffect(() => {
    const local = user?.email?.split('@')[0]?.trim();
    if (!local) return;
    setHandle((current) => current || local.slice(0, 40));
  }, [user?.email]);

  // Existing accounts skip onboarding even if they land here directly or the
  // profile resolves after an auth-state transition.
  if (profile) return <Navigate to="/deck" replace />;

  function validate() {
    if (handle.trim().length === 0) {
      setError(t('onboarding.errorHandle'));
      return false;
    }
    if (!languages || languages.length === 0) {
      setError(t('onboarding.errorLanguages'));
      return false;
    }
    if (place.areaLabel.trim().length === 0) {
      setError(t('onboarding.errorArea'));
      return false;
    }
    return true;
  }

  async function submit() {
    setError(null);
    if (!validate()) return;
    setBusy(true);
    try {
      await api.upsertProfile({
        handle: handle.trim(),
        languages: languages!,
        longitude: place.longitude,
        latitude: place.latitude,
        areaLabel: place.areaLabel.trim() || null,
      });
      await api.setMyLocale(locale);
      await refreshProfile();
      navigate('/deck', { replace: true });
    } catch {
      setError(t('onboarding.errorSave'));
    } finally {
      setBusy(false);
    }
  }

  async function primaryAction() {
    setError(null);
    if (!validate()) return;
    if (locationStatus === 'idle') {
      await locationRef.current?.resolve();
      return;
    }
    if (locationStatus === 'searching' || locationStatus === 'results') return;
    await submit();
  }

  const searching = locationStatus === 'searching';
  const needsResolve = locationStatus === 'idle';
  const showPrimary = locationStatus !== 'results';

  return (
    <div className="mx-auto flex h-full max-w-md flex-col bg-slate-50">
      <div className="flex-1 space-y-4 overflow-auto p-5">
        <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">{t('onboarding.welcome')}</h2>
        <p className="-mt-2 text-sm text-slate-500">{t('onboarding.subtitle')}</p>

        <TextField label={t('onboarding.displayName')} value={handle} onChange={(e) => setHandle(e.target.value)} placeholder={t('onboarding.displayNamePlaceholder')} />

        <div>
          <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{t('onboarding.languages')}</span>
          <LanguagePicker value={languages} onChange={setLanguages} />
          <p className="mt-1 text-xs text-slate-500">{t('onboarding.languagesHint')}</p>
        </div>

        <div>
          <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{t('onboarding.area')}</span>
          <LocationField
            ref={locationRef}
            value={place}
            onChange={setPlace}
            onStatusChange={setLocationStatus}
          />
        </div>

        {error && <Banner kind="error">{error}</Banner>}

        {showPrimary && (
          <div className="pt-2">
            <Button className="w-full" onClick={() => void primaryAction()} disabled={busy || searching}>
              {searching
                ? t('onboarding.resolving')
                : needsResolve
                  ? t('onboarding.resolve')
                  : busy
                    ? t('onboarding.saving')
                    : t('onboarding.enter')}
            </Button>
          </div>
        )}
      </div>
    </div>
  );
}
