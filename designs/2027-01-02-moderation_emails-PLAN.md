# Plan: Moderation Email Workflow

## Assumptions

- New additive migration: `app/supabase/migrations/0017_moderation_emails.sql`; new Edge Function:
  `app/supabase/functions/moderation-email-dispatch/`.
- Worker batch size is 10, claimed `sending` leases expire after 5 minutes, and each Resend request
  times out after 10 seconds. Worker attempts increment `attempts` at claim time; manual Retry only
  requeues and does not increment by itself.
- Email filter names are stable API enums:
  `cycle_status = 'open'|'all'|'dismissed'|'actioned'` and
  `email_status = 'any'|'attention'|'failed'|'accepted'|'none'`.
- `get_moderation_report_cycles` adds optional `p_cycle_id` used by the **View email status** action
  to fetch a cycle outside the current page. The selected cycle renders in a focused card above the
  list; list order is not mutated.
- Email content is plain text stored as `subject` + `text_body` at intent time so retries send the same
  content. Excerpts use `LEFT(target_text, 200)`. No HTML body or custom note.
- The existing `get_moderation_report_cycles` JSON gains `closed_at`, `resolution`, and `emails`;
  `closed_at IS NULL` drives whether Resolve controls appear. Content/account actions remain available
  on resolved cycles as designed; Resolve controls are open-only.
- Function tests use Node's test runner through the repo's installed `tsx` (`npx tsx --test`), with
  Web-standard Request/Response handler code and no Deno import in `handler.ts`.

## Codebase Context

- Latest moderation migrations: `0013_moderation_cycle_resolution.sql` (report cycles + audit),
  `0014_post_moderation.sql`, `0015_message_moderation.sql`, and `0016_account_restrictions.sql`.
  Current action RPCs are `moderator_resolve_report_cycle`, `moderator_set_post_hidden`,
  `moderator_set_message_hidden`, `moderator_suspend_user`, `moderator_ban_user`; current read RPC is
  `get_moderation_report_cycles` with target standing fields. `moderation_actions` has actor/cycle/
  post/message/target-user fields and named action-type/shape checks.
- `app/src/moderation/` contains `ModerationPage`, `ModerationCycleCard`,
  `ModerationConfirmDialog`, and tests. Confirmation supports duration and pending/error states;
  current list only loads open cycles and currently has no email/focused-cycle UI.
- `app/supabase/functions/push-dispatch/` provides the internal-secret Edge Function pattern.
  `app/supabase/seeds/push_local.sql` configures local Vault URL/secret; `0001_init.sql` already uses
  `pg_cron` for maintenance and migrations enable `pg_net`.
- `app/src/lib/api.ts` wraps Supabase RPCs and `ApiError`; `src/lib/types.ts` contains moderation DTOs.
  `app/e2e/helpers/auth.ts` supplies local service-role fixtures only. Existing function deployment
  uses Supabase Edge Functions; no production Node server is allowed.

## Phases

### Phase 1 — Outbox schema, action integration, and base RPC coverage

> Prerequisite: none

1. Create `app/supabase/migrations/0017_moderation_emails.sql` with private outbox table
   `public.moderation_emails`:
   - `id uuid PK default gen_random_uuid()`
   - required `cycle_id`, `moderation_action_id`, `recipient_user_id` UUIDs **without cascading FKs**
   - `kind` in `warning`, `author_action`, `reporter_outcome`
   - `template_key` in `account_suspended`, `account_banned`, `post_hidden`, `message_hidden`,
     `cycle_dismissed`, `cycle_actioned`, `user_warning`
   - nullable `subject`, `text_body` (nullable only to permit post-deletion scrubbing)
   - `status` default `queued`, checked in `queued`, `sending`, `accepted`, `failed`, `cancelled`
   - `attempts integer not null default 0 check >= 0`, nullable `last_error`
   - `idempotency_key text not null unique default gen_random_uuid()::text`
   - nullable `provider_message_id`, `sending_at`, `last_attempt_at`, `accepted_at`
   - `queued_at`/`created_at` default `now()`
   - Unique `(moderation_action_id, recipient_user_id)` and unique warning per cycle using a partial
     index on `cycle_id WHERE kind = 'warning'`.
   - Indexes for `(cycle_id, created_at, id)`, `(moderation_action_id)`,
     `(recipient_user_id)`, and `(status, sending_at)`.
   - RLS enabled, no policies, revoke all from `public, anon, authenticated`.

