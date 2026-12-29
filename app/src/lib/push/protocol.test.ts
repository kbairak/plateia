import { describe, expect, it } from 'vitest';
import {
  SUMMARY_NOTIFICATION_TAG,
  buildNotificationContent,
  deepLinkForThread,
  isValidDeepLink,
  parsePushPayload,
  shouldSuppressForFocusedThread,
  truncatePreview,
  type MessagePushPayload,
} from './protocol';

const THREAD_ID = '11111111-1111-1111-1111-111111111111';

const basePayload: MessagePushPayload = {
  type: 'message',
  thread_id: THREAD_ID,
  sender_handle: 'martha',
  body: 'Hello there',
  unread_count: 1,
};

describe('push notification protocol', () => {
  it('parses valid push payloads and rejects malformed ones', () => {
    expect(parsePushPayload(JSON.stringify(basePayload))).toEqual(basePayload);
    expect(parsePushPayload(null)).toBeNull();
    expect(parsePushPayload('not json')).toBeNull();
    expect(parsePushPayload(JSON.stringify({ ...basePayload, type: 'other' }))).toBeNull();
    expect(parsePushPayload(JSON.stringify({ ...basePayload, thread_id: 'nope' }))).toBeNull();
    expect(parsePushPayload(JSON.stringify({ ...basePayload, unread_count: -1 }))).toBeNull();
  });

  it('builds a single-thread notification that opens the thread', () => {
    const content = buildNotificationContent(basePayload);
    expect(content.tag).toBe(SUMMARY_NOTIFICATION_TAG);
    expect(content.title).toBe('New message from @martha');
    expect(content.body).toBe('Hello there');
    expect(content.url).toBe(`/chats/${THREAD_ID}`);
    expect(content.data).toEqual({ url: `/chats/${THREAD_ID}`, thread_id: THREAD_ID });
  });

  it('builds a multi-thread summary that opens chats', () => {
    const content = buildNotificationContent({ ...basePayload, unread_count: 3 });
    expect(content.tag).toBe(SUMMARY_NOTIFICATION_TAG);
    expect(content.title).toBe('3 unread chats');
    expect(content.body).toBe('Latest from @martha: Hello there');
    expect(content.url).toBe('/chats');
    expect(content.data).toEqual({ url: '/chats' });
  });

  it('truncates and normalizes previews', () => {
    expect(truncatePreview('  one\n two  ', 20)).toBe('one two');
    expect(truncatePreview('x'.repeat(200)).length).toBe(140);
  });

  it('validates deep links', () => {
    expect(isValidDeepLink('/chats')).toBe(true);
    expect(isValidDeepLink(`/chats/${THREAD_ID}`)).toBe(true);
    expect(isValidDeepLink('https://evil.example/chats')).toBe(false);
    expect(isValidDeepLink('/chats/not-a-uuid')).toBe(false);
    expect(deepLinkForThread('bad')).toBe('/chats');
  });

  it('suppresses only when a focused client is already on that thread', () => {
    const focused = { url: `https://app.example/chats/${THREAD_ID}`, focused: true };
    expect(shouldSuppressForFocusedThread([focused], THREAD_ID)).toBe(true);
    expect(
      shouldSuppressForFocusedThread([{ ...focused, focused: false }], THREAD_ID),
    ).toBe(false);
    expect(
      shouldSuppressForFocusedThread(
        [{ url: 'https://app.example/chats', focused: true }],
        THREAD_ID,
      ),
    ).toBe(false);
    expect(
      shouldSuppressForFocusedThread(
        [{ url: 'not a url', focused: true }],
        THREAD_ID,
      ),
    ).toBe(false);
  });
});
