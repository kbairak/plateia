# Design: Message Moderation Hide/Restore

## Problem Statement

Moderators can resolve report cycles and hide/restore reported posts, but reported messages still
require raw database edits to remove abusive content from participants. Messages are read directly
from `public.messages` by clients, so adding a display-only tombstone would be bypassable through
direct API reads and would not be a real moderation boundary.

This increment adds report-linked message hide/restore with server-enforced redaction, moderator
original-content visibility, atomic audit, and normal-app tombstones.

## Goals

- A moderator can hide or restore any existing message referenced by at least one current or
  historical report cycle, including messages in closed chats/threads or cycles already resolved.

- Normal participants—including the sender—receive a tombstone instead of a hidden message body
  through both normal read RPCs and direct table access. Allowlisted moderators still see the
  original body in moderation views.

- Chat history and chat-list previews never display or return a hidden body; hidden latest messages
  produce a removed-message preview instead of falling back to an older message.

- Hide/restore is available from reported-message cycle details in `/moderation` and through the
  same audited RPC path from Studio with transaction-local moderator claims.

- Hidden messages remain part of conversation chronology, ordering, sender attribution, timestamps,
  read/unread state, and existing send eligibility. They reject new reports until restored.

- Message hide/restore stays independent from report-cycle resolution and post moderation state,
  and every transition is server-authorized, locked, and audited atomically.

## Out of Scope

- Pushing hidden-message updates into already-open chats via realtime. Server enforcement is
  immediate; open screens update on next refetch/navigation.

- Sender-specific raw-body access; sender also sees the tombstone.

- Message editing/history, hard deletion, thread freezing, post hiding changes, or account actions.

- Automatic report-cycle resolution after hiding or automatic hiding after resolution.

- Actions on messages never referenced by a report cycle.

- Closed-cycle message browser or restore button outside open inbox; post-resolution restoration
  uses Studio RPC.

- Changes to unread/read calculation, message ordering, thread membership, close/reopen rules, or
  message send eligibility.

- Full audit-history UI, analytics, backfills, content snapshots, or legacy report reset.

- Moderator note/reason input, email, warnings, or reporter communication.

- Localizing moderation console strings or exposing moderation-only metadata to normal users.

## Proposed Solution

### Action model and access

Message moderation follows the existing moderator-authorized mutation pattern:

- All mutations derive actor identity from the authenticated session and re-check current private
  moderator allowlist membership.

- No caller-supplied actor parameter or separate trusted bypass RPC exists.

- Studio operations run the same RPCs inside one transaction with transaction-local moderator JWT
  claims, matching existing post/cycle runbook guidance.

- Raw `messages` moderation-state updates are unsupported because they bypass authorization,
  locking, validation, and audit.

Open reported-message cycles expose **Hide message** or **Restore message** according to current
server state, alongside existing **Dismiss reports** and **Mark actioned** actions. Post cycles
retain existing post controls. Message moderation strings remain internal English under the
moderation code area.

### Message moderation state and eligibility

A private per-message moderation state, inaccessible to normal client roles, marks hidden messages.
Absence of state means visible.

Eligibility is any existing message referenced by at least one current or historical report cycle.
This includes messages in closed threads/chats or cycles already resolved, enabling Studio
restoration after a cycle leaves the inbox. Messages without report-cycle linkage are rejected.
Hiding/restoring:

- does not modify message body text, sender, thread, timestamps other than normal state
  bookkeeping, thread/chat closure, memberships, post state, swipes, reports, or cycles;

- does not affect existing message-send eligibility;

- only changes whether normal reads return the original body or tombstone; restoration reveals the
  original body again on the next normal load.

Hide never resolves a report cycle. Resolution never hides/restores a message.

### Hard read redaction

Normal message access has two layers:

- RLS directly denies participants selecting hidden message rows from the base table, preventing
  hidden content from being fetched through arbitrary column selects or service endpoints.

- Normal chat history reads use a server-authorized query that returns every message in existing
  chronological order, but hidden messages carry no body and instead carry a moderation-hidden flag
  for tombstone rendering.

