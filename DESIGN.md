# Design: Leaving and Closing Chats

## Problem Statement

Group chats currently let non-originators leave by marking their membership inactive, but the
leaver loses all access to the conversation and cannot return. Originators cannot close or reopen a
group, and direct chats have no way to pause messaging. At the same time, messaging must keep
respecting existing safeguards: soft state, retained history, blocks, privacy, and server-side
enforcement.

This design adds:

- Group: non-originators can leave and self-rejoin; originators can close/reopen the group chat and
  cannot re-add someone who voluntarily left.

- Direct: each member can close and reopen their side of the chat; any open close flag makes the
  direct chat read-only, and if both have closed, both must reopen.

## Goals

- A non-originator can leave a group chat while preserving a frozen read-only view of history up to
  the leave point.

- A voluntary group leaver can self-rejoin, restoring active membership and full history, unless
  blocked by an active block with the originator or no longer eligible.

- An originator cannot add back a voluntary leaver through member management or one-tap group add.

- A group originator can close and reopen the group as an explicit message gate.

- Each direct-chat member can set and clear their own close flag; any open flag makes the direct
  chat read-only.

- Leaving and closing never delete messages, memberships, or history, and compose cleanly with
  blocking and post lifecycle.

- All restrictions are enforced server-side in RPCs/RLS, with no unread, push, or realtime leaks of
  hidden messages.

## Out of Scope

- Leaving direct chats; direct chats only close/reopen.

- Originator leaving their own post group, ownership transfer, or group deletion/archival.

- Rejoining after originator removal without being re-added by the originator.

- Deleting or editing messages, memberships, threads, or chat history.

- System messages in history, notifications to other members, or a leave/close audit UI.

- Auto-closing chats when a post closes/expires, or tying rejoin to post status.

- Reports, moderation, block behavior changes, account deletion changes, or export.

- Unread/push behavior for brand-new message types beyond suppressing hidden messages.

## Proposed Solution

### Group chat membership states

Group participation has three effective states:

- **Active:** can send (unless chat closed/blocked), read live history, receive
  unread/push/realtime.

- **Left (voluntary):** the participant row is retained with a departure timestamp/reason. The
  leaver sees a frozen read-only view of history up to the leave point and no messages after it.
  The group remains in their Chats list marked as left, with a Rejoin action in the thread. No
  unread, push, or realtime updates are delivered for hidden post-leave activity. Historical
  messages keep their sender identity; they do not become anonymous.

- **Removed (originator action):** preserves current behavior. The member loses access and the
  group disappears from their Chats list. The originator may add them back later unless a block
  prevents it. Removed members cannot self-rejoin.

An originator cannot remove themselves from their own post group.

### Leaving and rejoining a group

- Only active non-originator members can voluntarily leave. Leave transitions active -> left,
  retains all history, and requires confirmation.

- Voluntary leave does not alter other active members' access, history, or chat list ordering.

- A voluntary leaver sees history up to their leave point, frozen there. Later membership or
  message changes are hidden until they rejoin.

- A left member can self-rejoin from the frozen thread. Rejoin restores active membership and full
  history, including messages sent while they were away.

- Self-rejoin is rejected while any active block exists in either direction between the leaver and
  the post originator; it succeeds after the block ends. Existing block rules for active members
  remain unchanged.

- Self-rejoin is allowed while the group is closed or the underlying post is closed/expired; the
  rejoined member sees the group's current read-only/closed state.

- Originators cannot add or revive a voluntary leaver through member management or one-tap
  add-to-group. Those users are omitted from add candidates and rejected by add/sync operations;
  only the leaver's own Rejoin action can reactivate them.

- Originator removal remains distinct from voluntary leave: removed users are inactive with no
  frozen access, and originators can re-add them (subject to active block checks).

### Group chat close/open

- The post originator controls one shared group close state.

- **Closed:** no active participant — including the originator — can send new messages. History
  remains readable and the thread remains in Chats. Existing unread state remains viewable but no
  new messages/unread/push/realtime are generated.

- Closing and reopening is a simple reversible message gate; it does not change membership,
  history, participants, or block states.

- Members can still leave, rejoin, and be managed by the originator while the group is closed;
  rejoined members enter the current closed/read-only state.

- Only the originator can close or reopen a group. Close requires confirmation; reopen applies
  immediately.

- Post closure/expiry does not automatically close or reopen an existing group chat.

### Direct chat close/open

- Each direct participant has their own close flag.

- A direct chat is read-only whenever **either** member's close flag is set. No new messages from
  either side are accepted while any flag is open.

- Each member can set their own flag (even if the other member already closed) and can clear only
  their own flag.

- If only one member has closed, only that member's reopen restores messaging. If both have closed,
  both must reopen before messaging works again.

