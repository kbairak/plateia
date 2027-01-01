# Design: User Blocking

## Problem Statement

Users need a way to stop unwanted contact and hide each other's content without destroying history
or requiring moderation. Blocking is the first safety primitive being designed from scratch;
reports, moderation, and a redesigned leave/rejoin flow are separate follow-up designs. Active
blocks must be enforced consistently across posts, shortlists, chats, realtime updates, unread
state, push notifications, and group membership changes.

## Goals

- Let a signed-in user block another user from direct chats, originator-controlled group chats, or
  the handle-filtered Chats screen.

- Store blocks softly and history-preservingly: start and end timestamps, no deletion of swipes,
  thread participations, messages, or posts.

- Hide posts and shortlisted posts mutually between blocked users.

- Freeze direct messaging between blocked users and enforce the originator-only rule for group
  chats, both in the UI and at the database layer.

- Render blocked relationships clearly in chats without removing existing conversation history.

- Let users view and unblock the active blocks they created from Settings, with confirmation.

- Avoid exposing reverse blocks: users only manage blocks they performed.

## Out of Scope

- Reporting users or posts, moderation console, report cycles, auto-hide, or account suspension.

- Redesigned leave/rejoin chat behavior, ownership transfer, or owner leaving groups.

- Deleting or hiding swipe rows, thread participations, messages, or posts.

- Retracting or editing existing messages or post content.

- Blocking by typing a handle manually; block entry points are contextual only.

- Notifying the blocked target by push, email, or in-app notification beyond the specified chat UI
  restrictions.

- Block appeals, rate limits, bulk block/unblock, block import/export, or admin tools.

- Changing behavior of non-originator group chats.

## Proposed Solution

### Block model

A block is a directed soft record with `performer_id`, `target_id`, `started_at`, and nullable
`ended_at`. At most one active row (`ended_at IS NULL`) exists per performer/target pair;
re-blocking after unblocking creates a new row and preserves the ended history. Blocking and
unblocking are idempotent authenticated operations. Self-blocking is rejected.

Blocks are independent per direction. If A blocks B and B later blocks A, both active rows exist.
Each user's Blocked screen shows only rows where they are the performer. Unblocking one's own row
never removes the reverse row; if the reverse row remains active, effects stay in place without
revealing the reverse block.

### Effects on posts and discovery

If an active block exists in either direction between viewer and post author:

- Posts from the other user are excluded from the deck and interested/shortlist results, and from
  shortlist count badges.

- Any previously shortlisted post disappears from the viewer's shortlist while the block is active.

- New chat/group actions targeting that post are rejected server-side.

- Direct interaction RPCs reject the hidden post like any unavailable post so a blocked user cannot
  bypass visibility filters.

Swipes are never deleted. After unblocking, a previously shortlisted post can reappear in the
interested list if it was still shortlisted; skipped swipes remain skipped. Interested counts are
not rewritten by blocking.

### Effects on chats

**Direct threads.** If any active block exists in either direction between the two participants,
the direct thread becomes read-only for both: neither side can insert new messages. Existing
history remains visible. The blocker sees the other handle as `@handle (blocked)` and a disabled
composer. A target with no outgoing block sees the blocker's handle normally, with disabled
composer placeholder `@A has blocked you`. When both directions are active, both sides see
`@other (blocked)` with a disabled composer; the own outgoing block label takes precedence. If the
thread's post belongs to a blocked author relative to the viewer, its excerpt/link is replaced with
"Post unavailable".

**Group threads with blocker as post originator.** If A (post originator) actively blocks B (group
participant):

- B cannot insert new messages into that group.

- B sees only messages created at or before the active block's `started_at`, with a disabled
  composer placeholder `@A has blocked you`. Messages after the block start are hidden from B,
  including messages from other participants, and not leaked through chat-list previews, unread
  badges, push notifications, or realtime delivery.

- A and all other participants see B's handle as `@b (blocked)` and retain existing message
  history. A and other members can continue sending; B's membership remains.

- The post excerpt/link is hidden from B as "Post unavailable".

**Other group threads.** If the active block was performed by a non-originator, or by someone other
than the group's originator, send rights and message visibility in that group are unchanged. The
only cross-cutting effect is that post excerpts belonging to a blocked author are hidden from the
viewer. For example, if A blocks B and B originated a group containing A, the group remains
interactive; only A's view of B's post reference is hidden.

**Thread retention.** No thread or participant row is deleted by blocking. Existing chats remain in
the chat list and can be opened. Chat-list `last_body`, `last_at`, unread state, unread counts,
push triggers, and realtime message delivery must respect the target's frozen visibility window for
an originator-blocked group, and must never expose hidden messages.