This guarantees no hidden body reaches a normal participant—sender included—through chat history,
chat previews, direct table reads, cached API responses generated after hiding, or service-side
queries. Only allowlisted moderator read paths receive original bodies. Normal responses expose
only the derived hidden state needed to render placeholders, never moderator identity or private
audit metadata.

### Normal chat surfaces

- **Thread history**: every message keeps its ID, sender relation, timestamp, alignment, and
  ordering; hidden messages render a localized tombstone instead of the body. No report action is
  offered on a tombstone, and the server rejects reporting hidden messages. Existing send behavior
  and read/unread behavior remain unchanged.

- **Chat list**: `last_at` ordering and unread semantics remain based on message records. When the
  latest message is hidden, normal list responses omit its body and carry a derived hidden-latest
  flag so the list renders a localized removed-message preview with the existing timestamp instead
  of falling back to an earlier visible message. If the latest visible message is not hidden,
  normal preview behavior remains unchanged.

- **Message metadata**: hidden messages retain sender IDs/timestamps/IDs so group sender labels,
  “mine” alignment, history boundaries, and existing read-state logic do not shift.

Already-open screens are not updated via realtime in this increment. Normal `messages INSERT`
subscriptions remain for new visible messages; hiding does not rely on raw `messages UPDATE` events
because payloads can contain the original body and are not a safe removal contract.

### Moderation inbox and Studio

Moderation read RPCs continue returning original target/context bodies to allowlisted moderators.
Message targets and bounded surrounding-context entries include derived hidden state so hidden
messages anywhere in the visible window are labeled. Hide/Restore controls apply only to the open
cycle’s reported message target; surrounding context is labeled but not actionable.

Hide and Restore require confirmation describing the effect. While pending, controls are disabled.
There are no optimistic updates:

- Hide/restore success refreshes inbox data from the server while the cycle remains open and shows
  updated state.

- Resolution success removes the cycle from open inbox after refresh.

- Failures keep server-backed data visible and show action-specific inline errors.

- Moderator denial clears moderation data and shows existing NotFound behavior.

Restoration after cycle resolution uses the same audited RPC through Studio. Studio examples
document transaction-local moderator claims and both hide and restore calls.

### Concurrency and reporting integrity

Message report submission, message-cycle resolution, and message hide/restore share
**message-first** locking:

- `report_message` locks the message target before locating/creating/reusing its open cycle.

- Cycle resolution locks the reported message target before locking/closing its cycle.

- Hide/restore locks the message target and revalidates eligibility/current hidden state.

- After waiting, operations re-read final state.

Therefore:

- A hide that commits first causes later reports against that message to fail.

- A report that commits first remains valid history and its cycle is visible to the moderator.

- Resolver/reporter races never attach a new report to a just-closed cycle.

- Duplicate or stale hide/restore/resolution requests return explicit errors and produce no
  duplicate audit entries.

Existing one-open-cycle-per-target and per-reporter-per-cycle constraints remain defense in depth.

### Audit and retention

The existing private moderation-action log is extended to record message actions with retained
`message_id`, actions `hide_message`/`restore_message`, actor reference, resulting hidden state,
and timestamp in the same transaction as state changes. Existing cycle/post action records remain
valid.

Message deletion cascades moderation state but does not delete audit rows; retained message IDs
remain without foreign keys. Moderator deletion nulls the actor reference only. Audit insertion
failure rolls back the state mutation.

No report data is cleared and no backfill is required; existing messages default visible until
acted upon. Existing applied migrations are not edited.

### Localization and rollout

Normal-user tombstone and chat-list removed-preview copy live in normal app catalogs with English
and Greek translations and are pushed to Transifex as unreviewed translations according to the repo
workflow. Moderation console strings stay internal English and outside Transifex.

This ships as one slice with no feature flag. It is compatible with existing post moderation and
cycle resolution and requires no data reset beyond additive schema/audit extension.

## Key Design Decisions

