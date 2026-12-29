/// <reference lib="webworker" />
import { cleanupOutdatedCaches, createHandlerBoundToURL, precacheAndRoute } from 'workbox-precaching';
import { NavigationRoute, registerRoute } from 'workbox-routing';
import { syncAppBadge } from './lib/push/badge';
import {
  buildNotificationContent,
  isValidDeepLink,
  parsePushPayload,
  shouldSuppressForFocusedThread,
} from './lib/push/protocol';

declare let self: ServiceWorkerGlobalScope & {
  __WB_MANIFEST: Array<{ url: string; revision: string | null }>;
};

precacheAndRoute(self.__WB_MANIFEST);
cleanupOutdatedCaches();
registerRoute(
  new NavigationRoute(createHandlerBoundToURL('/index.html'), {
    denylist: [/^\/api\//],
  }),
);

self.addEventListener('install', (event) => {
  event.waitUntil(self.skipWaiting());
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener('push', (event) => {
  event.waitUntil(
    (async () => {
      const payload = parsePushPayload(event.data?.text() ?? null);
      if (!payload) return;

      const clients = await self.clients.matchAll({
        type: 'window',
        includeUncontrolled: true,
      });
      if (
        shouldSuppressForFocusedThread(
          clients.map((client) => ({ url: client.url, focused: client.focused })),
          payload.thread_id,
        )
      ) {
        return;
      }

      await syncAppBadge(payload.unread_count);
      const content = buildNotificationContent(payload);
      await self.registration.showNotification(content.title, {
        body: content.body,
        icon: '/icon-192.png',
        badge: '/icon-192.png',
        tag: content.tag,
        renotify: true,
        data: content.data,
      } as NotificationOptions);
    })(),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const rawUrl = (event.notification.data as { url?: unknown } | null)?.url;
  const targetPath = typeof rawUrl === 'string' && isValidDeepLink(rawUrl) ? rawUrl : '/chats';
  event.waitUntil(
    (async () => {
      const origin = self.location.origin;
      const target = new URL(targetPath, origin).href;
      const windows = await self.clients.matchAll({
        type: 'window',
        includeUncontrolled: true,
      });
      for (const client of windows) {
        const clientUrl = new URL(client.url);
        if (clientUrl.origin !== origin) continue;
        await client.focus();
        if (clientUrl.pathname !== targetPath) {
          await client.navigate(target).catch(() => {});
        }
        return;
      }
      await self.clients.openWindow(target);
    })(),
  );
});
