import { api } from '../api';
import { isInstalledPwa } from '../pwa/installState';
import { SUMMARY_NOTIFICATION_TAG } from './protocol';

export type PushAvailability = 'available' | 'not_installed' | 'unsupported' | 'misconfigured';

export interface PushCapabilityInput {
  installed: boolean;
  hasNotification: boolean;
  hasServiceWorker: boolean;
  hasPushManager: boolean;
  hasPublicKey: boolean;
}

export interface PushSubscriptionPayload {
  endpoint: string;
  p256dh: string;
  auth: string;
  platform: 'web';
}

interface PushSubscriptionLike {
  endpoint: string;
  toJSON: () => {
    endpoint?: string;
    keys?: Record<string, string>;
  };
}

export type EnableNotificationsResult =
  | { ok: true; subscription: PushSubscription }
  | {
      ok: false;
      reason: 'not_installed' | 'unsupported' | 'misconfigured' | 'denied' | 'error';
    };

export function getPushAvailability(input: PushCapabilityInput): PushAvailability {
  if (!input.installed) return 'not_installed';
  if (!input.hasNotification || !input.hasServiceWorker || !input.hasPushManager) {
    return 'unsupported';
  }
  if (!input.hasPublicKey) return 'misconfigured';
  return 'available';
}

export function shouldPromptNotificationsAfterFirstPost({
  postCount,
  mobile,
  availability,
  permission,
}: {
  postCount: number;
  mobile: boolean;
  availability: PushAvailability;
  permission: NotificationPermission | null;
}): boolean {
  return (
    postCount === 1 &&
    mobile &&
    availability === 'available' &&
    permission === 'default'
  );
}

function vapidPublicKey(): string {
  return (import.meta.env.VITE_VAPID_PUBLIC_KEY ?? '').trim();
}

export function currentPushAvailability(): PushAvailability {
  if (typeof window === 'undefined' || typeof navigator === 'undefined') return 'unsupported';
  return getPushAvailability({
    installed: isInstalledPwa(),
    hasNotification: 'Notification' in window,
    hasServiceWorker: 'serviceWorker' in navigator,
    hasPushManager: 'PushManager' in window,
    hasPublicKey: vapidPublicKey().length > 0,
  });
}

export function urlBase64ToUint8Array(base64String: string): Uint8Array<ArrayBuffer> {
  const padding = '='.repeat((4 - (base64String.length % 4)) % 4);
  const base64 = (base64String + padding).replace(/-/g, '+').replace(/_/g, '/');
  const rawData = atob(base64);
  const outputArray = new Uint8Array(rawData.length);
  for (let i = 0; i < rawData.length; i += 1) {
    outputArray[i] = rawData.charCodeAt(i);
  }
  return outputArray;
}

export function toPushSubscriptionPayload(
  subscription: PushSubscriptionLike,
): PushSubscriptionPayload | null {
  const json = subscription.toJSON();
  const endpoint = json.endpoint ?? subscription.endpoint;
  const p256dh = json.keys?.p256dh;
  const auth = json.keys?.auth;
  if (
    typeof endpoint !== 'string' ||
    !endpoint.startsWith('https://') ||
    typeof p256dh !== 'string' ||
    !p256dh ||
    typeof auth !== 'string' ||
    !auth
  ) {
    return null;
  }
  return { endpoint, p256dh, auth, platform: 'web' };
}

async function currentRegistration(): Promise<ServiceWorkerRegistration | null> {
  if (typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return null;
  try {
    return (await navigator.serviceWorker.getRegistration()) ?? null;
  } catch {
    return null;
  }
}

export async function getPushSubscription(): Promise<PushSubscription | null> {
  const registration = await currentRegistration();
  if (!registration?.pushManager) return null;
  try {
    return await registration.pushManager.getSubscription();
  } catch {
    return null;
  }
}

export async function enableNotifications(): Promise<EnableNotificationsResult> {
  const availability = currentPushAvailability();
  if (availability !== 'available') {
    return { ok: false, reason: availability };
  }

  const publicKey = vapidPublicKey();
  if (!publicKey) return { ok: false, reason: 'misconfigured' };

  try {
    let permission = Notification.permission;
    if (permission === 'default') {
      permission = await Notification.requestPermission();
    }
    if (permission !== 'granted') return { ok: false, reason: 'denied' };

    const registration = await navigator.serviceWorker.ready;
    let subscription = await registration.pushManager.getSubscription();
    if (!subscription) {
      subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: urlBase64ToUint8Array(publicKey),
      });
    }
    const payload = toPushSubscriptionPayload(subscription);
    if (!payload) return { ok: false, reason: 'error' };
    await api.savePushSubscription(payload);
    return { ok: true, subscription };
  } catch {
    return { ok: false, reason: 'error' };
  }
}

/** Delete the server row, then unsubscribe locally. Returns whether remote delete succeeded. */
async function removeSubscription(): Promise<boolean> {
  const subscription = await getPushSubscription();
  if (!subscription) return true;
  const endpoint = subscription.endpoint;
  let remoteOk = true;
  try {
    await api.deletePushSubscription(endpoint);
  } catch {
    remoteOk = false;
  }
  try {
    await subscription.unsubscribe();
  } catch {
    // Local unsubscribe is best effort; a dead endpoint ages out server-side.
  }
  return remoteOk;
}

export function disableNotifications(): Promise<boolean> {
  return removeSubscription();
}

export async function removePushSubscriptionOnSignOut(): Promise<void> {
  await removeSubscription().catch(() => {});
}

export async function refreshPushSubscription(): Promise<void> {
  if (typeof window === 'undefined' || !('Notification' in window)) return;
  if (Notification.permission !== 'granted') return;
  const subscription = await getPushSubscription();
  if (!subscription) return;
  const payload = toPushSubscriptionPayload(subscription);
  if (!payload) return;
  try {
    await api.savePushSubscription(payload);
  } catch {
    // Refresh is best effort; the next app open retries it.
  }
}

export async function clearPushNotifications(): Promise<void> {
  if (typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return;
  try {
    const registration = await navigator.serviceWorker.getRegistration();
    if (!registration) return;
    const notifications = await registration.getNotifications();
    for (const notification of notifications) {
      if (!notification.tag || notification.tag === SUMMARY_NOTIFICATION_TAG) {
        notification.close();
      }
    }
  } catch {
    // Clearing stale notifications is optional.
  }
}