| Decision            | Choice                                                                                | Rationale                                                            |
| ------------------- | ------------------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Sender visibility   | Tombstone for all participants, sender included                                       | One uniform redaction path; only moderators need original body       |
| Realtime removal    | Server immediate; screens update on next refetch/navigation                           | Avoids unsafe raw-body update events and new invalidation complexity |
| Read boundary       | RLS blocks hidden direct rows; normal history RPC returns tombstone flag without body | Display-only filtering would remain bypassable via direct PostgREST  |
| Eligibility         | Any existing report-linked message, including resolved/closed contexts                | Enables Studio restoration without arbitrary message action API      |
| State model         | Private message-moderation side table                                                 | Keeps moderator metadata out of authenticated table-wide reads       |
| Independence        | Hide/restore and cycle resolution are separate                                        | Supports composable moderation and explicit cycle outcomes           |
| Chat-list preview   | Removed placeholder for hidden latest message; no fallback to older message           | Preserves truthful conversation chronology                           |
| Metadata            | IDs, sender, timestamp, ordering, unread/read semantics unchanged                     | Hiding removes content, not message existence                        |
| Reporting tombstone | No report UI on tombstone; server rejects hidden reports                              | Avoids futile actions and enforces contract                          |
| Locking             | Message-first for report/resolve/hide                                                 | Serializes races without deadlocks and preserves report history      |
| Audit               | Extend existing log with retained message IDs/actions                                 | Consistent accountability; survives deletion and moderator removal   |
| Data migration      | Additive schema/audit extension; no report reset/backfill                             | Existing behavior preserved; all messages visible until acted upon   |
| Localization        | New normal-app strings English+Greek, pushed unreviewed; moderation internal English  | Keeps user surfaces localized and moderation internal                |

## Integration Points

- **Messages table/RLS**: Add private moderation state and update participant SELECT policy so
  hidden rows are not directly readable; do not alter insert/send policy or thread/chat rules.

- **Normal message read API**: Replace raw table reads with server-authorized tombstone-aware
  history retrieval and update TypeScript types/pages.

- **Thread list RPC**: Derive hidden-latest state while suppressing hidden latest body; retain
  ordering/unread fields and existing post-placeholder behavior.

- **Report/message and cycle-resolution RPCs**: Preserve existing locking behavior and add hidden
  rejection to message reporting; reconciliation with message hide/restore locks.

- **Moderation read/write RPCs and inbox UI**: Expose hidden state for message targets/context, add
  audited hide/restore mutation and confirmation/error/pending behavior, add hidden badges.

- **Audit schema**: Extend private action log with retained message ID and hide/restore action
  types while keeping existing row/shape validity.

- **Normal UI/localization**: Chat detail tombstone, chat-list removed preview, localized en/el
  keys, no report affordance on tombstones; moderation UI remains English-only.

- **Docs/tests**: Studio RPC runbook, pgTAP authorization/redaction/races/audit/deletion tests,
  Vitest UI tests, Playwright moderator/message effects/chat-list tests, and existing suites.

## Data & Schema

- **Message moderation state**: Private table keyed by message ID, foreign-key cascade on message
  deletion, hidden timestamp/actor metadata hidden from client roles; absence means visible.

- **Messages RLS**: Direct participant SELECT excludes rows present in moderation state; existing
  message visibility/block/leave rules remain otherwise intact. Service/server functions bypass RLS
  only through audited/read `SECURITY DEFINER` paths.

- **Moderation action log**: Add nullable retained `message_id` without FK, extend action-type
  check with `hide_message`/`restore_message`, extend shape constraint for message actions, and add
  lookup index. Existing post/cycle audit rows remain compatible.

- **Report cycles**: No schema change required for message hiding. Existing resolved/open cycle
  state remains independent.

- **Migration compatibility**: Additive migration after current latest migration. No report-data
  clear, no message body rewrite, no backfill; existing messages default visible. No applied
  migration is edited.

## Non-Functional Requirements

- **Performance**: Normal message history remains bounded as today; hidden check is keyed on
  message ID/thread query. Moderator inbox bounded context remains unchanged.

- **Security**: Every mutation checks current allowlist membership and derives actor server-side.
  Hidden bodies never appear in normal read payloads or direct RLS reads. Reporting hidden messages
  and unlinked actions fail server-side. No actor parameter bypass.