2. Extend `moderation_actions`:
   - Add `warn_user` to action-type check.
   - Update shape check so `warn_user` requires non-null `cycle_id` and `target_user_id`, with
     `post_id`, `message_id`, `resolution` null. Existing action shapes remain valid.
   - Add unique partial index `moderation_actions_one_warn_per_cycle` on
     `cycle_id WHERE action_type = 'warn_user'`.

3. Add private helper `_insert_moderation_email(...)` used only inside audited action RPCs to insert
   one outbox row with generated idempotency key and fixed rendered content. Revoke it from all
   client roles. Action RPCs insert their moderation action with `RETURNING id`, then call helper for
   each intended recipient only when email flag is true.

4. Replace the latest action RPCs with optional email flag defaults preserving current calls:
   - `moderator_resolve_report_cycle(p_cycle_id uuid, p_outcome text,
     p_email_reporters boolean DEFAULT false)`; drop the old `(uuid,text)` overload first. After
     normal target-first/cycle-second locking and close/audit, insert one `reporter_outcome` row per
     current distinct reporter in the cycle. Use template `cycle_dismissed` or `cycle_actioned` with
     target kind and exact outcome; no report details/other reporter data.
   - `moderator_set_post_hidden(p_post_id uuid, p_hidden boolean,
     p_email_author boolean DEFAULT false)`; on hide only, insert `author_action` using template
     `post_hidden` with post excerpt. Restore never inserts email.
   - `moderator_set_message_hidden(p_message_id uuid, p_hidden boolean,
     p_email_sender boolean DEFAULT false)`; same pattern with `message_hidden`.
   - `moderator_suspend_user(p_user_id uuid, p_days integer,
     p_email_user boolean DEFAULT false)`; on successful suspension, insert `author_action` using
     `account_suspended` with exact resulting expiry rendered in UTC.
   - `moderator_ban_user(p_user_id uuid, p_email_user boolean DEFAULT false)`; insert
     `author_action` using `account_banned` with indefinite text.
   - Preserve all existing target locking, transition checks, no-op/stale errors, and audit behavior.
     Mutation + audit + all outbox inserts must remain one transaction. Drop old overloads before
     creating new signatures where necessary and reapply privileges.

5. Add `public.moderator_warn_user(p_cycle_id uuid)`:
   - Active auth + allowlist + normal target validation.
   - Read target IDs; lock the reported post/message first, then lock the cycle. Require live target
     and no prior `warn_user` action for the cycle.
   - Derive target user from post author/message sender and target text.
   - Insert `warn_user` action with actor/cycle/target user and
     `resulting_state = {"warning":"requested"}`.
   - Insert exactly one `warning` outbox row with generic community-rules body + 200-char excerpt.
   - Revoke public/anon; grant authenticated. Duplicate calls fail with
     `warning_already_issued` and create no action/email.

6. Add `public.moderator_retry_email(p_email_id uuid)`:
   - Active auth + allowlist; lock email row; require status `failed` else `email_not_retryable`.
   - If recipient user or cycle no longer exists, call the same internal cancellation helper instead
     of requeueing; cancelled rows cannot retry.
   - Set `status='queued'`, clear `last_error` and `sending_at`, keep original idempotency key and
     content/provider linkage. Do not increment attempts here; worker increments at next claim.
   - Revoke public/anon; grant authenticated.

