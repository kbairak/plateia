# Design: Moderation Email Workflow

## Problem Statement

Moderators can resolve report cycles, hide content, and restrict accounts, but there is no
controlled way to tell reporters what happened or warn the author/sender. Direct email from a
personal mailbox would be unrecorded, easy to duplicate, and disconnected from the moderation
decision.

This increment adds opt-in email alongside existing actions and a standalone warning action. Every
email intent is linked to its report cycle and moderation action, dispatched through a durable
outbox, and visible with delivery status in the same cycle detail view. The moderation list gains
cycle and email filters so resolved cycles and email failures remain discoverable.

## Goals

- Moderators can optionally email the relevant user when suspending, banning, hiding a post, or
  hiding a message; optionally email all reporters when dismissing or marking actioned; and issue
  one standalone warning per report cycle.

- Each checkbox defaults unchecked. Email is never an automatic consequence of moderation and never
  sends on Restore, Lift suspension, or Unban.

- Moderation state change, audit record, and email intent commit atomically. Provider failure never
  rolls back the moderation action.

- Every intended email is represented by one outbox row per action × cycle × recipient, with
  retained cycle/action linkage, recipient reference, status, attempts, errors, timestamps, and
  stable provider idempotency key.

- Delivery is performed by a scheduled internal worker, not the browser. Queued mail survives
  closed tabs and worker crashes; retry cannot create duplicate provider sends.

- Cycle details display per-recipient email kind, handle/fallback, current status, attempt count,
  latest error/time, accepted time, and a failed-email Retry control.

- The moderation list defaults to Open reports while supporting All/Dismissed/Actioned cycle
  filters and Any/Needs attention/Failed/Accepted/No emails filters, all applied server-side with
  keyset pagination.

- Email status is explicitly **accepted by Resend**, not delivered. No delivery/bounce webhook is
  introduced in this slice.

## Out of Scope

- Actual delivery, bounce, complaint, open, or click tracking via webhooks.

- Custom moderator notes, rich email composer, localized templates, or arbitrary recipient entry.

- Automatic email on Restore, Lift suspension, Unban, report opening, or any unselected action.

- Multiple standalone warnings in one report cycle; a second warning requires a new cycle.

- Reporter BCC/shared email or exposure of other reporters/moderator identity.

- General user search, account/activity timelines, full transport-attempt audit table, or email
  analytics dashboard.

- Automatic retry loops, delivery SLAs, or background deletion of queued/audit rows.

- Synthetic cycle details for deleted targets/cycles.

- New realtime removal or account-standing behavior changes.

- Generic email to users not connected to a report cycle.

## Proposed Solution

### Actions and email choices

Existing action confirmations gain an unchecked email option:

- **Suspend account** → `Also email the user`; fixed template includes exact suspension expiry.

- **Ban account** → `Also email the user`; fixed template states indefinite restriction.

- **Hide post** → `Also email the author`; template identifies post and includes a short excerpt.

- **Hide message** → `Also email the sender`; template identifies message and includes a short
  excerpt.

- **Dismiss reports** → `Also email the N reporters`; fixed dismissed outcome template.

- **Mark actioned** → `Also email the N reporters`; fixed actioned outcome template.

Standalone **Warn user** sends a generic community-rules warning tied to the cycle's reported
content. The warning itself is the action, so it needs no email checkbox. It requires no
content/account mutation and is limited to one warning per cycle. Once created, the action is
unavailable; failed email retries use the original outbox row. A later report cycle may receive a
new warning.

Content/account actions remain available from visible open or resolved cycles where current rules
permit the target. Dismiss/Mark actioned remain open-cycle-only. Warn user may be used once from
any visible cycle, including resolved cycles. Restore, Lift suspension, and Unban never offer
email.

### Outbox and action linkage

A private outbox stores one row per intended email, never one row per transport retry:

- Required retained `cycle_id` and `moderation_action_id`, stored without cascading foreign keys.

- Recipient user ID retained without cascading deletion; no recipient address is returned to the
  client.

- Email kind (`warning`, `author_action`, `reporter_outcome`), template key, and fixed English
  subject/text body captured at intent time.

- Status: `queued`, `sending`, `accepted`, `failed`, or `cancelled`.

- Attempt counter, latest sanitized error, queued/sending/last-attempt/accepted timestamps.

- Stable unique idempotency key and nullable Resend provider message ID.

Optional emails reuse the moderation action's audit row. Warn user adds a `warn_user` audit action
linked to cycle and target user; its resulting state means warning requested, not delivered. A
unique cycle-level constraint prevents a second standalone warning.

