import assert from 'node:assert/strict';
import test from 'node:test';
import {
  handleModerationEmailDispatch,
  type DispatchDeps,
  type DispatchEmailRow,
  type SendEmailInput,
} from './handler.ts';

const SECRET = 'test-secret';

function row(overrides: Partial<DispatchEmailRow> = {}): DispatchEmailRow {
  return {
    id: 'email-1',
    cycle_id: 'cycle-1',
    moderation_action_id: 'action-1',
    recipient_user_id: 'user-1',
    kind: 'reporter_outcome',
    template_key: 'cycle_dismissed',
    subject: 'Update on your Plateia report',
    text_body: 'Thanks for reporting.',
    status: 'sending',
    attempts: 1,
    idempotency_key: 'idem-1',
    recipient_email: 'recipient@example.com',
    cycle_exists: true,
    queued_at: '2027-01-01T00:00:00Z',
    created_at: '2027-01-01T00:00:00Z',
    ...overrides,
  };
}

function request(body: unknown = { limit: 10 }, secret = SECRET, method = 'POST'): Request {
  return new Request('https://example.test/moderation-email-dispatch', {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(secret ? { 'x-moderation-email-secret': secret } : {}),
    },
    body: method === 'GET' ? undefined : JSON.stringify(body),
  });
}

function deps(overrides: Partial<DispatchDeps> = {}): {
  deps: DispatchDeps;
  logs: Array<Record<string, unknown>>;
  sent: SendEmailInput[];
  accepted: Array<{ id: string; providerId: string }>;
  failed: Array<{ id: string; error: string }>;
  cancelled: Array<{ id: string; reason: string }>;
  claimedLimits: number[];
} {
  const logs: Array<Record<string, unknown>> = [];
  const sent: SendEmailInput[] = [];
  const accepted: Array<{ id: string; providerId: string }> = [];
  const failed: Array<{ id: string; error: string }> = [];
  const cancelled: Array<{ id: string; reason: string }> = [];
  const claimedLimits: number[] = [];
  const value: DispatchDeps = {
    secret: SECRET,
    log: (entry) => logs.push(entry),
    claimBatch: async (limit) => {
      claimedLimits.push(limit);
      return [row()];
    },
    sendEmail: async (input) => {
      sent.push(input);
      return { id: 'resend-1' };
    },
    markAccepted: async (id, providerId) => {
      accepted.push({ id, providerId });
    },
    markFailed: async (id, error) => {
      failed.push({ id, error });
    },
    cancel: async (id, reason) => {
      cancelled.push({ id, reason });
    },
    ...overrides,
  };
  return { deps: value, logs, sent, accepted, failed, cancelled, claimedLimits };
}

test('rejects non-POST, missing secret, wrong secret, and invalid payloads', async () => {
  const d = deps();
  assert.equal((await handleModerationEmailDispatch(request({}, SECRET, 'GET'), d.deps)).status, 405);

  const misconfigured = deps({ secret: '' });
  assert.equal((await handleModerationEmailDispatch(request({}, SECRET), misconfigured.deps)).status, 503);
  assert.equal((await handleModerationEmailDispatch(request({}, ''), d.deps)).status, 401);
  assert.equal((await handleModerationEmailDispatch(request({}, 'wrong'), d.deps)).status, 403);

  const invalidJson = new Request('https://example.test/moderation-email-dispatch', {
    method: 'POST',
    headers: { 'x-moderation-email-secret': SECRET },
    body: '{',
  });
  assert.equal((await handleModerationEmailDispatch(invalidJson, d.deps)).status, 400);
  assert.equal(
    (await handleModerationEmailDispatch(request({ limit: 'many' }, SECRET), d.deps)).status,
    400,
  );
});

test('clamps batch limit and sends with idempotency key, then marks accepted', async () => {
  const d = deps();
  const response = await handleModerationEmailDispatch(request({ limit: 500 }), d.deps);
  assert.equal(response.status, 200);
  assert.deepEqual(d.claimedLimits, [50]);
  assert.equal(d.sent.length, 1);
  assert.equal(d.sent[0].to, 'recipient@example.com');
  assert.equal(d.sent[0].subject, 'Update on your Plateia report');
  assert.equal(d.sent[0].text, 'Thanks for reporting.');
  assert.equal(d.sent[0].idempotencyKey, 'idem-1');
  assert.deepEqual(d.accepted, [{ id: 'email-1', providerId: 'resend-1' }]);
  assert.deepEqual(await response.json(), {
    claimed: 1,
    accepted: 1,
    failed: 0,
    cancelled: 0,
    results: [{ id: 'email-1', status: 'accepted' }],
  });

  const low = deps();
  await handleModerationEmailDispatch(request({}), low.deps);
  assert.deepEqual(low.claimedLimits, [10]);
});

test('cancels missing cycle before resolving recipient, and cancels missing recipient', async () => {
  const missingCycle = deps({
    claimBatch: async () => [row({ cycle_exists: false, recipient_email: null })],
  });
  let response = await handleModerationEmailDispatch(request(), missingCycle.deps);
  assert.equal((await response.json()).cancelled, 1);
  assert.deepEqual(missingCycle.cancelled, [{ id: 'email-1', reason: 'cycle_deleted' }]);
  assert.equal(missingCycle.sent.length, 0);

  const missingRecipient = deps({
    claimBatch: async () => [row({ recipient_email: null })],
  });
  response = await handleModerationEmailDispatch(request(), missingRecipient.deps);
  assert.equal((await response.json()).cancelled, 1);
  assert.deepEqual(missingRecipient.cancelled, [
    { id: 'email-1', reason: 'recipient_deleted' },
  ]);
  assert.equal(missingRecipient.sent.length, 0);
});

test('marks provider failures with sanitized bounded errors and never logs addresses or bodies', async () => {
  const d = deps({
    sendEmail: async () => {
      throw new Error('provider error containing recipient@example.com and secret body');
    },
  });
  const response = await handleModerationEmailDispatch(request(), d.deps);
  const body = await response.json();
  assert.equal(body.failed, 1);
  assert.equal(d.failed.length, 1);
  assert.match(d.failed[0].error, /^provider_error_containing_recipient_example[._]com/);
  assert.ok(d.failed[0].error.length <= 120);
  const serializedLogs = JSON.stringify(d.logs);
  assert.equal(serializedLogs.includes('recipient@example.com'), false);
  assert.equal(serializedLogs.includes('Thanks for reporting.'), false);
});

test('fails missing content without calling provider and handles acceptance status write failure', async () => {
  const missing = deps({
    claimBatch: async () => [row({ text_body: null })],
  });
  await handleModerationEmailDispatch(request(), missing.deps);
  assert.equal(missing.sent.length, 0);
  assert.deepEqual(missing.failed, [{ id: 'email-1', error: 'missing_content' }]);

  const failedAccept = deps({
    markAccepted: async () => {
      throw new Error('db_down');
    },
  });
  const response = await handleModerationEmailDispatch(request(), failedAccept.deps);
  const body = await response.json();
  assert.equal(body.failed, 1);
  assert.equal(failedAccept.failed.length, 0);
  assert.ok(failedAccept.logs.some((entry) => entry.outcome === 'accepted_status_update_failed'));
});