7. Add `app/supabase/tests/030_moderation_emails.sql`:
   - Privileges, unauthenticated/nonmod/revoked rejection, optional flags default to no rows,
     reporter rows for each current reporter only, author/sender/user action rows, exact action/cycle/
     recipient/template/body linkage, no email on Restore/Lift/Unban.
   - Warn once per cycle including resolved cycles, duplicate rejection, and failed Retry behavior.
   - Fixed content: exact suspension expiry, ban indefinite, post/message excerpt, dismissed/actioned
     wording, generic warning; no coordinates, other reporters, moderator identity, or raw address in
     moderation read payload.
   - Retry only failed, preserves idempotency key/body/action/cycle/recipient, attempt semantics.
   - Deleted recipient/cycle cancellation and content scrubbing, restricted users still eligible.
   - `moderation_actions` old post/message/cycle/account audit shapes remain valid.

### Phase 2A — Internal worker, leases, Resend dispatch, and scheduler ⟳ runs in parallel with Phase 2B

> Prerequisite: Phase 1 complete

1. Add service-role-only internal RPCs in `0017_moderation_emails.sql`:
   - `claim_moderation_email_batch(p_limit integer DEFAULT 10)`:
     first marks stale `sending` rows older than 5 minutes as `failed` with
     `last_error='worker_lease_expired'` and clears `sending_at`; then selects queued IDs
     `FOR UPDATE SKIP LOCKED`, ordered by `queued_at,id`, bounded by `1..50`; sets
     `status='sending'`, `sending_at=now()`, `last_attempt_at=now()`,
     `attempts=attempts+1`; returns email row fields plus current `auth.users.email` as
     `recipient_email` and `report_cycles.id IS NOT NULL` as `cycle_exists`.
     Grant execute only to `service_role`; revoke public/anon/authenticated.
   - `moderation_email_mark_accepted(p_email_id uuid, p_provider_message_id text)`:
     sets accepted/provider ID/accepted_at, clears sending_at, clears error; service_role only.
   - `moderation_email_mark_failed(p_email_id uuid, p_error text)`:
     sets failed, sanitized bounded error, clears sending_at; service_role only.
   - `moderation_email_cancel(p_email_id uuid, p_reason text)`:
     sets cancelled with bounded reason, clears sending_at, and scrubs `subject`, `text_body`, and
     body/excerpt parameters while retaining IDs/status/history; service_role only.
   - Reapply all required function grants explicitly; never expose these RPCs to browser roles.

2. Create `app/supabase/functions/moderation-email-dispatch/handler.ts` with pure
   `handleModerationEmailDispatch(req, deps)`:
   - Require POST and `x-moderation-email-secret` matching `MODERATION_EMAIL_DISPATCH_SECRET`.
   - Parse optional `{limit}` clamped to 1–50; default 10.
   - Call `deps.claimBatch(limit)`; for each row sequentially:
     - if `cycle_exists = false`, call `deps.cancel(id, 'cycle_deleted')`;
     - if no current `recipient_email`, call `deps.cancel(id, 'recipient_deleted')`;
     - otherwise call `deps.sendEmail({to, subject, text, idempotencyKey})`, then mark accepted with
       returned provider ID;
     - on any provider/transport error, mark failed with sanitized bounded error.
   - Return JSON counts for claimed/accepted/failed/cancelled and per-row IDs/statuses, never bodies
     or addresses. Log only IDs/status/error codes.

3. Create `app/supabase/functions/moderation-email-dispatch/index.ts`:
   - Read `MODERATION_EMAIL_DISPATCH_SECRET`, `RESEND_API_KEY`, optional `RESEND_API_URL`
     (default `https://api.resend.com`), and built-in `SUPABASE_URL`/`SUPABASE_SERVICE_ROLE_KEY`.
   - Use `createClient` from `npm:@supabase/supabase-js@2` with service-role key for internal RPCs.
   - Send `POST ${RESEND_API_URL}/emails` with bearer API key and `Idempotency-Key` header; body:
     `from: 'Plateia <no-reply@send.getplateia.com>'`, `to: recipient_email`, `subject`,
     `text: text_body`, `reply_to: 'info@getplateia.com'`.
   - Require 2xx response with string `id`; otherwise fail with bounded generic status error. Never
     log API key, recipient address, body, or response payload.
   - `Deno.serve` delegates to the pure handler.

