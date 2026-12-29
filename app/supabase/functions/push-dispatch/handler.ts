export interface PushSubscriptionInput {
  endpoint: string;
  keys: {
    p256dh: string;
    auth: string;
  };
}

export interface DispatchPayload {
  thread_id: string;
  sender_handle: string;
  body: string;
  unread_count: number;
  subscriptions: PushSubscriptionInput[];
}

export interface PushPayload {
  type: 'message';
  thread_id: string;
  sender_handle: string;
  body: string;
  unread_count: number;
}

export interface SendPushResult {
  statusCode?: number;
}

export interface DispatchDeps {
  secret: string;
  sendPush: (subscription: PushSubscriptionInput, payload: PushPayload) => Promise<SendPushResult | void>;
  log: (entry: Record<string, unknown>) => void;
  rateLimit?: () => boolean;
}

interface Outcome {
  index: number;
  status: 'sent' | 'failed';
  statusCode: number;
}

const MAX_SUBSCRIPTIONS = 20;
const PREVIEW_MAX = 140;
const SECRET_HEADER = 'x-push-secret';

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function secretsEqual(a: string, b: string): boolean {
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) {
    diff |= left[i] ^ right[i];
  }
  return diff === 0;
}

function statusCodeFromError(error: unknown): number {
  if (error && typeof error === 'object' && 'statusCode' in error) {
    const code = (error as { statusCode?: unknown }).statusCode;
    if (typeof code === 'number' && Number.isFinite(code)) return code;
  }
  return 0;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function validatePayload(value: unknown): DispatchPayload | null {
  if (!isRecord(value)) return null;
  const { thread_id, sender_handle, body, unread_count, subscriptions } = value;
  if (typeof thread_id !== 'string' || thread_id.trim().length === 0 || thread_id.length > 100) {
    return null;
  }
  if (
    typeof sender_handle !== 'string' ||
    sender_handle.trim().length === 0 ||
    sender_handle.length > 80
  ) {
    return null;
  }
  if (typeof body !== 'string' || body.trim().length === 0 || body.length > 4000) {
    return null;
  }
  if (
    typeof unread_count !== 'number' ||
    !Number.isInteger(unread_count) ||
    unread_count < 0 ||
    unread_count > 100000
  ) {
    return null;
  }
  if (!Array.isArray(subscriptions) || subscriptions.length === 0) return null;
  if (subscriptions.length > MAX_SUBSCRIPTIONS) return null;

  const parsed: PushSubscriptionInput[] = [];
  for (const entry of subscriptions) {
    if (!isRecord(entry)) return null;
    const { endpoint, keys } = entry;
    if (
      typeof endpoint !== 'string' ||
      !endpoint.startsWith('https://') ||
      endpoint.length > 2048
    ) {
      return null;
    }
    if (!isRecord(keys)) return null;
    const { p256dh, auth } = keys;
    if (
      typeof p256dh !== 'string' ||
      p256dh.trim().length === 0 ||
      p256dh.length > 512 ||
      typeof auth !== 'string' ||
      auth.trim().length === 0 ||
      auth.length > 512
    ) {
      return null;
    }
    parsed.push({ endpoint, keys: { p256dh, auth } });
  }

  return {
    thread_id,
    sender_handle: sender_handle.trim(),
    body,
    unread_count,
    subscriptions: parsed,
  };
}

export async function handlePushDispatch(
  req: Request,
  deps: DispatchDeps,
): Promise<Response> {
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);

  if (!deps.secret) {
    deps.log({ event: 'push_dispatch', outcome: 'misconfigured' });
    return json({ error: 'unavailable' }, 503);
  }

  const providedSecret = req.headers.get(SECRET_HEADER);
  if (!providedSecret) {
    deps.log({ event: 'push_dispatch', outcome: 'rejected', reason: 'missing_secret' });
    return json({ error: 'unauthorized' }, 401);
  }
  if (!secretsEqual(providedSecret, deps.secret)) {
    deps.log({ event: 'push_dispatch', outcome: 'rejected', reason: 'wrong_secret' });
    return json({ error: 'forbidden' }, 403);
  }

  let raw: unknown;
  try {
    raw = await req.json();
  } catch {
    deps.log({ event: 'push_dispatch', outcome: 'rejected', reason: 'invalid_json' });
    return json({ error: 'invalid_payload' }, 400);
  }

  const payload = validatePayload(raw);
  if (!payload) {
    deps.log({ event: 'push_dispatch', outcome: 'rejected', reason: 'invalid_payload' });
    return json({ error: 'invalid_payload' }, 400);
  }

  if (deps.rateLimit && !deps.rateLimit()) {
    deps.log({ event: 'push_dispatch', outcome: 'rate_limited' });
    return json({ error: 'rate_limited' }, 429);
  }

  const pushPayload: PushPayload = {
    type: 'message',
    thread_id: payload.thread_id,
    sender_handle: payload.sender_handle.slice(0, 80),
    body: payload.body.trim().slice(0, PREVIEW_MAX),
    unread_count: payload.unread_count,
  };

  const outcomes: Outcome[] = [];
  for (let index = 0; index < payload.subscriptions.length; index += 1) {
    const subscription = payload.subscriptions[index];
    try {
      const result = await deps.sendPush(subscription, pushPayload);
      outcomes.push({
        index,
        status: 'sent',
        statusCode:
          result && typeof result.statusCode === 'number' && Number.isFinite(result.statusCode)
            ? result.statusCode
            : 201,
      });
    } catch (error) {
      outcomes.push({ index, status: 'failed', statusCode: statusCodeFromError(error) });
    }
  }

  const sent = outcomes.filter((o) => o.status === 'sent').length;
  const failed = outcomes.length - sent;
  deps.log({
    event: 'push_dispatch',
    subscriptions: payload.subscriptions.length,
    sent,
    failed,
    results: outcomes.map(({ index, status, statusCode }) => ({ index, status, statusCode })),
  });

  return json({
    attempted: payload.subscriptions.length,
    sent,
    failed,
    results: outcomes,
  });
}
