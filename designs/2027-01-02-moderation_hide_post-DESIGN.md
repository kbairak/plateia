# Design: Report-cycle Moderation Actions

## Problem Statement

The existing `/moderation` inbox lets allowlisted moderators inspect open post and message report
cycles, but every follow-up still requires manual table edits in Supabase Studio. Moderators cannot
close a triaged cycle or take action on reported content through a controlled, auditable operation.

This increment adds two deliberately narrow capabilities: resolving any open report cycle and
hiding/restoring posts linked to report cycles. The same server-authorized operations are available
through buttons on existing inbox details and through documented Studio RPC calls. No general
moderation browser or arbitrary-target action API is introduced.

## Goals

- A moderator can explicitly resolve an open post or message report cycle as `dismissed` or
  `actioned`.

- A moderator can hide or restore an existing post referenced by at least one report cycle,
  including a closed/expired post or a post whose cycles are all resolved.

- Hidden posts disappear from normal discovery/interested and cannot acquire new swipes, chats,
  reports, group creation, or group-member additions. Existing linked conversations remain usable.

- Post hide/restore and cycle resolution remain independent. Hiding never automatically resolves a
  cycle, and resolving never changes target visibility.

- Reporting and cycle resolution use compatible locking so a submitted report cannot be inserted
  into a cycle that was concurrently resolved.

- Every successful action re-checks current allowlist membership, validates the transition, changes
  state and appends its audit record atomically, and is immediately enforced on subsequent server
  requests.

- Existing inbox users get clear confirmations, pending states, server-refreshed results, and
  action-specific errors. Non-moderators receive no moderation data or mutation capability.

## Out of Scope

- Message hide/restore or message-body redaction.

- Freezing existing linked chats or blocking message sends while a post is hidden.

- Account warnings, suspension, bans, emails, or reporter replies.

- Actions on posts that have never been referenced by a report cycle.

- A general Posts, Messages, Chats, or Users moderation browser.

- Closed-cycle browsing or a Restore button outside the current open inbox. Restoration after the
  cycle leaves the inbox uses the same RPC through Studio.

- Automatic cycle resolution after hiding or automatic hiding after resolution.

- Hard deletion of content or accounts.

- Full activity timelines, audit-history screens, analytics, backfills, or content snapshots.

- Freeform moderation reasons/notes in this increment.

- New realtime subscriptions or immediate removal from already-open normal screens without a
  refetch.

- Changes to normal post lifecycle, expiry, swipe counts, thread membership, or report-cascade
  rules beyond the explicit hidden-state and concurrency behavior below.

- Message-report changes other than the shared cycle-resolution locking protocol.

- Moderator tiers, management UI, or capability-specific permissions.

## Proposed Solution

### Action model and access

All mutations are moderator-authorized RPC operations. They derive the actor from the authenticated
session, require current membership in the existing private moderator allowlist, and never accept a
caller-supplied actor identity.

The UI calls these operations only from existing open-cycle details:

- Post and message cycles offer **Dismiss reports** and **Mark actioned**.

- Post cycles additionally offer **Hide post** or **Restore post**, according to current server
  state.

- Message cycles receive no content-action button in this increment.

The hide/restore operation accepts a post only if at least one current or historical report cycle
references it. This permits restoration after resolution without opening an arbitrary-post
moderation surface. UI exposure remains limited to posts reachable through the open inbox.

Studio uses the same RPCs. Because the SQL editor has no end-user JWT by default, the runbook
documents a single transaction containing transaction-local moderator JWT claims followed by the
RPC call. No separate trusted bypass function or actor parameter exists. Raw table updates are
retired as the supported resolution/hide workflow because they bypass authorization, locking,
transition validation, and audit insertion.

### Cycle resolution

Resolution is explicit and independent for both post and message cycles:

- `dismissed` closes the cycle without changing the target.

- `actioned` closes the cycle with a moderator-declared enforcement outcome; hiding first is not
  required because enforcement may have occurred through another trusted process.