- **Privacy**: Hidden bodies, moderator identities, audit metadata, and moderation-only state stay
  moderator/server-side. Normal responses expose only derived tombstone/latest-hidden flags.

- **Integrity**: State change and audit insert are atomic; message-first locks serialize report,
  resolve, and hide/restore races; stale transitions do not audit.

- **Observability**: Existing moderation-action log and error logging suffice; no analytics.

- **Accessibility**: Tombstones and removed previews use semantic text labels, not color alone;
  confirm/pending/error states keyboard operable with focus handling.

- **Backwards compatibility**: Existing message visibility/read/unread/send/leave/close rules,
  post-moderation behavior, report-cycle semantics, and localization workflows remain compatible
  except intended hidden-body redaction and hidden-message report rejection.

## Error Handling

- **Unauthenticated/non-moderator/revoked**: RPC rejects with no state/audit change; UI maps
  revoked access to NotFound and hides moderation data.

- **Unknown/deleted/unlinked message**: Reject without creating state or audit; wrong/non-message
  targets rejected.

- **Duplicate/stale transitions**: Hide already hidden, restore not hidden, or resolve closed cycle
  return clear errors; UI surfaces inline failure and refreshes current server state where
  appropriate.

- **Hidden message report**: Server rejects report submission; normal UI has no report action on
  tombstones.

- **Concurrent report/resolve/hide**: Message-first locking serializes operations; result is
  consistent history, no report in closed cycle, no interaction after hide without ambiguous
  partial writes.

- **Direct raw read**: RLS returns no hidden rows to participant roles; normal history RPC returns
  tombstone placeholder, not body.

- **Chat/list refresh failure**: Existing error/retry behavior remains; no optimistic tombstone or
  preview changes until authoritative server response.

- **Audit failure**: Entire state change rolls back; UI shows failure.

- **Rollback**: Redeploying old UI does not guarantee body redaction if old direct table reads
  bypass new RPC contract, so migration/RLS must remain until message moderation is intentionally
  removed; restore hidden messages via RPC before removing state/schema. Additive schema/audit may
  remain.

## Phasing

- **MVP**: Full slice in one release—private message state/RLS redaction, normal tombstone-aware
  read API, chat history/list previews, report rejection, locking updates, audited hide/restore
  RPC, moderation inbox hidden state and buttons/confirmations, Studio runbook, localization en/el
  push, and tests.

- **Deferred**: Realtime tombstone push, sender-only view, message history/edit tools, closed-cycle
  moderation browser, message-level account/email workflows, audit UI, and all other exclusions.

## Success Criteria

- [ ] Direct participant PostgREST/RLS reads cannot fetch hidden message rows/bodies; normal
      history RPC returns tombstones with metadata and no body for all participants, sender
      included; allowlisted moderators still receive originals.

- [ ] Chat thread shows localized tombstones without report buttons; chat list shows removed
      preview when latest message is hidden and never falls back to an older body; ordering/unread
      semantics remain unchanged.

- [ ] A moderator can hide/restore report-linked messages from open inbox message cycles and Studio
      with confirmation, pending/error/NotFound behavior, and server refresh;
      unlinked/wrong/revoked/ stale actions fail without audit changes.

- [ ] Hidden messages reject new reports; existing chat sends/read/close/leave behavior remains
      unchanged; hide/restore never resolves cycles or changes post/thread state.

- [ ] Message report/resolve/hide locks serialize races; no report lands in just-closed cycle and
      hide-first blocks later reports while preserving prior history.

- [ ] Moderation inbox marks hidden target/context messages while original content remains visible
      to moderators; context entries are not actionable except the cycle target.

- [ ] Message actions are audited atomically with retained message IDs, survive message deletion,
      null actor on moderator deletion, and fit existing post/cycle audit records; no report reset
      or backfill; existing migrations untouched.

- [ ] New normal-app English/Greek strings validated and pushed unreviewed to Transifex; moderation
      strings remain internal English.

- [ ] `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build`
      pass.

## Open Questions

None.
