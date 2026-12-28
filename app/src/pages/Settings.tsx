import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { useAuth } from '../app/AuthProvider';
import { LanguagePicker } from '../components/LanguagePicker';
import { LocationField, type LocationValue } from '../components/LocationField';
import { Banner, Button, TextField, Toggle } from '../components/ui';

const NSFW_KEY = 'plateia.nsfw';

export default function Settings() {
  const { profile, refreshProfile, signOut } = useAuth();
  const navigate = useNavigate();

  const [handle, setHandle] = useState(profile?.handle ?? '');
  const [place, setPlace] = useState<LocationValue>({
    areaLabel: profile?.area_label ?? '',
    longitude: null,
    latitude: null,
  });
  const [languages, setLanguages] = useState<string[] | null>(profile?.languages ?? null);
  const [showNsfw, setShowNsfw] = useState(() => localStorage.getItem(NSFW_KEY) === '1');
  const [error, setError] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);

  useEffect(() => {
    if (profile) {
      setHandle(profile.handle);
      setPlace({ areaLabel: profile.area_label ?? '', longitude: null, latitude: null });
      setLanguages(profile.languages.length ? profile.languages : null);
    }
  }, [profile]);

  // The profile never exposes coordinates (by design), so we can't prefill the
  // pin — only whether one exists. Editing the label without picking a new
  // suggestion leaves the old pin in place (the RPC coalesces), so say so.
  const labelChanged = place.areaLabel.trim() !== (profile?.area_label ?? '');
  const pinKept = Boolean(profile?.has_location) && place.longitude === null && labelChanged;

  async function save() {
    setError(null);
    setSaved(false);
    if (!languages || languages.length === 0) {
      setError('Choose at least one language.');
      return;
    }
    try {
      await api.upsertProfile({
        handle: handle.trim(),
        languages,
        longitude: place.longitude,
        latitude: place.latitude,
        areaLabel: place.areaLabel.trim() || null,
      });
      await refreshProfile();
      setSaved(true);
    } catch {
      setError('Could not save. Try again.');
    }
  }

  return (
    <div className="space-y-4 p-4">
      <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">Settings</h2>

      <TextField label="Display name" value={handle} onChange={(e) => setHandle(e.target.value)} />

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Your area</span>
        <LocationField value={place} onChange={setPlace} />
        {pinKept && (
          <p className="mt-1 text-xs text-amber-600">
            Your pinned location stays where it is — search and pick a suggestion to move it.
          </p>
        )}
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Languages you read</span>
        <LanguagePicker value={languages} onChange={setLanguages} />
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Content</span>
        <Toggle
          checked={showNsfw}
          onChange={(v) => {
            setShowNsfw(v);
            localStorage.setItem(NSFW_KEY, v ? '1' : '0');
          }}
          label="Show NSFW by default"
        />
      </div>

      {error && <Banner kind="error">{error}</Banner>}
      {saved && <Banner kind="info">Saved.</Banner>}

      <div className="flex flex-col gap-2 pt-2">
        <Button onClick={() => void save()}>Save</Button>
        <Button variant="ghost" onClick={() => navigate('/posts/mine')}>
          My posts
        </Button>
        <Button variant="ghost" onClick={() => void signOut()}>
          Sign out
        </Button>
      </div>

      <p className="text-xs text-slate-400">Plateia · the neighborhood square</p>
    </div>
  );
}