4. Add `app/supabase/functions/moderation-email-dispatch/handler.test.ts` using `node:test` and
   `node:assert/strict`: secret/method validation, claim limiting, accepted, failed, missing
   recipient/cycle cancellation, sanitized errors, idempotency key propagation, provider ID handling,
   and no address/body logging.

5. Configure scheduler/local env:
   - Add `app/supabase/seeds/moderation_email_local.sql` creating/updating Vault secrets
     `moderation_email_dispatch_url` =
     `http://host.docker.internal:54321/functions/v1/moderation-email-dispatch` and
     `moderation_email_dispatch_secret` = `local-dev-moderation-email-dispatch-secret`.
   - Update `app/package.json` `db:seed` to load it after `push_local.sql`.
   - In `0017`, schedule `plateia_moderation_email_dispatch` every minute using
     `net.http_post` with URL/secret read from Vault and body `{"limit":10}`.
   - Add placeholders to `app/supabase/functions/.env.example` for
     `MODERATION_EMAIL_DISPATCH_SECRET` and `RESEND_API_KEY`; no real secrets committed.
   - Add npm script `test:functions`: `tsx --test
     supabase/functions/moderation-email-dispatch/handler.test.ts`; add Make target
     `test-functions` and include it in `make check` dependencies.

### Phase 2B — Read RPC filters, email details, and cycle lookup ⟳ runs in parallel with Phase 2A

> Prerequisite: Phase 1 complete

1. Replace `get_moderation_report_cycles` with signature:
   `(p_limit integer DEFAULT 20, p_cursor text DEFAULT NULL,
   p_cycle_status text DEFAULT 'open', p_email_status text DEFAULT 'any',
   p_cycle_id uuid DEFAULT NULL)`.
   Drop old `(integer,text)` overload before creating the new signature; reapply grants.

2. Implement eligibility:
   - Validate cycle/email filter enums with clear errors.
   - `open`: `closed_at IS NULL`, at least one remaining report, and current live target (unchanged).
   - `all`: open cycles plus resolved cycles with reports or outbox rows.
   - `dismissed`/`actioned`: `closed_at IS NOT NULL`, matching resolution, and reports or outbox rows.
   - `p_cycle_id` restricts to one visible cycle and bypasses other filters for the focused lookup.
   - Email predicates use `EXISTS` on outbox:
     `attention` => `queued/sending/failed`; `failed` => failed; `accepted` => accepted;
     `none` => no outbox rows.
   - Preserve `(opened_at ASC, id ASC)` keyset pagination and all existing target/privacy behavior.

3. Extend cycle JSON:
   - Add `closed_at`, `resolution`.
   - Add `emails`: ordered array of `{id, kind, recipient_handle, status, attempts, last_error,
     queued_at, last_attempt_at, accepted_at, created_at}` using `LEFT JOIN profiles` for handle.
     No recipient email/address, actor metadata, or raw body.
   - Keep existing target/context bodies moderator-only and current standing fields.

4. Add pgTAP coverage in `030` or separate `031_moderation_email_filters.sql`:
   - Open default unchanged; All includes resolved with reports or email records; Dismissed/Actioned
     exact outcomes; every email filter includes/excludes correct states; no deleted synthetic cycles.
   - Keyset pagination remains stable and non-overlapping under filters; focused p_cycle_id works
     outside current page.
   - Badge input rows expose all required fields without address/body/private actor fields.

### Phase 3A — Client DTOs and API

> Prerequisite: Phase 2B contract complete

1. Update `app/src/lib/types.ts`:
   - Add `ModerationCycleStatusFilter`, `ModerationEmailStatusFilter`,
     `ModerationEmailStatus`, `ModerationEmailKind`, `ModerationEmail`, and optional
     `ModerationReportCycle.closed_at`, `resolution`, `emails`.
   - Keep post/message DTOs unchanged except new message moderation fields already present.