- Only an open cycle can be resolved. Resolving an already closed cycle is rejected as a stale
  action.

- Closing records the close time, resolver, and outcome. The existing `closed_at` value remains the
  canonical close timestamp.

- The current open cycle disappears from the inbox after the next successful refresh.

- Future reports create a fresh cycle under the existing one-open-cycle-per-target rule. A hidden
  post rejects new reports until restored; message reporting is otherwise unchanged.

Cycle resolution never hides, restores, closes, expires, or deletes the target.

### Post moderation state

Post moderation visibility is independent from the existing post lifecycle. A separate hidden state
is used rather than `status = 'closed'`, so author closure and moderator enforcement cannot be
confused and restoration remains possible.

Any existing post referenced by at least one report cycle is eligible, including closed or expired
posts. Hiding and restoring:

- do not change lifecycle status, expiry, text, author, NSFW state, or timestamps other than normal
  update bookkeeping;

- do not delete or rewrite swipes, interests, threads, memberships, messages, or reports;

- do not suspend TTL processing;

- do not open, close, resolve, or reopen any report cycle.

Restoration removes only the moderation-hidden state. A closed or expired post remains closed or
expired and does not return to discovery. New reports after restoration follow normal eligibility
rules and may create a fresh cycle.

### Hidden-post effects

On subsequent server requests, a hidden post:

- is excluded from Deck, Interested, and interested counts;

- cannot receive new swipes or start/reuse a direct-chat flow;

- cannot be reported again;

- cannot create a post group or add members to an existing post group;

- keeps existing swipes, interests, threads, members, and messages stored but unavailable for those
  new interactions;

- shows a localized removed-post placeholder instead of its excerpt in normal thread list/detail
  surfaces;

- appears in the author's My Posts with a localized “Removed by moderation” label.

Existing linked conversations are intentionally not frozen. Participants can continue sending and
reading messages, leaving/rejoining, closing/reopening threads, and removing group members under
the existing non-post-related rules. Message reporting remains available under existing message
rules.

The author retains access to existing chats from My Posts, but Close, NSFW editing, group creation,
and group-member addition controls are unavailable while the post is hidden. Group-member removal
and existing chat navigation remain available where the current UI supports them.

Server-side write guards and target locking enforce new-interaction denial; UI hiding alone is not
a security boundary. Normal screens have no new realtime behavior: already-loaded content changes
on its next refetch or navigation, while the server rejects invalid actions immediately.

The moderation inbox continues to include an open cycle for a hidden post and returns the original
post text plus a moderation-visibility flag to allowlisted moderators. Normal user RPCs expose only
the minimum derived state needed for owner/thread presentation, never the moderator actor or
private audit metadata.

### UI behavior

Hide, Restore, Dismiss, and Mark actioned each require a confirmation describing the effect. While
an action is pending, relevant controls are disabled to prevent duplicate submission.

There are no optimistic state changes:

- After hide/restore succeeds, the inbox refreshes from the server. The cycle remains open and its
  post shows the new moderation-visibility state.

- After resolution succeeds, the inbox refreshes and the closed cycle disappears from the open
  list.

- Action failures leave current server-backed data visible and show an inline, action-specific
  error.

- A denial caused by revoked moderator access switches to the existing Not Found experience and
  hides moderation data.

Restoration after a cycle has been resolved is intentionally Studio-only in this increment because
closed cycles remain absent from the inbox.

### Concurrency and report-cycle integrity

Post reporting, message reporting, cycle resolution, and post hide/restore use compatible
target-first, cycle-second locking where both are involved:

- Post operations lock the post before locating or changing its open report cycle.

- Message-cycle operations lock the reported message before locating or changing its cycle.

- Post hide/restore locks the post and validates its report-cycle linkage and current hidden state.

- New swipe/chat/report/group operations that must reject hidden posts lock or otherwise revalidate
  the post as part of the guarded transition, rather than relying only on an unlocked eligibility
  read.

After waiting for a lock, the operation re-reads final state. Therefore:

- A reporter that commits first belongs to the cycle that was open at that time; a resolver then
  sees the current reports.