For every action, state mutation, moderation audit row, and outbox intent insert commit atomically.
Failure of that transaction means no moderation mutation and no email intent. Provider/transport
failure happens after commit and is recorded separately.

Retries update the same outbox row and increment attempts. No child transport-attempt table is
added; the counter, latest error, and timestamps provide the required history.

### Scheduled delivery

A scheduled internal Edge Function drains queued rows using service-role/internal-secret access:

- Only the worker can claim rows, resolve recipient addresses from `auth.users`, call Resend, and
  write transport status. Moderators cannot forge accepted status through client RPCs.

- Claims use leases. A stale `sending` lease becomes a retryable failure rather than stranding
  mail.

- Only `queued` rows are dispatched automatically. Failed rows require explicit moderator Retry.

- Each row retains one Resend idempotency key across retries, so a provider success followed by a
  database/status failure cannot produce a duplicate email.

- Resend acceptance stores provider message ID and moves the row to `accepted`.

- Resend API credentials and the dispatch secret stay server-side. Existing SMTP credentials are
  not assumed to be an API key.

- A periodic Postgres-scheduled invocation uses Vault-held function URL/shared secret, matching the
  existing Supabase dispatch pattern. Tests mock Resend and never send real mail.

Sender is `no-reply@send.getplateia.com`, with Reply-To `info@getplateia.com`. Moderator identity
is not exposed. Recipient addresses are resolved at dispatch time by the worker.

### Fixed templates

All templates are English-only plain text with no custom note:

- **Suspend**: account is locked and exact expiry in UTC.

- **Ban**: account is locked indefinitely until operator review.

- **Hide post/message**: target kind plus the current target excerpt, capped at 200 characters.

- **Dismiss**: thanks for the report, target kind, and that no enforcement was taken.

- **Actioned**: thanks for the report, target kind, and that action was taken.

- **Warn user**: generic community-rules warning tied to the reported target and excerpt.

Emails contain no exact coordinates, other reporters, report details, or moderator identity.
Outcome emails do not invent enforcement details. Suspension/ban text reflects the actual resulting
standing; hidden-content text is sent only after a successful hide.

### Cycle filters and presentation

The existing report-cycle RPC/list is extended rather than adding a separate email activity page.

Cycle filters:

- **Open** (default) — current non-empty/live-target behavior.

- **All** — open and resolved cycles.

- **Dismissed** — resolved with dismissed outcome.

- **Actioned** — resolved with actioned outcome.

Email filters:

- **Any** (default).

- **Needs attention** — at least one email `queued`, `sending`, or `failed`.

- **Failed** — at least one failed email.

- **Accepted** — at least one accepted email.

- **No emails** — no outbox rows.

Resolved cycles appear if they have reports or email records. Open cycles retain current non-empty/
live-target eligibility. Sorting remains oldest-first keyset pagination by `(opened_at, id)` with
all filters applied server-side.

Cycle rows show aggregate email badges:

- **Email failed** if any row failed.

- Otherwise **Email pending** if any row queued/sending.

- Otherwise **Email accepted** if all rows accepted.

- No badge when no email exists.

Cycle details include an Emails section with recipient handle (or deleted-user fallback), email
kind, status, attempts, latest error/time, accepted time, and Retry for failed rows. No raw email
address or moderator identity is shown.

After resolving with email selected, confirmation separates outcomes: cycle resolved and N emails
queued. An optional **View email status** action selects Needs attention and expands the cycle;
filters never silently change.

### Failure, deletion, and rollback

- Outbox/audit insertion failure rolls back the moderation mutation.

- Provider/transport failure leaves the action and resolution intact and marks email failed.

- Worker misconfiguration/outage leaves a visible retryable failure; rows are never silently
  dropped.

- Recipient account deletion before dispatch marks that recipient's row cancelled.

- Target/cycle deletion cancels unsent email and scrubs stored body/excerpt parameters while
  retaining IDs/status for audit. Deleted cycles receive no synthetic moderation-list entry.

- Restricted users can still receive email.

- Retry is available only for failed rows; it returns the row to queued and increments attempts.

- Network/client failure after commit is resolved by refreshing; stale action errors do not imply
  the original action failed.

- Rollback disables scheduled dispatch while preserving queued/audit rows. Additive schema may
  remain.

### Studio and operations

Studio uses the same audited action RPCs with transaction-local moderator claims and email intent
options. Warn user and failed-email Retry also have moderator-authorized RPCs documented in the
runbook. There is no actor parameter, raw outbox status update, or direct recipient-address path.

Deployment adds the internal Edge Function and periodic invocation through existing secrets/Vault
processes. Server-only `RESEND_API_KEY` and internal dispatch secrets are configured locally and
hosted. Rollback disables the schedule without deleting pending work.

