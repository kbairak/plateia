import { useEffect, useState } from 'react';
import { Navigate, useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { localesToLanguageCodes } from '../lib/domain/languages';
import { useAuth } from '../app/AuthProvider';
import { LanguagePicker } from '../components/LanguagePicker';
import { LocationField, type LocationValue } from '../components/LocationField';
import { Banner, Button, TextField } from '../components/ui';

export default function Onboarding() {
  const { profile, refreshProfile, user } = useAuth();
  const navigate = useNavigate();

  const [handle, setHandle] = useState('');
  const [place, setPlace] = useState<LocationValue>({ areaLabel: '', longitude: null, latitude: null });
  const [languages, setLanguages] = useState<string[] | null>(null);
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

  async function submit() {
    setError(null);
    if (handle.trim().length === 0) {
      setError('Pick a display name.');
      return;
    }
    if (!languages || languages.length === 0) {
      setError('Choose at least one language.');
      return;
    }
    if (place.areaLabel.trim().length === 0) {
      setError('Add your area so the deck knows what is near you.');
      return;
    }
    setBusy(true);
    try {
      await api.upsertProfile({
        handle: handle.trim(),
        languages,
        longitude: place.longitude,
        latitude: place.latitude,
        areaLabel: place.areaLabel.trim() || null,
      });
      await refreshProfile();
      navigate('/deck', { replace: true });
    } catch {
      setError('Could not save your profile. Try again.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="mx-auto flex h-full max-w-md flex-col bg-slate-50">
      <div className="flex-1 space-y-4 overflow-auto p-5">
        <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">Welcome</h2>
        <p className="-mt-2 text-sm text-slate-500">A quick setup so the deck knows what's near you.</p>

        <TextField label="Display name" value={handle} onChange={(e) => setHandle(e.target.value)} placeholder="e.g. lena" />

        <div>
          <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Your area</span>
          <LocationField value={place} onChange={setPlace} />
        </div>

        <div>
          <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Languages you read</span>
          <LanguagePicker value={languages} onChange={setLanguages} />
          <p className="mt-1 text-xs text-slate-500">Seeds the language filter for remote posts.</p>
        </div>

        {error && <Banner kind="error">{error}</Banner>}

        <div className="pt-2">
          <Button className="w-full" onClick={() => void submit()} disabled={busy}>
            {busy ? 'Saving…' : 'Enter the square'}
          </Button>
        </div>
      </div>
    </div>
  );
}