- A resolver that commits first causes a later reporter to create a fresh cycle or reject an
  ineligible hidden target, never to insert into the just-closed cycle.

- A hide that commits first blocks subsequent new interactions; an interaction that committed first
  remains valid history.

Existing partial unique indexes remain as defense for non-cooperating writers.

Only real state transitions succeed. Hide-already-hidden, restore-already-visible, and
resolve-already-closed are stale/invalid actions, return clear errors, and create no audit record.

### Accountability

A small private append-only moderation-action log records each successful cycle resolution, post
hide, and post restore in the same transaction as the state change.

Each row contains the action type, actor reference, retained cycle/post IDs as applicable,
timestamp, resulting state, and resolution outcome where relevant. It contains no freeform note,
content snapshot, reporter details, or general user activity.

Target and cycle IDs survive deletion as retained identifiers without cascading foreign keys. If a
moderator account is deleted, the actor reference becomes null while the action row remains.
Existing content/report deletion behavior otherwise remains unchanged.

Audit insertion failure rolls back the state change. The audit table has RLS enabled, no client
policies or direct client privileges, and no timeline/read UI in this increment.

### Existing report data and migration

There are no production reports, and development report data may be discarded. The additive
migration may clear existing report rows/cycles before introducing strict resolution invariants; no
backfill, legacy `unknown` outcome, or compatibility branch is required.

Previously applied migrations are not edited. New cycles and all retained cycles after migration
obey one consistent open/closed resolution contract. Existing posts default to visible unless acted
upon.

## Key Design Decisions

| Decision                     | Choice                                                                         | Rationale                                                                                     |
| ---------------------------- | ------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------- |
| Increment scope              | Cycle resolution plus post hide/restore                                        | Completes triage and adds one useful enforcement action without expanding to all object types |
| Action placement             | Existing open-cycle details only                                               | Keeps UI investigation-led and avoids a general moderation browser                            |
| Studio access                | Same RPCs with transaction-local moderator claims                              | Preserves one authorization/audit/concurrency path                                            |
| Resolution outcomes          | Explicit `dismissed` or `actioned`                                             | Supports false-positive triage and externally completed enforcement                           |
| Action coupling              | Hide/restore and resolution are independent                                    | Moderators can review and undo visibility before closing a cycle                              |
| Post eligibility             | Any existing post referenced by at least one report cycle                      | Allows post-resolution restoration without arbitrary-target actions                           |
| Post state                   | Independent moderation-hidden flag, not lifecycle `closed`                     | Keeps author lifecycle separate and supports restoration                                      |
| Existing chats               | Continue normally while post is hidden                                         | Limits scope to post moderation; no thread freeze                                             |
| Group changes                | Block creation/additions; permit removals and existing membership/chat actions | Prevents new contact without trapping existing participants                                   |
| Hidden previews              | Removed placeholder in normal thread surfaces                                  | Stops distributing the reported post through linked chats                                     |
| Restoration after resolution | Same RPC through Studio; no closed-cycle UI                                    | Avoids expanding the inbox in this increment                                                  |
| Duplicate/stale actions      | Reject and do not audit                                                        | Surfaces concurrent moderator changes honestly                                                |
| Reporting race               | Target-first/cycle-second locking with post-lock revalidation                  | Prevents reports landing in a just-closed cycle                                               |
| Audit                        | Atomic append-only action rows; retained object IDs; actor nulled on deletion  | Minimal accountability without an activity timeline or content retention                      |
| Normal-screen updates        | Next refetch/navigation; server enforcement immediate                          | Avoids a new realtime surface                                                                 |
| Existing report data         | May be cleared during additive migration; no backfill                          | Production has none and clean invariants are preferable to legacy compatibility               |

## Integration Points

- **Moderation allowlist**: Reuse the existing private allowlist and server authorization pattern.
  Revocation affects the next action/read request.

- **Report cycles and reports**: Extend cycles with resolution metadata while preserving
  one-open-cycle-per-target and per-cycle reporter uniqueness. Update both post and message
  reporting paths for compatible locking; do not otherwise change report submission semantics.