2. Update `app/src/lib/api.ts`:
   - `getModerationReportCycles(cursor = null, filters = {cycleStatus:'open', emailStatus:'any'})`
     passes `p_cycle_status`, `p_email_status`, cursor/limit.
   - Add `getModerationReportCycle(cycleId)` calling the same RPC with `p_cycle_id` and returning one
     cycle or null.
   - Add `emailReporters=false` to resolve; `emailAuthor=false` to post hide; `emailSender=false`
     to message hide; `emailUser=false` to suspend/ban.
   - Add `warnModerationUser(cycleId)` and `retryModerationEmail(emailId)` using `moderationRpc`.
   - Preserve existing access-denied and account-restricted error handling.

### Phase 3B — Moderation filters, confirmations, email detail, and focused status

> Prerequisite: Phase 2A and 3A complete

1. Update `app/src/moderation/ModerationConfirmDialog.tsx`:
   - Add `hide-post`/`hide-message`/`suspend-user`/`ban-user` optional email checkbox support and
     `dismiss`/`actioned` reporter checkbox support. All default unchecked.
   - Labels: `Also email the author`, `Also email the sender`, `Also email the user`,
     `Also email the N reporters`.
   - Add `warn-user` confirmation with `Send warning`; no email checkbox and no content mutation.
   - Keep duration/focus/pending/error behavior accessible.

2. Update `app/src/moderation/ModerationCycleCard.tsx`:
   - Render aggregate badge computed from `emails`: failed > pending > accepted; none if empty.
   - Show `closed_at`/resolution for resolved cycles; render Dismiss/Mark actioned only when
     `closed_at IS NULL`.
   - Add **Warn user** only when no `warning` email exists for the cycle; hide after warning intent.
   - Add **Emails** section with recipient handle/fallback, kind, status, attempts, latest error/time,
     accepted time, and Retry for failed rows. Never show recipient address or claim delivered.
   - Add callbacks for email Retry and pending state; preserve content/account controls.

3. Update `app/src/moderation/ModerationPage.tsx`:
   - Add cycle/email filter selects; changing filters clears cursor/expanded state and loads first
     page through the existing request-sequence guard; Load more uses same filters.
   - Thread unchecked email flags through every action call; warn calls standalone action.
   - After email-enabled action success show result copy such as `Cycle resolved. N emails queued.`
     and optional **View email status** action. On click, fetch exact cycle via
     `getModerationReportCycle`, set email filter to Needs attention, render it in a focused card
     above the list, and expand it without changing list order.
   - Retry failed email via API with pending state, no optimistic status; refresh current cycle after
     success. Preserve access-denied behavior and current action-specific errors; map
     `warning_already_issued` and `email_not_retryable`.

4. Update `app/src/moderation/format.ts` with pure email-label/summary helpers and tests as useful.

### Phase 4 — E2E, runbook, and verification

> Prerequisite: Phases 1–3 complete

1. Extend `app/e2e/moderation.spec.ts` (or add `moderation-emails.spec.ts`):
   - Resolve with reporter email checkbox and verify outbox/status section and cycle filters after
     resolution; use local service role only for fixture setup/status injection, never real sends.
   - Hide/suspend/ban with optional email and verify correct rows/content.
   - Warn user once; duplicate action unavailable; failed email Retry returns to queued.
   - Filter Open/All/Dismissed/Actioned and Needs attention/Failed/Accepted/No emails; focused View
     email status opens exact cycle even when it is outside current page.
   - Verify no email addresses or unrelated account data exposed and no provider calls in tests.

2. Update `README.md`:
   - Document new function/scheduler, local Vault values, hosted secrets:
     `RESEND_API_KEY`, `MODERATION_EMAIL_DISPATCH_SECRET`, `SUPABASE_URL`,
     `SUPABASE_SERVICE_ROLE_KEY`.
   - Document hosted Vault `moderation_email_dispatch_url`/`secret`, sender/Reply-To,
     accepted-not-delivered semantics, one warning per cycle, and manual Retry.
   - Add Studio examples for email-enabled Resolve/Hide/Suspend/Ban, `moderator_warn_user`, and
     `moderator_retry_email`, using transaction-local claims.

## Testing Strategy