### Display scenarios

Let A be the blocker and B the target unless noted. "Third parties" means participants not in the
block pair.

| Scenario                                                       | A's view                                                               | B's view                                                                                  | Third parties                                 | Enforcement / side effects                                                                |
| -------------------------------------------------------------- | ---------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- | --------------------------------------------- | ----------------------------------------------------------------------------------------- |
| A actively blocks B; discovery surfaces                        | B's posts absent from deck, shortlist, shortlist count                 | A's posts absent from deck, shortlist, shortlist count                                    | Unaffected                                    | Active-block check on deck/interested/count; swipes and posts retained                    |
| A blocks B; B had shortlisted A's post (or A had B's)          | Post disappears from A's shortlist; row remains in DB                  | Post disappears from B's shortlist; row remains in DB                                     | N/A                                           | Filtered read; swipe row not deleted; may reappear after unblock                          |
| A blocks B; new direct chat or group add on affected post      | RPC rejected as post unavailable                                       | RPC rejected as post unavailable                                                          | N/A                                           | Post hidden; server guard on start_chat/group add prevents bypass                         |
| A blocks B; existing direct thread                             | `@b (blocked)`, history visible, composer disabled                     | History visible, handle normal, composer disabled with `@A has blocked you`               | N/A                                           | Both directions blocked at DB/RLS; no new messages or push                                |
| B blocks A too; existing direct thread                         | `@b (blocked)`, history visible, composer disabled                     | `@a (blocked)`, history visible, composer disabled                                        | N/A                                           | Independent rows; unblocking one leaves other active; own outgoing label takes precedence |
| A blocks B; group with A as post originator, B participant     | `@b (blocked)`; all history visible; A can send                        | Only messages `<= started_at`; composer disabled `@A has blocked you`; no new unread/push | `@b (blocked)`; all history visible; can send | B's inserts rejected; B's read/list/realtime filtered; memberships retained               |
| A blocks B; group with A as originator, B not yet member       | Candidate list omits B; adding B rejected                              | Cannot see A's post or join through normal paths                                          | B excluded from candidates                    | Originator/candidate active block either direction blocks add; existing members stay      |
| A blocks B; group with B as originator, A participant          | Group interactive; B handle normal; post excerpt hidden from A         | Group interactive; own post visible; A handle normal                                      | Unaffected                                    | Originator did not perform block, so group rights unchanged                               |
| B blocks A; group with A as originator, B participant          | Group interactive; B handle normal                                     | Group interactive; can send; A handle normal                                              | Unaffected                                    | Non-originator block does not alter group behavior                                        |
| A blocks B; group with C as originator, both A and B members   | Group interactive; B handle normal; C's post visible                   | Group interactive; A handle normal; C's post visible                                      | C unaffected                                  | Only group originator's own outgoing block restricts a group                              |
| A blocks B; A opens handle-filtered Chats for B                | CTA shows Unblock (own active block)                                   | N/A                                                                                       | N/A                                           | CTA reflects only viewer's outgoing block; confirmation on block/unblock                  |
| A blocks B; B opens handle-filtered Chats for A                | N/A                                                                    | CTA shows Block (reverse block not disclosed); shared history still listed                | N/A                                           | Reverse blocks hidden; tapping Block creates B→A while A→B remains active                 |
| A blocks B; Settings → Blocked for A                           | Lists B with started time; Unblock available                           | N/A                                                                                       | N/A                                           | Only own active outgoing blocks listed; unblock confirmed; ended row retained             |
| A blocks B; Settings → Blocked for B                           | N/A                                                                    | Does not list A from A's block; lists A only if B also has outgoing block                 | N/A                                           | Privacy: reverse block never shown as a block you can manage                              |
| A unblocks B; B has no block on A                              | Posts visible again; direct composer enabled; groups restore per rules | Same                                                                                      | Unaffected                                    | A→B row gets `ended_at`; hidden messages become visible on refresh; swipes retained       |
| A unblocks B; B still has B→A active                           | B's screen no longer shows A; filtered CTA returns to Block            | B's own list still shows A; pair remains blocked by direct/posts rules                    | N/A                                           | Reverse row remains; effects persist until B unblocks; A cannot see reverse block         |
| A re-blocks B after unblocking                                 | New active row with new `started_at`                                   | New incoming block; group freeze window begins at new `started_at`                        | Affected groups reapply rules                 | New row created; old ended row preserved; at most one active row per pair                 |
| Blocked user attempts direct message insert or hidden read RPC | N/A                                                                    | Request rejected by DB policy/RPC                                                         | N/A                                           | RLS and SECURITY DEFINER guards enforce regardless of client/API                          |
| Either user deletes account                                    | Active/history rows for that auth user removed by FK cascade           | Same                                                                                      | Unaffected                                    | Existing account deletion cascade applies                                                 |