- **Moderation read RPC/inbox**: Return current post moderation visibility with existing post
  targets. Keep closed cycles out of the inbox and original target content visible only through the
  moderator-authorized read path.

- **Post discovery/interactions**: Apply hidden-state filtering/guards to Deck, Interested/counts,
  swipes, direct-chat start, post reporting, and group creation/addition flows. Preserve stored
  swipes, interests, threads, messages, and counters.

- **Normal chat reads**: Replace linked-post excerpts with a localized removed placeholder while
  hidden. Do not change message visibility, message-send eligibility, message reporting, or thread
  close/leave rules.

- **My Posts**: Return only the owner-required moderation state, show the localized removed label,
  and disable the specified author controls while preserving existing chat access.

- **Client API/UI**: Extend the existing typed wrapper and moderation components with mutation
  calls, confirmations, pending/error handling, and server refresh. Moderation strings remain
  English-only; new normal-app owner/thread strings enter normal localization catalogs.

- **Studio runbook**: Document transaction-local identity setup and RPC invocation for resolve,
  hide/restore, and post-resolution restoration. Discourage direct table mutation.

- **Tests**: Extend pgTAP for authorization, transition validation, atomic audit, deletion
  behavior, locking/races, visibility, and interaction guards; Vitest for moderation UI state;
  Playwright for real moderator/non-moderator workflows and normal-user effects.

## Data & Schema

- **Post moderation state**: Nullable hidden timestamp/actor metadata on posts, defaulting to
  visible. Only the moderation RPC exposes whether the target is hidden to the moderation UI;
  normal surfaces receive minimal derived owner/thread state.

- **Cycle resolution**: Resolution outcome and resolver metadata added to report cycles.
  `closed_at` remains canonical. Migration establishes strict open/closed consistency after
  clearing the accepted empty/development report dataset.

- **Moderation action log**: Private append-only records for resolution/hide/restore with action
  type, nullable actor reference, retained cycle/post UUIDs, timestamp, resulting state, and
  outcome. No cascading target/cycle foreign keys; actor deletion nulls only the actor reference.

- **Indexes/constraints**: Add only indexes and checks needed for open-cycle resolution,
  hidden-state filtering, transition integrity, and audit lookup. Preserve existing partial unique
  indexes.

- **Privileges**: New/changed RPCs revoke public/anonymous execution and grant only authenticated
  callers, with internal allowlist checks on every call. Private tables receive no direct client
  privileges.

- **Backwards compatibility**: No report-data compatibility requirement for this increment.
  Existing post/thread/message rows and normal lifecycle semantics remain compatible. No applied
  migration is edited.

## Non-Functional Requirements

- **Performance**: Preserve bounded moderation pagination. New filters/locks target indexed primary
  keys or open-cycle indexes. No full-table client loads or new background jobs.

- **Security**: Every action checks current allowlist membership and derives actor server-side.
  Report-cycle linkage is revalidated on every post action. Direct client table writes remain
  denied; UI-only disabling is never relied upon.

- **Privacy**: Original content and private audit data remain moderator-only. Normal responses
  contain no moderator identity, audit metadata, exact coordinates, reporter identity, or new
  account data.

- **Integrity**: State transition and audit insertion are atomic. Compatible target/cycle locking
  and post-lock revalidation prevent the specified report and interaction races. Audit records only
  actual transitions.

- **Observability**: The moderation-action log and existing error logging are sufficient. No
  analytics or general activity/read tracking.

- **Accessibility**: Confirmations, pending states, inline errors, and visibility controls are
  keyboard operable with focus management and non-color-only state labels.

- **Backwards compatibility**: Existing reporting behavior remains compatible except for the
  intended race correction and hidden-post rejection. Existing chats continue while a linked post
  is hidden. Migration may clear report data but does not rewrite unrelated domain data.

## Error Handling

- **Unauthenticated/non-moderator/revoked**: RPC rejects with no state change or data. UI maps
  revoked access to Not Found; other users never see a mutation control.

