import { describe, expect, it, vi } from 'vitest';
import {
  handlePushDispatch,
  type DispatchDeps,
  type PushSubscriptionInput,
} from '../../../supabase/functions/push-dispatch/handler';

const validPayload = {
  thread_id: '11111111-1111-1111-1111-111111111111',
  sender_handle: 'martha',
  body: 'BODY_MARKER a message preview',
  unread_count: 2,
  subscriptions: [
    {
      endpoint: 'https://push.example/ENDPOINT_MARKER_ONE',
      keys: { p256dh: 'P256DH_MARKER_ONE', auth: 'AUTH_MARKER_ONE' },
    },
    {
      endpoint: 'https://push.example/ENDPOINT_MARKER_TWO',
      keys: { p256dh: 'P256DH_MARKER_TWO', auth: 'AUTH_MARKER_TWO' },
    },
  ],
};

function makeRequest(
  body: unknown = validPayload,
  headers: Record<string, string> = { 'x-push-secret': 'shared-secret' },
  method = 'POST',
): Request {
  return new Request('https://example.test/push-dispatch', {
    method,
    headers: { 'Content-Type': 'application/json', ...headers },
    body: method === 'GET' ? undefined : JSON.stringify(body),
  });
}

function makeDeps(overrides: Partial<DispatchDeps> = {}): DispatchDeps {
  return {
    secret: 'shared-secret',
    sendPush: vi.fn().mockResolvedValue({ statusCode: 201 }),
    log: vi.fn(),
    ...overrides,
  };
}

describe('push-dispatch handler', () => {
  it('rejects a missing or wrong shared secret without sending', async () => {
    const missingDeps = makeDeps();
    const missing = await handlePushDispatch(
      makeRequest(validPayload, {}),
      missingDeps,
    );
    expect(missing.status).toBe(401);
    expect(missingDeps.sendPush).not.toHaveBeenCalled();

    const wrongDeps = makeDeps();
    const wrong = await handlePushDispatch(
      makeRequest(validPayload, { 'x-push-secret': 'wrong' }),
      wrongDeps,
    );
    expect(wrong.status).toBe(403);
    expect(wrongDeps.sendPush).not.toHaveBeenCalled();
  });

  it('returns 503 when no shared secret is configured', async () => {
    const deps = makeDeps({ secret: '' });
    const res = await handlePushDispatch(makeRequest(validPayload), deps);
    expect(res.status).toBe(503);
    expect(deps.sendPush).not.toHaveBeenCalled();
  });

  it('rejects malformed payloads with 400', async () => {
    const deps = makeDeps();
    const res = await handlePushDispatch(
      makeRequest({ ...validPayload, subscriptions: [] }),
      deps,
    );
    expect(res.status).toBe(400);
    expect(deps.sendPush).not.toHaveBeenCalled();
  });

  it('attempts every subscription and continues after a failure', async () => {
    const sendPush = vi
      .fn()
      .mockRejectedValueOnce({ statusCode: 410 })
      .mockResolvedValueOnce({ statusCode: 201 });
    const deps = makeDeps({ sendPush });
    const res = await handlePushDispatch(makeRequest(), deps);
    expect(res.status).toBe(200);
    expect(sendPush).toHaveBeenCalledTimes(2);

    const body = (await res.json()) as {
      attempted: number;
      sent: number;
      failed: number;
      results: Array<{ index: number; status: string; statusCode: number }>;
    };
    expect(body.attempted).toBe(2);
    expect(body.sent).toBe(1);
    expect(body.failed).toBe(1);
    expect(body.results[0]).toEqual({ index: 0, status: 'failed', statusCode: 410 });
    expect(body.results[1]).toEqual({ index: 1, status: 'sent', statusCode: 201 });

    const pushPayload = sendPush.mock.calls[0][1] as Record<string, unknown>;
    expect(pushPayload).toEqual({
      type: 'message',
      thread_id: validPayload.thread_id,
      sender_handle: validPayload.sender_handle,
      body: validPayload.body,
      unread_count: 2,
    });
    expect(pushPayload).not.toHaveProperty('subscriptions');
  });

  it('passes the recipient subscription to each send', async () => {
    const sendPush = vi.fn().mockResolvedValue({ statusCode: 201 });
    await handlePushDispatch(makeRequest(), makeDeps({ sendPush }));
    expect(sendPush.mock.calls[0][0]).toEqual(
      validPayload.subscriptions[0] as PushSubscriptionInput,
    );
    expect(sendPush.mock.calls[1][0]).toEqual(
      validPayload.subscriptions[1] as PushSubscriptionInput,
    );
  });

  it('never logs bodies, endpoints, keys, or the secret', async () => {
    const log = vi.fn();
    const sendPush = vi
      .fn()
      .mockRejectedValueOnce({ statusCode: 500, message: 'ENDPOINT_MARKER_ONE BODY_MARKER' })
      .mockResolvedValueOnce({ statusCode: 201 });
    const deps = makeDeps({ log, sendPush });
    await handlePushDispatch(makeRequest(), deps);

    const serialized = JSON.stringify(log.mock.calls);
    for (const marker of [
      'BODY_MARKER',
      'ENDPOINT_MARKER',
      'P256DH_MARKER',
      'AUTH_MARKER',
      'shared-secret',
    ]) {
      expect(serialized).not.toContain(marker);
    }
    expect(log).toHaveBeenCalledTimes(1);
  });

  it('does not send when the rate limiter rejects', async () => {
    const deps = makeDeps({ rateLimit: () => false });
    const res = await handlePushDispatch(makeRequest(), deps);
    expect(res.status).toBe(429);
    expect(deps.sendPush).not.toHaveBeenCalled();
  });
});
