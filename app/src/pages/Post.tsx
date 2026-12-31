import { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { POST_TEXT_MAX, TTL_OPTIONS, validatePostText } from '../lib/domain/posts';
import { LANGUAGE_OPTIONS } from '../lib/domain/languages';
import { useAuth } from '../app/AuthProvider';
import {
  LocationField,
  type LocationStatus,
  type LocationValue,
} from '../components/LocationField';
import { Banner, Button, Chip, Segmented, TextArea } from '../components/ui';

export default function Post() {
  const { t } = useTranslation();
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
  const [locationStatus, setLocationStatus] = useState<LocationStatus>('idle');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function publish() {
    setError(null);
    const invalid = validatePostText(text);
    if (invalid === 'empty') {
      setError(t('post.errorEmpty'));
      return;
    }
    if (ttl === null) {
      setError(t('post.errorTtl'));
      return;
    }
    if (!isRemote && place.areaLabel.trim().length === 0) {
      setError(t('post.errorArea'));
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
      setError(t('post.errorPublish'));
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="space-y-4 p-4">
      <div className="flex items-center justify-between">
        <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">{t('post.title')}</h2>
        <button type="button" className="text-sm font-semibold text-teal-700" onClick={() => navigate('/posts/mine')}>
          {t('post.myPostsLink')}
        </button>
      </div>
      <p className="-mt-2 text-sm text-slate-500">{t('post.subtitle')}</p>

      <TextArea
        value={text}
        maxLength={POST_TEXT_MAX}
        onChange={(e) => setText(e.target.value)}
        placeholder={t('post.placeholder')}
      />

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{t('post.ttlHeading')}</span>
        <div className="flex flex-wrap gap-2">
          {TTL_OPTIONS.map((option) => (
            <Chip key={option.seconds} active={ttl === option.seconds} onClick={() => setTtl(option.seconds)}>
              {t(option.labelKey)}
            </Chip>
          ))}
        </div>
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{t('post.where')}</span>
        <Segmented
          value={isRemote ? 'remote' : 'local'}
          onChange={(value) => {
            const remote = value === 'remote';
            setIsRemote(remote);
            if (remote) setLocationStatus('idle');
          }}
          options={[
            { value: 'local', label: t('post.local') },
            { value: 'remote', label: t('post.remote') },
          ]}
        />
        {!isRemote && (
          <div className="mt-3">
            <LocationField
              value={place}
              onChange={setPlace}
              onStatusChange={setLocationStatus}
              showResolveButton
            />
          </div>
        )}
      </div>

      <label className="block">
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{t('post.language')}</span>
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
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">{t('post.content')}</span>
        <Chip active={nsfw} onClick={() => setNsfw((v) => !v)}>
          {t('post.nsfwChip')}
        </Chip>
        <p className="mt-1 text-xs text-slate-500">
          {t('post.nsfwHint')}
        </p>
      </div>

      {error && <Banner kind="error">{error}</Banner>}

      <Button
        className="w-full"
        disabled={busy || locationStatus === 'searching' || (!isRemote && locationStatus === 'results')}
        onClick={() => void publish()}
      >
        {busy ? t('post.publishing') : t('post.publish')}
      </Button>
    </div>
  );
}
