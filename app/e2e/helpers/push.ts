import type { Page } from '@playwright/test';
import { createAdminClient } from './auth';

export async function stubPushApis(
  page: Page,
  endpoint: string,
  options: { permission?: 'default' | 'granted' | 'denied' } = {},
): Promise<void> {
  await page.addInitScript(
    ({
      endpoint: subscriptionEndpoint,
      permission: initialPermission,
    }: {
      endpoint: string;
      permission: 'default' | 'granted' | 'denied';
    }) => {
      const realMatchMedia = window.matchMedia.bind(window);
      window.matchMedia = (query: string) => {
        if (query.startsWith('(display-mode:')) {
          return {
            matches: query === '(display-mode: standalone)',
            media: query,
            onchange: null,
            addListener: () => {},
            removeListener: () => {},
            addEventListener: () => {},
            removeEventListener: () => {},
            dispatchEvent: () => false,
          } as MediaQueryList;
        }
        return realMatchMedia(query);
      };

      class FakeNotification {
        static permission: NotificationPermission = initialPermission;
        static requestPermission = async (): Promise<NotificationPermission> => 'granted';
      }
      Object.defineProperty(window, 'Notification', {
        configurable: true,
        value: FakeNotification,
      });

      class FakePushSubscription {
        endpoint = subscriptionEndpoint;
        toJSON() {
          return {
            endpoint: this.endpoint,
            expirationTime: null,
            keys: { p256dh: 'e2e-p256dh', auth: 'e2e-auth' },
          };
        }
        async unsubscribe() {
          if (currentSub === this) currentSub = null;
          return true;
        }
      }

      let currentSub: FakePushSubscription | null = null;
      const fakePushManager = {
        async getSubscription() {
          return currentSub;
        },
        async subscribe() {
          currentSub = new FakePushSubscription();
          return currentSub;
        },
      };
      const fakeRegistration = {
        pushManager: fakePushManager,
        async getNotifications() {
          return [];
        },
      };
      const fakeServiceWorker = {
        getRegistration: async () => fakeRegistration,
        ready: Promise.resolve(fakeRegistration),
      };
      Object.defineProperty(navigator, 'serviceWorker', {
        configurable: true,
        value: fakeServiceWorker,
      });
    },
    { endpoint, permission: options.permission ?? 'granted' },
  );
}

export async function pushRowsFor(endpoint: string): Promise<Array<{ endpoint: string; user_id: string }>> {
  const admin = createAdminClient();
  const { data, error } = await admin
    .from('push_subscriptions')
    .select('endpoint,user_id')
    .eq('endpoint', endpoint);
  if (error) throw error;
  return (data ?? []) as Array<{ endpoint: string; user_id: string }>;
}

export async function deletePushRows(endpoint: string): Promise<void> {
  const admin = createAdminClient();
  const { error } = await admin.from('push_subscriptions').delete().eq('endpoint', endpoint);
  if (error) throw error;
}
