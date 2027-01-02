export interface DispatchEmailRow {
  id: string;
  cycle_id: string;
  moderation_action_id: string;
  recipient_user_id: string;
  kind: string;
  template_key: string;
  subject: string | null;
  text_body: string | null;
  status: string;
  attempts: number;
  idempotency_key: string;
  recipient_email: string | null;
  cycle_exists: boolean;
  queued_at: string;
  created_at: string;
}

export interface SendEmailInput {
  to: string;
  subject: string;
  text: string;
  idempotencyKey: string;
}

export interface DispatchDeps {
  secret: string;
  claimBatch: (limit: number) => Promise<DispatchEmailRow[]>;
  sendEmail: (input: SendEmailInput) => Promise<{ id: string }>;
  markAccepted: (emailId: string, providerMessageId: string) => Promise<void>;
  markFailed: (emailId: string, error: string) => Promise<void>;
  cancel: (emailId: string, reason: string) => Promise<void>;
  log: (entry: Record<string, unknown>) => void;
}

type RowOutcome =
  | { id: string; status: 'accepted' }
  | { id: string; status: 'cancelled' }
  | { id: string; status: 'failed'; error: string };

const SECRET_HEADER = 'x-moderation-email-secret';
const DEFAULT_LIMIT = 10;
const MIN_LIMIT = 1;
const MAX_LIMIT = 50;
const MAX_ERROR_LENGTH = 120;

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

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function sanitizeError(error: unknown): string {
  let candidate = 'dispatch_failed';
  if (isRecord(error) && typeof error.code === 'string') {
    candidate = error.code;
  } else if (error instanceof Error && error.message.trim()) {
    candidate = error.message;
  } else if (typeof error === 'string' && error.trim()) {
    candidate = error;
  }
  const cleaned = candidate.trim().replace(/[^a-zA-Z0-9_.:-]/g, '_').slice(0, MAX_ERROR_LENGTH);
  return cleaned || 'dispatch_failed';
}

function parseLimit(raw: unknown): number | null {
  if (raw === undefined) return DEFAULT_LIMIT;
  if (typeof raw !== 'number' || !Number.isFinite(raw)) return null;
  return Math.max(MIN_LIMIT, Math.min(MAX_LIMIT, Math.trunc(raw)));
}

async function failRow(
  deps: DispatchDeps,
  row: DispatchEmailRow,
  reason: string,
  outcomes: RowOutcome[],
): Promise<void> {
  try {
    await deps.markFailed(row.id, reason);
    outcomes.push({ id: row.id, status: 'failed', error: reason });
    deps.log({ event: 'moderation_email_dispatch', id: row.id, outcome: 'failed', error: reason });
  } catch (error) {
    const statusError = sanitizeError(error);
    outcomes.push({ id: row.id, status: 'failed', error: reason });
    deps.log({
      event: 'moderation_email_dispatch',
      id: row.id,
      outcome: 'failed_status_update_failed',
      error: reason,
      status_error: statusError,
    });
  }
}