### Block entry points and controls

- **Direct chat:** either participant can block the other from the thread, with confirmation
  explaining that posts and direct messaging will be hidden/disabled.

- **Group chat:** only the post originator can block a participant from group management, with
  confirmation.

- **Handle-filtered Chats screen:** when filtered by a user handle, add a second CTA next to the
  existing clear-filter CTA. It shows **Block** when the viewer has no active outgoing block and
  **Unblock** when the viewer does. Both actions require confirmation. The CTA is hidden when the
  filter targets the viewer. Blocking here is global; group effects still follow the
  originator-only rule.

- **Settings → Blocked screen:** new Settings button opens a screen listing the viewer's active
  outgoing blocks (handle, started time) with an Unblock action. Unblock requires confirmation and
  removes only the viewer's outgoing block. No block-by-handle input exists on this screen.

### Blocking and group membership changes

Existing group memberships are never removed by blocking. If an active block exists either
direction between a post originator and a candidate user:

- The candidate is omitted from add-to-group candidate lists and cannot be newly added.

- Adding/syncing group members rejects the blocked pair.

- Existing blocked members remain in the group and must not be silently dropped by candidate
  filtering or group-save flows.

- A direct thread's add-to-group affordance is unavailable when the pair is blocked.

Blocks performed by non-originators do not restrict third-party groups, consistent with the
originator-only group rule.

## Key Design Decisions

| Decision                        | Choice                                                                                                                                                 | Rationale                                                                         |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------- |
| Block storage                   | Directed soft rows with `started_at`/`ended_at`, one active per pair                                                                                   | Preserves history and supports unblock/re-block                                   |
| Reverse blocks                  | Independent rows per direction, invisible reverse status                                                                                               | Each user controls only own blocks; no unilateral undo of another user's block    |
| Post visibility                 | Mutual hide + shortlist hide, swipes retained                                                                                                          | Avoids contact through discovery without destructive data changes                 |
| Direct chat enforcement         | Read-only for both when any active block exists                                                                                                        | Symmetric contact cutoff; history retained                                        |
| Group chat enforcement          | Only post originator's outgoing block mutes target                                                                                                     | Matches originator ownership of post groups; non-originator groups unaffected     |
| Blocked display                 | Blocker sees `(blocked)` handle; target sees disabled composer and incoming placeholder; target in originator group sees only `<= started_at` messages | Clear safety state without deleting history; no leak of post-block group activity |
| Existing thread post references | Hidden as "Post unavailable" when post author blocked                                                                                                  | Enforces "won't see your posts" even in old chats                                 |
| Chat list/unread/push/realtime  | Respect target's frozen eligibility window                                                                                                             | Prevents side-channel leaks of hidden messages                                    |
| Entry points                    | Direct chat, originator group management, handle-filtered Chats CTA                                                                                    | Contextual blocking only; no handle enumeration                                   |
| Settings screen                 | Lists own active outgoing blocks, confirmed unblock                                                                                                    | Gives users control over their own blocks without exposing reverse blocks         |
| Confirmations                   | Required for both block and unblock                                                                                                                    | Block has broad effects; both flows stay deliberate                               |
| Group adds                      | Reject originator/candidate blocked pairs; existing members stay                                                                                       | Honors either party's intent without removing memberships                         |
| Enforcement                     | SECURITY DEFINER RPCs + RLS for messages + indexed active-block checks                                                                                 | Client cannot bypass; realtime/direct table access protected                      |
| Notifications                   | No target push/email; no push/realtime leak of hidden messages                                                                                         | Quiet blocking; only specified UI reveals restrictions                            |

## Integration Points

- **Database schema and functions:** add block storage and block/unblock/blocked-list RPCs
  following existing authenticated SECURITY DEFINER patterns with pinned search paths and
  least-privilege grants. Update deck, interested list/count, swipe/start-chat guards, thread
  detail/list, message read/insert policies, realtime delivery, unread counts, push trigger, group
  candidate/add/sync guards, and account deletion cascade.

- **App API/types:** block/unblock/list RPC wrappers; thread summary/detail fields indicating
  blocked handle labels, frozen window, disabled composer reason, and post-reference visibility.

