import { useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { POST_TEXT_MAX, TTL_OPTIONS, validatePostText } from '../lib/domain/posts';
import { LANGUAGE_OPTIONS } from '../lib/domain/languages';
import { useAuth } from '../app/AuthProvider';
import { LocationField, type LocationValue } from '../components/LocationField';
import { Banner, Button, Chip, Segmented, TextArea } from '../components/ui';

export default function Post() {
  const { profile } = useAuth();
  const navigate = useNavigate();

  const [text, setText] = useState('');
  const [ttl, setTtl] = useState<number | null>(null);
  const [nsfw, setNsfw] = useState(false);
  const [isRemote, setIsRemote] = useState(false);
  const [lang, setLang] = useState(profile?.languages[0] ?? 'en');
  const [place, setPlace] = useState<LocationValue>({
    areaLabel: profile?.area_label ?? '',
    longitude: null,
    latitude: null,
  });
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function publish() {
    setError(null);
    const invalid = validatePostText(text);
    if (invalid === 'empty') {
      setError('Write something first.');
      return;
    }
    if (ttl === null) {
      setError('Choose how long your post should live.');
      return;
    }
    if (!isRemote && place.areaLabel.trim().length === 0) {
      setError('Add an area, or switch this post to Remote.');
      return;
    }
    setBusy(true);
    try {
      await api.createPost({
        text: text.trim(),
        ttlSeconds: ttl,
        nsfw,
        lang,
        isRemote,
        longitude: isRemote ? null : place.longitude,
        latitude: isRemote ? null : place.latitude,
        areaLabel: isRemote ? null : place.areaLabel.trim() || null,
      });
      navigate('/posts/mine', { state: { justPublished: true } });
    } catch {
      setError('Could not publish. Try again in a moment.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="space-y-4 p-4">
      <div className="flex items-center justify-between">
        <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">New post</h2>
        <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/posts/mine')}>
          My posts ›
        </button>
      </div>
      <p className="-mt-2 text-sm text-slate-500">One note. Keep it human — direction is for the chat.</p>

      <TextArea
        value={text}
        maxLength={POST_TEXT_MAX}
        onChange={(e) => setText(e.target.value)}
        placeholder="What do you need, or what can you offer?"
      />

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">How long should it live?</span>
        <div className="flex flex-wrap gap-2">
          {TTL_OPTIONS.map((option) => (
            <Chip key={option.seconds} active={ttl === option.seconds} onClick={() => setTtl(option.seconds)}>
              {option.label}
            </Chip>
          ))}
        </div>
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Where</span>
        <Segmented
          value={isRemote ? 'remote' : 'local'}
          onChange={(value) => setIsRemote(value === 'remote')}
          options={[
            { value: 'local', label: 'Local' },
            { value: 'remote', label: 'Remote / anywhere' },
          ]}
        />
        {!isRemote && (
          <div className="mt-3">
            <LocationField value={place} onChange={setPlace} />
          </div>
        )}
      </div>

      <label className="block">
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Language</span>
        <select
          value={lang}
          onChange={(e) => setLang(e.target.value)}
          className="w-full rounded-xl border border-slate-200 bg-white px-3 py-3 text-[15px] outline-none focus:border-teal-600"
        >
          {LANGUAGE_OPTIONS.map((option) => (
            <option key={option.code} value={option.code}>
              {option.name}
            </option>
          ))}
        </select>
      </label>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Content</span>
        <Chip active={nsfw} onClick={() => setNsfw((v) => !v)}>
          Mark as NSFW
        </Chip>
        <p className="mt-1 text-xs text-slate-500">
          Hidden from people who haven't opted in. Untagged NSFW gets reported.
        </p>
      </div>

      {error && <Banner kind="error">{error}</Banner>}

      <Button className="w-full" disabled={busy} onClick={() => void publish()}>
        {busy ? 'Publishing…' : 'Publish note'}
      </Button>
    </div>
  );
}