- Close requires confirmation; reopen applies immediately.

- Closed direct chats remain listed with full history readable. Closing does not remove the thread
  or alter blocks; closing/reopening never bypasses an active block.

- Direct chats cannot be left; close/reopen is the only participation control.

### Composition with blocks and post lifecycle

- Blocking rules remain authoritative: direct blocked pairs stay read-only, originator-blocked
  group targets stay muted/frozen, and non-originator group blocks remain group-neutral.

- Reopen never bypasses an active block. Rejoin while blocked is rejected as above.

- Post close/expiry continues to affect new posts/new group additions as today, but does not change
  chat open/closed or left/rejoin state.

- Soft state preserves existing privacy invariants: no coordinates, handles, or member details are
  exposed beyond current safe payloads; frozen views respect block and post-reference hiding.

### Scenario summary

| Action / state                                    | Effect on actor                                                     | Effect on others                                                        | History / list                                                |
| ------------------------------------------------- | ------------------------------------------------------------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------- |
| Non-originator leaves active group                | Active -> left; frozen history; Rejoin CTA; no push/unread/realtime | Unchanged; active member list excludes leaver; left membership retained | Leaver keeps frozen thread in Chats; others continue normally |
| Left member rejoins                               | Active again; full history; subject to closed/block checks          | Membership returns; others see active participant                       | Rejoin rejected if active block with originator               |
| Originator adds a left member                     | Rejected                                                            | None                                                                    | Only self-rejoin works                                        |
| Originator removes member                         | Removed state; loses access; thread hidden                          | Active member list excludes member                                      | Originator can re-add unless blocked                          |
| Originator closes group                           | All active participants read-only                                   | Same; no new messages from anyone                                       | History/list preserved; reopen restores                       |
| Originator reopens group                          | Sends restored subject to blocks                                    | Same                                                                    | Closed state cleared                                          |
| Direct member closes                              | Own flag set; whole thread read-only                                | Other member read-only; sees closed state                               | History/list preserved                                        |
| Direct member reopens                             | Own flag cleared; messaging resumes only if other flag clear        | Other member sees remaining state                                       | Both closed require both reopen                               |
| Direct member already closed closes/reopens again | Idempotent no change                                                | Unchanged                                                               | No duplicate effects                                          |

### UI and controls

- Active group: originator sees **Close chat**; non-owner sees **Leave group**.

- Closed group: originator sees **Reopen chat**; non-owner still sees **Leave group**; composer is
  disabled with closed-state copy.

- Left group: frozen history, **Rejoin** action, no composer; row is marked as left in Chats.

- Direct: each member sees **Close chat** when their own flag is unset and **Reopen chat** when it
  is set. Disabled composer reflects `You closed this chat`, `Chat closed`, or both-closed copy.

- Leave and close require confirmation explaining effects; rejoin and reopen are immediate.

- Historical sender handles remain visible in frozen/active history even if the sender left or was
  removed, so history does not degrade into anonymous messages.

## Key Design Decisions

| Decision                 | Choice                                                                                               | Rationale                                                   |
| ------------------------ | ---------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| Group departure states   | Active / left (voluntary) / removed (originator)                                                     | Keeps owner removal control separate from self-rejoin       |
| Voluntary leaver history | Frozen read-only, retained in Chats; Rejoin CTA                                                      | Matches original leave expectations and uses soft row       |
| Rejoin history           | Restores full history including away messages                                                        | One thread identity; no hidden message copies               |
| Owner add-back           | Voluntary leavers cannot be added; self-rejoin only                                                  | Respects user's choice to leave                             |
| Owner removal            | Separate state; current no-access behavior; owner can re-add unless blocked                          | Preserves group management moderation                       |
| Block + rejoin           | Reject rejoin while block active either direction                                                    | Rejoin is membership reactivation; mirrors group-add guards |
| Group close              | Originator shared message gate; membership unchanged                                                 | Simple reversible no-message state; no trapping users       |
| Direct close             | Per-member flags, any open flag read-only, each clears own only                                      | Matches "both closed require both reopen"                   |
| Post lifecycle           | Independent of chat close/rejoin                                                                     | Existing chats survive post close/expiry; explicit control  |
| Confirmations            | Leave/close confirm; rejoin/reopen immediate                                                         | Broad effects need deliberate action; undo is low-risk      |
| History identity         | Preserve sender handles for departed members                                                         | "See history" must not become anonymous text                |
| Storage                  | Soft states/timestamps on existing soft participant rows + thread/direct closure states; no deletion | Additive, reversible, preserves existing data               |

## Integration Points

