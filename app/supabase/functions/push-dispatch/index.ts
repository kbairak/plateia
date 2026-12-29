// Supabase Edge Function: stateless Web Push dispatcher.
//
// Secret (set locally in supabase/functions/.env, hosted via `supabase secrets set`):
//   PUSH_DISPATCH_SECRET, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT
//
// No Supabase client and no database credentials: Postgres decides who gets
// notified and passes the recipient's subscriptions in the request body.

import webpush from 'npm:web-push@3.6.7';
import { handlePushDispatch, type PushPayload, type PushSubscriptionInput } from './handler.ts';

const secret = Deno.env.get('PUSH_DISPATCH_SECRET') ?? '';
const vapidPublicKey = Deno.env.get('VAPID_PUBLIC_KEY') ?? '';
const vapidPrivateKey = Deno.env.get('VAPID_PRIVATE_KEY') ?? '';
const vapidSubject = Deno.env.get('VAPID_SUBJECT') ?? '';

let vapidReady = false;
if (vapidPublicKey && vapidPrivateKey && vapidSubject) {
  try {
    webpush.setVapidDetails(vapidSubject, vapidPublicKey, vapidPrivateKey);
    vapidReady = true;
  } catch {
    console.error('[push] invalid VAPID configuration');
  }
} else {
  console.error('[push] missing VAPID configuration');
}

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

// Coarse per-isolate abuse breaker, mirroring geocode's in-memory limiter.
// The shared secret is the real auth boundary; this only caps runaway bursts.
const RATE_CAPACITY = 300;
const RATE_REFILL_PER_SEC = 5;
let tokens = RATE_CAPACITY;
let updatedAt = Date.now();

function allowRequest(): boolean {
  const now = Date.now();
  const elapsed = Math.max(0, (now - updatedAt) / 1000);
  tokens = Math.min(RATE_CAPACITY, tokens + elapsed * RATE_REFILL_PER_SEC);
  updatedAt = now;
  if (tokens < 1) return false;
  tokens -= 1;
  return true;
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (!vapidReady) return json({ error: 'unavailable' }, 503);

  return handlePushDispatch(req, {
    secret,
    rateLimit: allowRequest,
    log: (entry) => console.log(JSON.stringify(entry)),
    sendPush: async (subscription: PushSubscriptionInput, payload: PushPayload) => {
      const response = await webpush.sendNotification(
        subscription,
        JSON.stringify(payload),
        { TTL: 60, urgency: 'normal' },
      );
      return { statusCode: response?.statusCode };
    },
  });
});
