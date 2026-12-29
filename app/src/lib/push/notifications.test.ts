import { describe, expect, it, vi } from 'vitest';

vi.mock('../api', () => ({
  api: {
    savePushSubscription: vi.fn(),
    deletePushSubscription: vi.fn(),
  },
}));

import { syncAppBadge } from './badge';
import {
  getPushAvailability,
  shouldPromptNotificationsAfterFirstPost,
  toPushSubscriptionPayload,
  urlBase64ToUint8Array,
} from './notifications';

describe('push notification client helpers', () => {
  it('maps availability states in order', () => {
    const all = {
      installed: true,
      hasNotification: true,
      hasServiceWorker: true,
      hasPushManager: true,
      hasPublicKey: true,
    };
    expect(getPushAvailability(all)).toBe('available');
    expect(getPushAvailability({ ...all, installed: false })).toBe('not_installed');
    expect(getPushAvailability({ ...all, hasNotification: false })).toBe('unsupported');
    expect(getPushAvailability({ ...all, hasServiceWorker: false })).toBe('unsupported');
    expect(getPushAvailability({ ...all, hasPushManager: false })).toBe('unsupported');
    expect(getPushAvailability({ ...all, hasPublicKey: false })).toBe('misconfigured');
  });

  it('prompts after the first post only when eligible', () => {
    const base = {
      postCount: 1,
      mobile: true,
      availability: 'available' as const,
      permission: 'default' as const,
    };
    expect(shouldPromptNotificationsAfterFirstPost(base)).toBe(true);
    expect(shouldPromptNotificationsAfterFirstPost({ ...base, postCount: 2 })).toBe(false);
    expect(shouldPromptNotificationsAfterFirstPost({ ...base, mobile: false })).toBe(false);
    expect(
      shouldPromptNotificationsAfterFirstPost({ ...base, availability: 'not_installed' }),
    ).toBe(false);
    expect(
      shouldPromptNotificationsAfterFirstPost({ ...base, permission: 'granted' }),
    ).toBe(false);
    expect(
      shouldPromptNotificationsAfterFirstPost({ ...base, permission: 'denied' }),
    ).toBe(false);
  });

  it('decodes URL-safe base64 VAPID keys', () => {
    expect(Array.from(urlBase64ToUint8Array('AQID'))).toEqual([1, 2, 3]);
    expect(Array.from(urlBase64ToUint8Array('-_8'))).toEqual([251, 255]);
  });

  it('serializes a browser subscription for the RPC', () => {
    const payload = toPushSubscriptionPayload({
      endpoint: 'https://push.example/device',
      toJSON: () => ({
        endpoint: 'https://push.example/device',
        keys: { p256dh: 'key-p', auth: 'key-a' },
      }),
    });
    expect(payload).toEqual({
      endpoint: 'https://push.example/device',
      p256dh: 'key-p',
      auth: 'key-a',
      platform: 'web',
    });
    expect(
      toPushSubscriptionPayload({
        endpoint: 'https://push.example/device',
        toJSON: () => ({ endpoint: 'https://push.example/device', keys: {} }),
      }),
    ).toBeNull();
    expect(
      toPushSubscriptionPayload({
        endpoint: 'http://not-https.example/device',
        toJSON: () => ({
          endpoint: 'http://not-https.example/device',
          keys: { p256dh: 'p', auth: 'a' },
        }),
      }),
    ).toBeNull();
  });

  it('sets and clears the app badge defensively', async () => {
    const setAppBadge = vi.fn().mockResolvedValue(undefined);
    const clearAppBadge = vi.fn().mockResolvedValue(undefined);
    await syncAppBadge(3, { setAppBadge, clearAppBadge });
    expect(setAppBadge).toHaveBeenCalledWith(3);
    await syncAppBadge(0, { setAppBadge, clearAppBadge });
    expect(clearAppBadge).toHaveBeenCalledTimes(1);

    const failing = { setAppBadge: vi.fn().mockRejectedValue(new Error('denied')) };
    await expect(syncAppBadge(2, failing)).resolves.toBeUndefined();
  });
});