## Key Design Decisions

| Decision            | Choice                                                                                     | Rationale                                                                     |
| ------------------- | ------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------- |
| Email model         | Explicit opt-in companion to actions plus standalone warning                               | Prevents accidental external email while supporting enforcement communication |
| Default checkbox    | Unchecked for every action                                                                 | External effects require deliberate selection                                 |
| Standalone warning  | One per cycle                                                                              | Prevents duplicate generic warnings; retry is delivery-only                   |
| Delivery status     | Stop at Resend accepted                                                                    | Avoids claiming inbox delivery without webhooks                               |
| Dispatch            | Scheduled internal worker                                                                  | Browser closure cannot strand queued mail                                     |
| Outbox granularity  | One row per action × cycle × recipient                                                     | Per-recipient privacy, status, retry, and idempotency                         |
| Attempt history     | Counter/latest error/timestamps on same row                                                | Needed visibility without a second audit system                               |
| Action linkage      | Retained cycle/action IDs without cascades                                                 | Email/audit history survives normal deletion flows                            |
| Filtering           | Cycle Open/All/Dismissed/Actioned plus email Any/Needs attention/Failed/Accepted/No emails | One list handles triage and email follow-up                                   |
| Needs attention     | queued/sending/failed                                                                      | Captures mail not yet accepted by provider                                    |
| Resolved visibility | Resolved cycles with reports or email records                                              | Keeps outcome and delivery inspectable without empty-cycle noise              |
| Retry               | Manual failed → queued; no automatic retry loop                                            | Avoids runaway external side effects                                          |
| Privacy             | Server-resolved addresses, no client email field                                           | Prevents recipient-address and moderator/reporter leaks                       |
| Templates           | Fixed English plain text, no custom note                                                   | Predictable content and no rich composer scope                                |
| Deletion            | Cancel unsent mail, scrub body/excerpt params, retain IDs/status                           | No mail into deleted context and minimal retained content                     |
| Deployment          | Internal Edge Function + scheduled Postgres/Vault invocation                               | Reuses existing infrastructure and secret boundaries                          |

## Integration Points

- **Moderation mutations and audit**: Extend hide post/message, suspend/ban, resolve, and Warn user
  to create action-linked email intents atomically. Preserve current locks, transition validation,
  and target/report-cycle rules.

- **Outbox schema**: Add private email rows and indexes for cycle/action/recipient/status; extend
  moderation action types/shape constraints for Warn user while preserving existing rows.

- **Moderation read/list RPC**: Add cycle/email filters and per-cycle email summary/details.
  Preserve oldest-first keyset pagination and existing privacy/target payload behavior.

- **Moderation UI**: Add confirmation checkboxes, standalone warning flow, row badges, email status
  section, filters, retry handling, and post-resolution status link. Moderation strings remain
  internal English outside localization catalogs.

- **Internal Edge Function**: Service-only recipient lookup, lease claims, Resend API dispatch,
  idempotency, provider ID capture, and transport status updates. No client service-role key or
  moderator-forgeable status RPC.

- **Scheduler/secrets**: Periodic invocation and Vault configuration following current Supabase
  dispatch conventions; hosted/local secrets documented without committing credentials.

- **Studio runbook**: Document email-enabled action calls, Warn user, Retry, and
  accepted-vs-delivered semantics using transaction-local claims.

- **Tests**: pgTAP for authorization, outbox linkage, filters, transitions, deletion, retries, and
  race conditions; Edge Function handler tests with mocked Resend; Vitest for
  confirmations/status/filters; Playwright for moderator email workflow and cycle visibility.

## Data & Schema

- **Moderation email outbox**: Private rows with retained cycle/action/recipient UUIDs, kind,
  template key, rendered subject/body, status, attempts, sanitized error, timestamps, idempotency
  key, and provider message ID.

- **Constraints/indexes**: Unique intended-email identity per action/recipient, one Warn user
  action per cycle, status/kind checks, and lookup indexes for cycle, action, recipient, and
  dispatch status.

- **Moderation actions**: Add `warn_user` with cycle and target-user linkage. Optional action
  emails reuse existing action rows. No email delivery claim is stored as a moderation state
  transition.

- **Filter payload**: Each cycle includes its target user/standing plus email summary and detailed
  rows needed by the UI. No recipient email address, actor/audit metadata, or exact coordinates.

- **Deletion retention**: Recipient deletion cancels unsent rows; target/cycle deletion cancels and
  scrubs body/excerpt parameters. Retained IDs/status support audit without unnecessary content or
  address retention.

- **Migration compatibility**: Additive after `0016`; existing users, reports, and actions remain
  valid. No report reset or backfill; existing cycles have no email records and appear under No
  emails.