- **Unknown/deleted target or cycle**: Reject as unavailable. No placeholder, restoration, or audit
  row is created.

- **Wrong target type**: Post hide/restore rejects message-only targets or IDs without a qualifying
  post report-cycle link.

- **Invalid outcome/transition**: Reject unknown resolution outcomes, closed-cycle resolution,
  hide-already-hidden, and restore-already-visible. UI shows the action error and refreshes current
  state where appropriate.

- **Concurrent moderator action**: Locking serializes transitions; the loser receives a
  stale/invalid transition error rather than a misleading second success or duplicate audit row.

- **Report/interaction race**: Lock ordering and post-lock revalidation determine whether the
  operation belongs before or after the moderation transition; no report is attached to a
  just-closed cycle and no new guarded interaction begins after hide.

- **Audit failure**: Entire mutation rolls back. UI reports failure rather than assuming success.

- **Network/client failure after commit**: No optimistic UI. Refresh/Retry reveals authoritative
  state; repeating an already-applied transition may return a stale-action error, which the UI
  handles by refreshing rather than claiming the original action failed.

- **Rollback**: Deploying older UI or revoking allowlist rows does not undo moderation state.
  Restore hidden posts through the RPC before revocation, or temporarily restore operator allowlist
  access. Audit rows and additive schema may remain.

## Phasing

- **Phase 1 — Cycle resolution**: Resolution metadata, audited resolve RPC for post and message
  cycles, target/cycle locking updates to both reporting paths, inbox buttons/confirmations/errors,
  Studio runbook, and tests. This is independently deployable.

- **Phase 2 — Post hide/restore**: Independent post moderation state, audited hide/restore RPC
  scoped to report-linked posts, discovery/interaction/group guards, thread/My Posts presentation,
  inbox buttons and visibility state, post-resolution Studio restoration, and tests.

- **Deferred**: Message moderation, thread freezing, account actions, email, closed-cycle UI,
  general object actions, freeform notes, audit timelines, realtime moderation updates, and all
  other original exclusions.

## Success Criteria

- [ ] A moderator can resolve any open post/message cycle as dismissed/actioned from its inbox
      detail; close time, resolver, outcome, and one atomic audit row are recorded, and the
      refreshed inbox no longer lists it.

- [ ] A non-moderator or revoked moderator cannot execute any mutation RPC, and unauthenticated
      Studio calls without moderator claims fail. Documented Studio calls use the same audited RPC
      path.

- [ ] Concurrent report submission/resolution tests prove no report is inserted into a just-closed
      cycle; later eligible reports create a fresh cycle without violating one-open-cycle
      uniqueness.

- [ ] A moderator can hide and restore any existing report-linked post, including closed/expired
      posts and through Studio after cycle resolution. Unlinked posts and wrong target types are
      rejected.

- [ ] Hidden posts disappear from Deck/Interested/counts and reject new swipes, direct chats,
      reports, group creation, and member additions on the server; stored history remains intact
      and existing conversations/member removals continue.

- [ ] Hidden posts show localized removed placeholders in normal thread surfaces and “Removed by
      moderation” in My Posts, with specified author controls disabled. Restoration removes only
      the hidden state and does not alter lifecycle/expiry/cycles.

- [ ] Inbox post details expose current hidden state and original content to moderators.
      Hide/restore never auto-resolves; resolution never changes visibility.

- [ ] Duplicate/stale actions are rejected without audit rows; every actual state transition and
      its audit insert commit or roll back together. Audit rows survive target/cycle deletion with
      retained IDs and null actor after moderator deletion.

- [ ] Confirmations, pending controls, inline failures, refresh-after-success, and revoked-access
      behavior work without optimistic updates. Normal screens update on next refetch/navigation.

- [ ] Existing report data is handled by the accepted clean migration with no fabricated legacy
      outcomes; no previously applied migration is edited and unrelated normal behavior is
      unchanged.

- [ ] `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build`
      pass.

## Open Questions

None.