- **App screens:** Settings button + Blocked screen; Chats handle-filter CTA + confirmation; direct
  chat block action; group management block-member action; ChatThread handle labels/placeholders,
  disabled composer, filtered messages; chat list preview/unread behavior; post cards/shortlist
  filtering already driven by RPC results.

- **Preserved contracts:** existing privacy invariants (coordinates never exposed), anonymous
  poster behavior, existing thread history, swipe rows, group participations, keyset pagination
  behavior for unaffected users, and non-blocked group member behavior.

## Data & Schema

- Add `blocks` table with `performer_id`, `target_id`, `started_at`, `ended_at` (nullable), foreign
  keys to auth users with account-deletion cascade, and self-check.

- Enforce at most one active row per `(performer_id, target_id)` with a partial unique index where
  `ended_at IS NULL`; support re-blocking by inserting a new row.

- Index active lookups by performer and target to keep discovery/chat/RLS checks efficient.

- RLS/table privileges keep blocks server-managed through RPCs; clients never read arbitrary block
  rows directly.

- Use either-direction active checks for post visibility and direct threads; use
  originator-directed checks for group send/read restrictions.

- No destructive migration, backfill, or stored-data rewrite. Existing users start with no blocks;
  existing posts, swipes, threads, participants, and messages are untouched.

## Non-Functional Requirements

- **Performance:** active-block checks are indexed and set-based inside existing paginated RPCs; no
  per-row N+1 client filtering; deck/shortlist/chat pagination and cursors remain valid.

- **Security:** block/unblock/list authorization is server-side; message insert/select RLS and
  realtime respect blocks; hidden posts use generic unavailable errors; clients cannot manipulate
  or enumerate reverse blocks; no coordinates or private data added to payloads.

- **Observability:** soft block rows with timestamps are the accountability record; no new
  analytics required.

- **Backwards compatibility:** additive migration; behavior unchanged for users with no active
  blocks; old rows remain readable after block/unblock; unblock restores prior visibility without
  resurrecting removed data.

- **Localization/accessibility:** new UI strings in all supported locales; dialogs/CTAs keyboard
  operable with clear labels.

## Error Handling

- Block/unblock are transactional server operations; idempotent retries succeed without duplicate
  active rows; self-block and invalid actors are rejected.

- UI requires confirmation for block/unblock; failed calls leave UI state unchanged and show an
  error. Successful calls refresh affected thread, chat list, blocked screen, and post surfaces.

- If a hidden message arrives or a target tries to send after block activation, DB/RLS rejects or
  filters it; UI shows generic send failure and refreshes to the disabled composer rather than
  displaying hidden content.

- Concurrent block/unblock requests rely on the partial unique index and transactional state
  checks; first active state wins without corrupting history.

- Unblocking a row already ended is a no-op success; reverse active blocks continue to enforce.

- Rollback: end all active blocks and revert app reads; additive schema remains harmless. No data
  deletion is needed to disable behavior.

## Phasing

- **MVP:** full block table/RPC/RLS enforcement, all discovery/chat/group/list/realtime/push rules,
  display scenarios, entry points, confirmations, Settings Blocked screen, localization, DB tests,
  and app tests/e2e coverage.

- **Deferred:** reports, moderation console/removal, redesigned leave/rejoin chats, owner transfer,
  notifications to target, admin/rate-limit tooling.

## Success Criteria

- [ ] Blocking creates one active directed row; unblock ends it; re-block creates a new row;
      reverse blocks are independent and invisible as reverse status.

- [ ] Active block hides both users' posts from deck, interested list, count badge, and
      post-targeted RPCs, while preserving swipe rows.

- [ ] Direct threads freeze for both sides; UI shows handle `(blocked)` / incoming placeholder and
      disabled composer; DB rejects bypass inserts.

- [ ] Originator-blocked groups mute the target, freeze target's message view at `started_at`, hide
      new preview/unread/push/realtime updates from target, and leave third parties unaffected.

- [ ] Non-originator group chats keep send behavior unchanged; blocked post references are hidden
      in existing thread headers/lists as "Post unavailable".

- [ ] Entry points work with confirmations: direct chat, originator group management,
      handle-filtered Chats CTA, and Settings Blocked screen.

- [ ] Group adds reject originator/candidate blocked pairs while preserving existing memberships.

- [ ] Unblock restores visibility/chat ability according to remaining reverse blocks, with no data
      deletion.

- [ ] DB/RLS tests and app/e2e tests cover post hiding, direct/group chat rules, blocked labels,
      frozen history, unread/push/realtime suppression, entry points, confirmations, and blocked
      screen.

## Open Questions

None.
