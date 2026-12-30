import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { useAuth } from '../app/AuthProvider';
import { LanguagePicker } from '../components/LanguagePicker';
import { LocationField, type LocationValue } from '../components/LocationField';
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

function unavailableMessage(reason: Exclude<PushAvailability, 'available'>): string {
  if (reason === 'not_installed') return 'Install Plateia to turn on notifications.';
  if (reason === 'misconfigured') return "Notifications aren't available right now.";
  return "Notifications aren't supported on this browser.";
}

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
  const [notification, setNotification] = useState<NotificationState>({ status: 'loading' });
  const [notificationBusy, setNotificationBusy] = useState(false);
  const [notificationError, setNotificationError] = useState<string | null>(null);
  const [deleteOpen, setDeleteOpen] = useState(false);
  const [deleteBusy, setDeleteBusy] = useState(false);
  const [deleteError, setDeleteError] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);

  useEffect(() => {
    if (profile) {
      setHandle(profile.handle);
      setPlace({ areaLabel: profile.area_label ?? '', longitude: null, latitude: null });
      setLanguages(profile.languages.length ? profile.languages : null);
    }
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
        setNotificationError('Could not turn on notifications. Try again.');
      }
    } else {
      const remoteOk = await disableNotifications();
      setNotification({ status: 'ready', checked: false });
      if (!remoteOk) {
        setNotificationError('Turned off on this device, but could not update the server.');
      }
    }
    setNotificationBusy(false);
  }

  // The profile never exposes coordinates (by design), so we can't prefill the
  // pin — only whether one exists. Editing the label without picking a new
  // suggestion leaves the old pin in place (the RPC coalesces), so say so.
  const labelChanged = place.areaLabel.trim() !== (profile?.area_label ?? '');
  const pinKept = Boolean(profile?.has_location) && place.longitude === null && labelChanged;

  async function deleteAccount() {
    setDeleteBusy(true);
    setDeleteError(null);
    try {
      await api.deleteMyAccount();
      setDeleteOpen(false);
      await signOut();
    } catch {
      setDeleteError('Could not delete your account. Try again.');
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

      <div>
        <span className="mb-1.5 block text-[13px] font-bold text-slate-700">Notifications</span>
        {notification.status === 'loading' && (
          <p className="text-xs text-slate-500">Checking notification settings…</p>
        )}
        {notification.status === 'unavailable' && (
          <>
            <Toggle
              checked={false}
              onChange={() => {}}
              disabled
              label="Message notifications"
            />
            <p className="mt-1.5 text-xs text-slate-500">
              {unavailableMessage(notification.reason)}
            </p>
          </>
        )}
        {notification.status === 'denied' && (
          <>
            <Toggle
              checked={false}
              onChange={() => {}}
              disabled
              label="Message notifications"
            />
            <p className="mt-1.5 text-xs text-slate-500">
              Notifications are blocked in your browser settings.
            </p>
          </>
        )}
        {notification.status === 'ready' && (
          <>
            <Toggle
              checked={notification.checked}
              onChange={(v) => void toggleNotifications(v)}
              disabled={notificationBusy}
              label="Message notifications"
            />
            <p className="mt-1.5 text-xs text-slate-500">
              {notification.checked
                ? "On — you'll be notified when someone messages you."
                : 'Off — get a notification when someone messages you.'}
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

      <div className="border-t border-slate-200 pt-4">
        <Button variant="danger" className="w-full" onClick={() => setDeleteOpen(true)}>
          Delete my account
        </Button>
      </div>

      <Sheet open={deleteOpen} onClose={closeDeletePopup}>
        <h3 className="mb-1 text-base font-bold">Delete your account?</h3>
        <p className="mb-4 text-sm leading-relaxed text-slate-600">
          This permanently deletes your profile, posts, chats and messages. It cannot be undone.
        </p>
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
            {deleteBusy ? 'Deleting…' : 'Delete account'}
          </Button>
          <Button
            variant="ghost"
            className="w-full"
            disabled={deleteBusy}
            onClick={closeDeletePopup}
          >
            Cancel
          </Button>
        </div>
      </Sheet>

      <p className="text-xs text-slate-400">Plateia · the neighborhood square</p>
    </div>
  );
}