- **Database:** extend participant membership state to distinguish voluntary leave from originator
  removal; add group close state on threads and direct per-member close flags; update RLS and
  security-definer RPCs for leave, rejoin, close, reopen, member management, reads/lists, unread
  counts, push delivery, and realtime visibility.

- **Chat surfaces:** ChatThread shows active/closed/left states, controls, confirmations, frozen
  messages/historical sender handles, and disabled composer states. Chats list shows left thread
  markers and frozen previews, excludes removed threads, and reflects closed/read-only state
  without leaking hidden messages.

- **Group management:** voluntary-left members are excluded from add candidates and add/sync
  operations; removed members remain re-addable unless blocked. Existing owner removal flow
  preserved.

- **Preserved contracts:** existing active threads default open; existing messages/thread
  identities stay; existing blocks, post privacy, group limits, keyset pagination, and check
  semantics remain intact for unaffected users.

## Data & Schema

- Extend participant membership with departure metadata (timestamp and reason/state) so voluntary
  leave versus originator removal is unambiguous.

- Store the group closure state on the thread (controlled by originator); store per-member direct
  closure flags on participant rows (only meaningful for direct threads).

- Rejoin reactivates the existing participant row rather than creating a duplicate; history is
  retained continuously.

- Legacy soft-deleted rows created by the current soft-delete foundation have no reason/closure
  metadata; treat them as originator-removed/inactive so they do not retroactively appear as
  frozen-history leavers.

- Migrations are additive; no messages, participants, threads, or posts are deleted or rewritten.
  Existing active threads start open, with no direct close flags set.

## Non-Functional Requirements

- **Performance:** active/left/closed checks are indexed and set-based in existing RPCs; frozen
  cutoff checks avoid N+1 and preserve pagination cursors.

- **Security:** membership and close transitions are server-side RPCs with authorization checks;
  RLS rejects sends and hides post-leave/post-removal messages; frozen views/rejoin never bypass
  blocks or expose coordinates/reporter-style private data.

- **Observability:** soft state timestamps and departure reason are the accountability record; no
  new analytics or logging required.

- **Backwards compatibility:** additive migration; active users see no change; legacy inactive rows
  remain inactive; reopened chats restore behavior subject to existing blocks.

- **Localization/accessibility:** all new controls/status copy localized; confirmation sheets and
  read-only states keyboard-operable and not color-only.

## Error Handling

- Mutations are atomic and validate current state server-side; repeated idempotent actions are safe
  no-ops or unchanged state.

- Unauthorized actions are rejected: owner leave, non-owner group close/reopen, removed member
  self-rejoin, blocked rejoin, unauthenticated calls, unknown/removed threads.

- Failed actions leave persisted state unchanged and show an error; no optimistic UI. Successful
  actions refresh the thread/list/badges.

- Send races with closing/leaving are rejected by RLS/RPC and refresh to disabled composer;
  reopen/rejoin refreshes full visible history.

- Rejoin while blocked returns an error without revealing block direction; user must resolve block
  then retry.

- Rollback: additive schema and states; closing all chats or reverting read checks is safe; no
  destructive data cleanup required.

## Phasing

- **MVP:** soft membership state split (active/left/removed), frozen group leaver history and
  self-rejoin, block-gated rejoin, owner cannot add voluntary leavers, group originator
  close/reopen, direct per-member close flags, state-aware UI/confirmations, RLS/unread/push/list
  enforcement, localization, DB/app tests.

- **Deferred:** system messages, leave/close notifications, originator leave/transfer, direct
  leave, archived/hidden left threads, analytics, and moderation/report integration.

## Success Criteria

- [ ] Non-originator leaving a group sets voluntary-left state, freezes their visible history in
      Chats, removes live membership, and exposes Rejoin without affecting other members.

- [ ] Voluntary leaver can self-rejoin and regain active membership plus full history, unless an
      active block exists either direction with the originator.

- [ ] Originator cannot add/re-add a voluntary leaver via candidate lists, sync, or one-tap add;
      removed members remain distinct and re-addable unless blocked.

- [ ] Originator can close/reopen group, blocking all active sends while closed including their
      own, without changing membership/history/list; post close/expiry does not alter closure.

- [ ] Direct members have independent close flags; any set flag makes the chat read-only; each only
      clears their own; both closed requires both reopen; blocks remain authoritative.

- [ ] Historical sender handles remain visible for departed members; hidden post-leave/removed
      messages do not appear in reads, previews, unread, push, or realtime.

- [ ] Confirmations apply to leave/close; rejoin/reopen apply immediately; all new copy localized.

- [ ] Legacy soft-deleted rows remain inactive as originator-removed; existing active flows and
      block behavior pass; DB/RLS tests and app/e2e tests cover all states.

## Open Questions

None.
