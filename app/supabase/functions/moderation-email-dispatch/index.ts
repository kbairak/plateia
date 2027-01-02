// Supabase Edge Function: internal moderation email outbox worker.
// Secrets (local supabase/functions/.env, hosted via `supabase secrets set`):
//   MODERATION_EMAIL_DISPATCH_SECRET, RESEND_API_KEY
// Optional: RESEND_API_URL (defaults to https://api.resend.com).

import { createClient } from 'npm:@supabase/supabase-js@2';
import {
  handleModerationEmailDispatch,
  type DispatchEmailRow,
  type SendEmailInput,
} from './handler.ts';

const dispatchSecret = Deno.env.get('MODERATION_EMAIL_DISPATCH_SECRET') ?? '';
const resendApiKey = Deno.env.get('RESEND_API_KEY') ?? '';
const resendApiUrl = (Deno.env.get('RESEND_API_URL') ?? 'https://api.resend.com').replace(/\/$/, '');
const supabaseUrl = Deno.env.get('SUPABASE_URL') ?? '';
const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';

const supabase = createClient(supabaseUrl, serviceRoleKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (!dispatchSecret || !resendApiKey || !supabaseUrl || !serviceRoleKey) {
    console.error(JSON.stringify({ event: 'moderation_email_dispatch', outcome: 'misconfigured' }));
    return json({ error: 'unavailable' }, 503);
  }

  return handleModerationEmailDispatch(req, {
    secret: dispatchSecret,
    log: (entry) => console.log(JSON.stringify(entry)),
    claimBatch: async (limit: number): Promise<DispatchEmailRow[]> => {
      const { data, error } = await supabase.rpc('claim_moderation_email_batch', {
        p_limit: limit,
      });
      if (error) throw new Error('claim_rpc_failed');
      return (data ?? []) as DispatchEmailRow[];
    },
    sendEmail: async (input: SendEmailInput): Promise<{ id: string }> => {
      let response: Response;
      try {
        response = await fetch(`${resendApiUrl}/emails`, {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${resendApiKey}`,
            'Content-Type': 'application/json',
            'Idempotency-Key': input.idempotencyKey,
          },
          body: JSON.stringify({
            from: 'Plateia <no-reply@getplateia.com>',
            to: input.to,
            subject: input.subject,
            text: input.text,
            reply_to: 'info@getplateia.com',
          }),
          signal: AbortSignal.timeout(10_000),
        });
      } catch {
        throw new Error('resend_network_error');
      }
      if (!response.ok) {
        throw new Error(`resend_status_${response.status}`);
      }
      let payload: unknown;
      try {
        payload = await response.json();
      } catch {
        throw new Error('resend_invalid_response');
      }
      if (
        !payload ||
        typeof payload !== 'object' ||
        typeof (payload as { id?: unknown }).id !== 'string' ||
        (payload as { id: string }).id.trim() === ''
      ) {
        throw new Error('resend_invalid_response');
      }
      return { id: (payload as { id: string }).id.trim() };
    },
    markAccepted: async (emailId: string, providerMessageId: string): Promise<void> => {
      const { error } = await supabase.rpc('moderation_email_mark_accepted', {
        p_email_id: emailId,
        p_provider_message_id: providerMessageId,
      });
      if (error) throw new Error('accept_rpc_failed');
    },
    markFailed: async (emailId: string, errorText: string): Promise<void> => {
      const { error } = await supabase.rpc('moderation_email_mark_failed', {
        p_email_id: emailId,
        p_error: errorText,
      });
      if (error) throw new Error('fail_rpc_failed');
    },
    cancel: async (emailId: string, reason: string): Promise<void> => {
      const { error } = await supabase.rpc('moderation_email_cancel', {
        p_email_id: emailId,
        p_reason: reason,
      });
      if (error) throw new Error('cancel_rpc_failed');
    },
  });
});
