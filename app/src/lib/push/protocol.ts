export const SUMMARY_NOTIFICATION_TAG = 'plateia:unread-summary';
export const PUSH_PREVIEW_MAX = 140;
export const CHATS_PATH = '/chats';

export interface MessagePushPayload {
  type: 'message';
  thread_id: string;
  sender_handle: string;
  body: string;
  unread_count: number;
}

export interface NotificationContent {
  tag: string;
  title: string;
  body: string;
  url: string;
  data: {
    url: string;
    thread_id?: string;
  };
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const THREAD_PATH_RE = /^\/chats\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function truncatePreview(body: string, max = PUSH_PREVIEW_MAX): string {
  return body.trim().replace(/\s+/g, ' ').slice(0, max);
}

export function deepLinkForThread(threadId: string): string {
  return UUID_RE.test(threadId) ? `${CHATS_PATH}/${threadId}` : CHATS_PATH;
}

export function isValidDeepLink(value: string): boolean {
  return value === CHATS_PATH || THREAD_PATH_RE.test(value);
}

export function parsePushPayload(raw: string | null | undefined): MessagePushPayload | null {
  if (!raw) return null;
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!isRecord(value)) return null;
  const { type, thread_id, sender_handle, body, unread_count } = value;
  if (type !== 'message') return null;
  if (typeof thread_id !== 'string' || !UUID_RE.test(thread_id)) return null;
  if (
    typeof sender_handle !== 'string' ||
    sender_handle.trim().length === 0 ||
    sender_handle.length > 80
  ) {
    return null;
  }
  if (typeof body !== 'string' || body.trim().length === 0) return null;
  if (
    typeof unread_count !== 'number' ||
    !Number.isInteger(unread_count) ||
    unread_count < 0 ||
    unread_count > 100000
  ) {
    return null;
  }
  return {
    type: 'message',
    thread_id,
    sender_handle: sender_handle.trim(),
    body,
    unread_count,
  };
}

export function buildNotificationContent(payload: MessagePushPayload): NotificationContent {
  const handle = payload.sender_handle.slice(0, 80);
  const preview = truncatePreview(payload.body);
  if (payload.unread_count > 1) {
    return {
      tag: SUMMARY_NOTIFICATION_TAG,
      title: `${payload.unread_count} unread chats`,
      body: `Latest from @${handle}: ${preview}`,
      url: CHATS_PATH,
      data: { url: CHATS_PATH },
    };
  }
  const url = deepLinkForThread(payload.thread_id);
  return {
    tag: SUMMARY_NOTIFICATION_TAG,
    title: `New message from @${handle}`,
    body: preview,
    url,
    data: { url, thread_id: payload.thread_id },
  };
}

export function shouldSuppressForFocusedThread(
  clients: Array<{ url: string; focused?: boolean }>,
  threadId: string,
): boolean {
  const target = `${CHATS_PATH}/${threadId}`;
  return clients.some((client) => {
    if (!client.focused) return false;
    try {
      return new URL(client.url).pathname === target;
    } catch {
      return false;
    }
  });
}