## Non-Functional Requirements

- **Performance**: Bounded cycle pages and worker batches; indexed cycle/action/recipient/status
  lookups. No full-table client loads or unbounded automatic retry loops.

- **Security**: Every intent/retry checks current allowlist and report-cycle target. Only internal
  worker code can claim/resolve/send/update transport status. Service secrets stay server-side.

- **Privacy**: No recipient email address in moderation responses. Reporter/moderator identity,
  coordinates, unrelated account fields, and other reports are excluded from emails and payloads.

- **Integrity**: State change, moderation audit, and outbox intent are atomic. Stable provider
  idempotency keys and lease-based claims prevent duplicate or stranded sends.

- **Observability**: Outbox status/errors and existing logs are sufficient; no analytics or
  delivery webhook pipeline.

- **Accessibility**: Confirmation checkboxes, duration/action controls, filters, badges, email
  status, and Retry are keyboard operable with non-color-only labels and managed dialog focus.

- **Backwards compatibility**: Existing actions/report cycles keep current behavior with email
  disabled. No change to content/account restrictions, reporting, normal user email auth, or
  applied migrations.

## Error Handling

- **Unauthenticated/non-moderator/revoked**: Intent and Retry denied with no data or audit change.

- **Unknown/deleted/unlinked target**: Reject action; no email row is created.

- **Invalid/no-op transition**: Existing errors remain; no email intent is written.

- **Duplicate Warn user**: Reject after the first warning action; delivery retry uses the existing
  row.

- **Recipient deleted**: Row becomes cancelled and visible as such while its cycle remains
  available.

- **Target/cycle deleted**: Unsent mail cancelled, body/excerpt scrubbed, no synthetic cycle entry.

- **Claim/worker crash**: Lease expires into retryable failed state; queued rows remain persisted.

- **Provider timeout/error**: Row becomes failed with sanitized error; moderation state is
  unchanged.

- **Provider success/status-write failure**: Retry uses same idempotency key/provider identity to
  avoid duplicate sends.

- **Audit/outbox failure**: Entire moderation mutation rolls back.

- **Client/network failure after commit**: Refresh shows authoritative action/email state.

- **Rollback**: Disable scheduled dispatch; queued/audit data remains for later recovery.

## Phasing

- **Phase 1 — Reporter outcome workflow**: Outbox schema, internal scheduled worker, fixed
  dismissed/ actioned templates, email checkboxes on Resolve, cycle/email filters, cycle detail
  statuses, and failed Retry with mocked-provider tests.

- **Phase 2 — Author/sender action emails**: Optional email on Hide post/message, Suspend, and Ban,
  using the same outbox/status/retry infrastructure and action-linked templates.

- **Phase 3 — Standalone warning**: One Warn user action per cycle with audit, fixed generic
  template, duplicate protection, and Studio support.

- **Deferred**: Delivery/bounce webhooks, custom notes, localization, generic composition,
  transport attempt table, analytics, appeals, notification center, and every other exclusion.

## Success Criteria

- [ ] Optional email on Suspend/Ban/Hide post/Hide message/Dismiss/Mark actioned creates one
      correct outbox row per intended recipient only after successful mutation; Restore/Lift/Unban
      create none.

- [ ] One standalone Warn user is allowed per cycle; duplicates fail without a new audit/email row
      and delivery retry uses the existing row.

- [ ] Moderation state, audit, and intent commit atomically; provider/transport failures never roll
      back action state.

- [ ] Scheduled worker claims/dispatches queued rows with leases, server-resolved recipients,
      stable Resend idempotency, provider ID capture, and no client-forgeable transport-status
      path.

- [ ] Cycle details show per-recipient kind, handle/fallback,
      queued/sending/accepted/failed/cancelled status, attempts, errors/timestamps, and failed
      Retry. Accepted is never presented as delivered.

- [ ] Cycle list defaults to Open and supports All/Dismissed/Actioned plus Any/Needs
      attention/Failed/ Accepted/No emails server-side filters with stable keyset pagination and
      row badges.

- [ ] Resolved cycles remain discoverable through filters; deleted recipients/cycles cancel unsent
      mail and scrub content parameters without synthetic cycle entries.

- [ ] Email templates are truthful fixed English plain text with correct expiry/outcome/target
      excerpt, sender/Reply-To identity, and no reporter/moderator/coordinate leakage.

- [ ] Studio documents email-enabled actions, Warn user, Retry, and delivery semantics;
      README/secrets setup works locally and hosted without exposing service credentials.

- [ ] pgTAP, handler, Vitest, Playwright, and existing suites pass with mocked Resend;
      `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build`
      pass.

## Open Questions

None.
