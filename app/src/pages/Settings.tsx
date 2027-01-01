import { useEffect, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useTranslation } from 'react-i18next';
import { api } from '../lib/api';
import { useAuth } from '../app/AuthProvider';
import { useLocale } from '../app/LocaleProvider';
import { LanguagePicker } from '../components/LanguagePicker';
import { UiLanguageSwitcher } from '../components/UiLanguageSwitcher';
import {
  LocationField,
  type LocationFieldHandle,
  type LocationStatus,
  type LocationValue,
} from '../components/LocationField';
import {
  currentPushAvailability,
  disableNotifications,
  enableNotifications,
  getPushSubscription,
  type PushAvailability,
} from '../lib/push/notifications';
import { Banner, Button, Sheet, TextField, Toggle } from '../components/ui';

const NSFW_KEY = 'plateia.nsfw';

type NotificationState =
  | { status: 'loading' }
  | { status: 'unavailable'; reason: Exclude<PushAvailability, 'available'> }
  | { status: 'denied' }
  | { status: 'ready'; checked: boolean };

export default function Settings() {
  const { t } = useTranslation();
  const { profile, refreshProfile, signOut } = useAuth();
  const { locale, changeLocale } = useLocale();
  const navigate = useNavigate();
  const locationRef = useRef<LocationFieldHandle>(null);

  const [handle, setHandle] = useState(profile?.handle ?? '');
  const [place, setPlace] = useState<LocationValue>({
    areaLabel: profile?.area_label ?? '',
    longitude: null,
    latitude: null,
  });
  const [languages, setLanguages] = useState<string[] | null>(profile?.languages ?? null);
  const [locationStatus, setLocationStatus] = useState<LocationStatus>(
    profile?.has_location ? 'resolved' : 'idle',
  );
  const [showNsfw, setShowNsfw] = useState(() => localStorage.getItem(NSFW_KEY) === '1');
  const [notification, setNotification] = useState<NotificationState>({ status: 'loading' });
  const [notificationBusy, setNotificationBusy] = useState(false);
  const [notificationError, setNotificationError] = useState<string | null>(null);
  const [deleteOpen, setDeleteOpen] = useState(false);
  const [deleteBusy, setDeleteBusy] = useState(false);
  const [deleteError, setDeleteError] = useState<string | null>(null);
  const profileIdRef = useRef<string | null>(null);
  const [localeError, setLocaleError] = useState(false);
  const [localeBusy, setLocaleBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);

  useEffect(() => {
    if (!profile || profileIdRef.current === profile.id) return;
    profileIdRef.current = profile.id;
    setHandle(profile.handle);
    setPlace({ areaLabel: profile.area_label ?? '', longitude: null, latitude: null });
    setLanguages(profile.languages.length ? profile.languages : null);
  }, [profile]);

  useEffect(() => {
    let active = true;
    const load = async () => {
      const availability = currentPushAvailability();
      if (availability !== 'available') {
        if (active) setNotification({ status: 'unavailable', reason: availability });
        return;
      }
      if (Notification.permission === 'denied') {
        if (active) setNotification({ status: 'denied' });
        return;
      }
      const subscription =
        Notification.permission === 'granted' ? await getPushSubscription() : null;
      if (active) setNotification({ status: 'ready', checked: Boolean(subscription) });
    };
    void load();
    return () => {
      active = false;
    };
  }, []);

  async function toggleNotifications(next: boolean) {
    if (notification.status !== 'ready' || notificationBusy) return;
    setNotificationBusy(true);
    setNotificationError(null);
    if (next) {
      const result = await enableNotifications();
      if (result.ok) {
        setNotification({ status: 'ready', checked: true });
      } else if (result.reason === 'denied') {
        setNotification({ status: 'denied' });
      } else if (
        result.reason === 'not_installed' ||
        result.reason === 'unsupported' ||
        result.reason === 'misconfigured'
      ) {
        setNotification({ status: 'unavailable', reason: result.reason });
      } else {
        setNotification({ status: 'ready', checked: false });
        setNotificationError(t('settings.notificationsEnableError'));
      }
    } else {
      const remoteOk = await disableNotifications();
      setNotification({ status: 'ready', checked: false });
      if (!remoteOk) {
        setNotificationError(t('settings.notificationsServerError'));
      }
    }
    setNotificationBusy(false);
  }

  // The profile never exposes coordinates (by design), so an existing pin is
  // represented by has_location. Editing the label drops it and requires a new
  // resolution before saving (or an explicit area-only fallback warning).
  const labelChanged = place.areaLabel.trim() !== (profile?.area_label ?? '');
  const savePending = locationStatus === 'searching' || locationStatus === 'results';

  async function saveLocale(next: string) {
    setLocaleBusy(true);
    setLocaleError(false);
    try {
      await api.setMyLocale(next);
      await refreshProfile();
    } catch {
      setLocaleError(true);
    } finally {
      setLocaleBusy(false);
    }
  }

  function chooseLocale(next: string) {
    if (next === locale || localeBusy) return;
    changeLocale(next);
    void saveLocale(next);
  }

  async function deleteAccount() {
    setDeleteBusy(true);
    setDeleteError(null);
    try {
      await api.deleteMyAccount();
      setDeleteOpen(false);
      await signOut();
    } catch {
      setDeleteError(t('settings.deleteError'));
    } finally {
      setDeleteBusy(false);
    }
  }

  function closeDeletePopup() {
    if (deleteBusy) return;
    setDeleteOpen(false);
    setDeleteError(null);
  }

  async function save() {
    setError(null);
    setSaved(false);
    if (handle.trim().length === 0) {
      setError(t('settings.errorHandle'));
      return;
    }
    if (!languages || languages.length === 0) {
      setError(t('settings.errorLanguages'));
      return;
    }
    if (place.areaLabel.trim().length === 0) {
      setError(t('settings.errorArea'));
      return;
    }
    if (labelChanged && locationStatus === 'idle') {
      await locationRef.current?.resolve();
      return;
    }
    if (savePending) return;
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
      setError(t('settings.errorSave'));
    }
  }

  return (
    <div className="space-y-4 p-4">
      <h2 className="text-xs font-bold uppercase tracking-wider text-slate-500">
        {t('settings.title')}
      </h2>

      <TextField
        label={t('settings.displayName')}
        value={handle}
        onChange={(e) => setHandle(e.target.value)}
      />

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">
          {t('settings.area')}
        </span>
        <LocationField
          ref={locationRef}
          value={place}
          onChange={setPlace}
          onStatusChange={setLocationStatus}
          initialResolved={Boolean(profile?.has_location)}
          showResolveButton
        />
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">
          {t('settings.contentLanguages')}
        </span>
        <LanguagePicker value={languages} onChange={setLanguages} />
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">
          {t('settings.uiLanguage')}
        </span>
        <UiLanguageSwitcher value={locale} onChange={chooseLocale} disabled={localeBusy} />
        <p className="mt-1.5 text-xs text-slate-500">{t('settings.uiLanguageHint')}</p>
        {localeError && (
          <div className="mt-2 space-y-2">
            <Banner kind="error" onClose={() => setLocaleError(false)}>
              {t('settings.uiLanguageSaveError')}
            </Banner>
            <Button
              size="sm"
              variant="ghost"
              disabled={localeBusy}
              onClick={() => void saveLocale(locale)}
            >
              {t('common.retry')}
            </Button>
          </div>
        )}
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">
          {t('settings.content')}
        </span>
        <Toggle
          checked={showNsfw}
          onChange={(v) => {
            setShowNsfw(v);
            localStorage.setItem(NSFW_KEY, v ? '1' : '0');
          }}
          label={t('settings.showNsfw')}
        />
      </div>

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">
          {t('settings.notifications')}
        </span>
        {notification.status === 'loading' && (
          <p className="text-xs text-slate-500">{t('settings.checkingNotifications')}</p>
        )}
        {notification.status === 'unavailable' && (
          <>
            <Toggle
              checked={false}
              onChange={() => {}}
              disabled
              label={t('settings.messageNotifications')}
            />
            <p className="mt-1.5 text-xs text-slate-500">
              {notification.reason === 'not_installed'
                ? t('settings.notificationsNotInstalled')
                : notification.reason === 'misconfigured'
                  ? t('settings.notificationsMisconfigured')
                  : t('settings.notificationsUnsupported')}
            </p>
          </>
        )}
        {notification.status === 'denied' && (
          <>
            <Toggle
              checked={false}
              onChange={() => {}}
              disabled
              label={t('settings.messageNotifications')}
            />
            <p className="mt-1.5 text-xs text-slate-500">
              {t('settings.notificationsBlocked')}
            </p>
          </>
        )}
        {notification.status === 'ready' && (
          <>
            <Toggle
              checked={notification.checked}
              onChange={(v) => void toggleNotifications(v)}
              disabled={notificationBusy}
              label={t('settings.messageNotifications')}
            />
            <p className="mt-1.5 text-xs text-slate-500">
              {notification.checked
                ? t('settings.notificationsOn')
                : t('settings.notificationsOff')}
            </p>
          </>
        )}
        {notificationError && (
          <div className="mt-2">
            <Banner kind="error" onClose={() => setNotificationError(null)}>
              {notificationError}
            </Banner>
          </div>
        )}
      </div>

      {error && <Banner kind="error">{error}</Banner>}
      {saved && <Banner kind="info">{t('common.saved')}</Banner>}

      <div className="flex flex-col gap-2 pt-2">
        <Button onClick={() => void save()} disabled={savePending}>
          {locationStatus === 'searching' ? t('onboarding.resolving') : t('common.save')}
        </Button>
        <Button variant="ghost" onClick={() => navigate('/posts/mine')}>
          {t('settings.myPosts')}
        </Button>
        <Button variant="ghost" onClick={() => navigate('/settings/blocked')}>
          {t('settings.blocked')}
        </Button>
        <Button variant="ghost" onClick={() => void signOut()}>
          {t('settings.signOut')}
        </Button>
      </div>

      <div className="border-t border-slate-200 pt-4">
        <Button variant="danger" className="w-full" onClick={() => setDeleteOpen(true)}>
          {t('settings.deleteAccount')}
        </Button>
      </div>

      <Sheet open={deleteOpen} onClose={closeDeletePopup}>
        <h3 className="mb-1 text-base font-bold">{t('settings.deleteTitle')}</h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">{t('settings.deleteBody')}</p>
        {deleteError && (
          <div className="mb-3">
            <Banner kind="error" onClose={() => setDeleteError(null)}>
              {deleteError}
            </Banner>
          </div>
        )}
        <div className="flex flex-col gap-2">
          <Button
            variant="danger"
            className="w-full"
            disabled={deleteBusy}
            onClick={() => void deleteAccount()}
          >
            {deleteBusy ? t('settings.deleting') : t('settings.deleteButton')}
          </Button>
          <Button
            variant="ghost"
            className="w-full"
            disabled={deleteBusy}
            onClick={closeDeletePopup}
          >
            {t('common.cancel')}
          </Button>
        </div>
      </Sheet>

      <p className="text-xs text-slate-400">{t('settings.footer')}</p>
    </div>
  );
}