export async function handleModerationEmailDispatch(
  req: Request,
  deps: DispatchDeps,
): Promise<Response> {
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);

  if (!deps.secret) {
    deps.log({ event: 'moderation_email_dispatch', outcome: 'misconfigured' });
    return json({ error: 'unavailable' }, 503);
  }

  const providedSecret = req.headers.get(SECRET_HEADER);
  if (!providedSecret) {
    deps.log({ event: 'moderation_email_dispatch', outcome: 'rejected', reason: 'missing_secret' });
    return json({ error: 'unauthorized' }, 401);
  }
  if (!secretsEqual(providedSecret, deps.secret)) {
    deps.log({ event: 'moderation_email_dispatch', outcome: 'rejected', reason: 'wrong_secret' });
    return json({ error: 'forbidden' }, 403);
  }

  let raw: unknown = {};
  try {
    const text = await req.text();
    if (text.trim() !== '') raw = JSON.parse(text);
  } catch {
    deps.log({ event: 'moderation_email_dispatch', outcome: 'rejected', reason: 'invalid_json' });
    return json({ error: 'invalid_payload' }, 400);
  }
  if (!isRecord(raw)) {
    deps.log({ event: 'moderation_email_dispatch', outcome: 'rejected', reason: 'invalid_payload' });
    return json({ error: 'invalid_payload' }, 400);
  }
  const limit = parseLimit(raw.limit);
  if (limit === null) {
    deps.log({ event: 'moderation_email_dispatch', outcome: 'rejected', reason: 'invalid_limit' });
    return json({ error: 'invalid_payload' }, 400);
  }

  let rows: DispatchEmailRow[];
  try {
    rows = await deps.claimBatch(limit);
  } catch (error) {
    deps.log({
      event: 'moderation_email_dispatch',
      outcome: 'claim_failed',
      error: sanitizeError(error),
    });
    return json({ error: 'claim_failed' }, 500);
  }

  const outcomes: RowOutcome[] = [];
  for (const row of rows) {
    if (!row.cycle_exists) {
      try {
        await deps.cancel(row.id, 'cycle_deleted');
        outcomes.push({ id: row.id, status: 'cancelled' });
        deps.log({
          event: 'moderation_email_dispatch',
          id: row.id,
          outcome: 'cancelled',
          reason: 'cycle_deleted',
        });
      } catch (error) {
        const reason = sanitizeError(error);
        outcomes.push({ id: row.id, status: 'failed', error: reason });
        deps.log({
          event: 'moderation_email_dispatch',
          id: row.id,
          outcome: 'cancel_failed',
          reason: 'cycle_deleted',
          error: reason,
        });
      }
      continue;
    }

    if (!row.recipient_email) {
      try {
        await deps.cancel(row.id, 'recipient_deleted');
        outcomes.push({ id: row.id, status: 'cancelled' });
        deps.log({
          event: 'moderation_email_dispatch',
          id: row.id,
          outcome: 'cancelled',
          reason: 'recipient_deleted',
        });
      } catch (error) {
        const reason = sanitizeError(error);
        outcomes.push({ id: row.id, status: 'failed', error: reason });
        deps.log({
          event: 'moderation_email_dispatch',
          id: row.id,
          outcome: 'cancel_failed',
          reason: 'recipient_deleted',
          error: reason,
        });
      }
      continue;
    }

    if (!row.subject || !row.text_body) {
      await failRow(deps, row, 'missing_content', outcomes);
      continue;
    }

    try {
      const result = await deps.sendEmail({
        to: row.recipient_email,
        subject: row.subject,
        text: row.text_body,
        idempotencyKey: row.idempotency_key,
      });
      if (!result || typeof result.id !== 'string' || result.id.trim() === '') {
        throw new Error('invalid_provider_response');
      }
      try {
        await deps.markAccepted(row.id, result.id.trim());
        outcomes.push({ id: row.id, status: 'accepted' });
        deps.log({ event: 'moderation_email_dispatch', id: row.id, outcome: 'accepted' });
      } catch (error) {
        const statusError = sanitizeError(error);
        outcomes.push({ id: row.id, status: 'failed', error: statusError });
        deps.log({
          event: 'moderation_email_dispatch',
          id: row.id,
          outcome: 'accepted_status_update_failed',
          error: statusError,
        });
      }
    } catch (error) {
      await failRow(deps, row, sanitizeError(error), outcomes);
    }
  }

  const accepted = outcomes.filter((outcome) => outcome.status === 'accepted').length;
  const failed = outcomes.filter((outcome) => outcome.status === 'failed').length;
  const cancelled = outcomes.filter((outcome) => outcome.status === 'cancelled').length;
  deps.log({
    event: 'moderation_email_dispatch',
    claimed: rows.length,
    accepted,
    failed,
    cancelled,
    results: outcomes,
  });

  return json({
    claimed: rows.length,
    accepted,
    failed,
    cancelled,
    results: outcomes,
  });
}