- **pgTAP**: `app/supabase/tests/030_moderation_emails.sql` and
  `031_moderation_email_filters.sql` (plus committed `dblink` fixture in 031 if needed for duplicate
  warning/claim race). Run:
  - `make fmt-sql && make lint-sql`
  - `make db-reset && make db-seed && make db-test`
  - `make db-test` again with E2E-created rows to prove isolation.
- **Edge Function**: `app/supabase/functions/moderation-email-dispatch/handler.test.ts`; run
  `cd app && npm run test:functions`. Add this to `make check`.
- **Vitest/UI**: expand `app/src/moderation/ModerationPage.test.tsx` for default-unchecked email
  flags, filters, badges, warning, focused status, retry, denial. Run
  `cd app && npx vitest run src/moderation/ModerationPage.test.tsx` and `make check`.
- **Playwright**: targeted new moderation email spec, then full `make e2e`; no real email is sent.
- **Build**: `make build`; verify no service-role/Resend secret appears in SPA output.
- **Translations**: no new normal-app user-facing strings except email content, which is English-only
  by design. Moderation strings stay outside catalogs/Transifex.

## Success Criteria

- [ ] Optional action emails and standalone Warn user create correct cycle/action/recipient-linked
      outbox rows atomically; Restore/Lift/Unban create none; duplicate Warn user fails cleanly.
- [ ] Scheduled worker only accesses service role/internal functions; claims use `SKIP LOCKED` and
      leases, stale claims become failed, accepted/failed/cancelled transitions are correct, and
      retries preserve idempotency/content/provider identity without duplicate sends.
- [ ] Cycle list defaults Open and supports All/Dismissed/Actioned plus Any/Needs attention/Failed/
      Accepted/No emails with stable keyset pagination and focused p_cycle_id lookup.
- [ ] Cycle rows show aggregate badges; details expose per-recipient kind, handle/fallback, status,
      attempts, error/time, accepted time, and failed Retry with no address/private metadata.
- [ ] Fixed English templates contain correct suspension expiry/outcome/target excerpt and no
      reporter/moderator/coordinate leaks; accepted is never labeled delivered.
- [ ] Email failure never rolls back moderation state; deleted recipient/cycle cancellation and
      content scrubbing work; restricted users may still receive email.
- [ ] `make fmt-sql`, `make lint-sql`, `make check` (including function tests),
      `make db-seed && make db-test`, `make e2e`, and `make build` pass.
- [ ] No git commit/push and no real email sent during tests.

## Gotchas

- Optional emails need the **audit row ID** for `moderation_action_id`; use `INSERT ... RETURNING id`
  before outbox insert. Never infer it from target IDs alone.
- Drop old RPC overloads before creating new signatures with defaults. Reapply `REVOKE`/`GRANT` after
  every replacement and return-type change.
- Keep target-first/cycle-second lock order for report/resolve/warn paths; Warn user must lock target
  then cycle before checking its unique action. Do not bypass existing no-op/stale guards.
- Outbox recipient/cycle IDs must not cascade on deletion. Cancellation must scrub subject/body/
  excerpt data while retaining IDs/status; do not create placeholder cycles for deleted targets.
- `accepted` is provider acceptance only. Do not label it delivered and do not include it in Needs
  attention. Needs attention = queued/sending/failed.
- Worker must only update status through service-role-only RPCs; moderators can requeue failed rows
  but cannot mark accepted/failed/sending themselves.
- Increment attempts when the worker claims an attempt, not on Retry; otherwise one retry counts as
  two attempts. `sending` leases must recover to failed without automatic resend loops.
- Fixed body/excerpt is captured at intent time and reused for idempotent retries; no rich HTML or
  custom note. Reporter emails never include report details/other reporters; author emails include
  only their own target excerpt.
- Current open-cycle eligibility remains non-empty/live-target. Resolved cycles require reports or
  email records; empty resolved cycles without either stay excluded.
- Focused **View email status** must fetch by `p_cycle_id` rather than assuming the cycle is in the
  current page. Render focused card separately; do not prepend it and corrupt keyset order.
- Tests use local service role for fixtures/status injection only and mocked Resend for worker tests;
  no real provider traffic or secrets in the SPA.
