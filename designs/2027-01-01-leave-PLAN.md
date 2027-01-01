# Plan: Leaving and Closing Chats

## Assumptions

- **Builds on current working tree:** `app/supabase/migrations/0007_soft_thread_participants.sql`
  is already present/applied locally and adds `thread_participants.left_at`. Do not re-add
  `left_at`; add new state in the next migration.

- **Exact state columns:** add `threads.closed_at timestamptz` for group close state;
  `thread_participants.closed_at timestamptz` for direct per-member close flags;
  `thread_participants.left_reason text` with values `'left'` (voluntary) and `'removed'`
  (originator removal). Legacy `left_at IS NOT NULL` rows are backfilled to `'removed'`. Enforce
  consistency: active rows have both `left_at`/`left_reason` NULL; inactive rows have both
  non-null.

- **RPC names/errors:** `rejoin_group(p_thread_id uuid)`, `close_thread(p_thread_id uuid)`,
  `reopen_thread(p_thread_id uuid)`; existing `leave_group(p_thread_id uuid)` is extended.
  - Owner leave: existing `owner_cannot_leave` (`22023`).

  - Non-owner group close/reopen, removed/non-participant self-rejoin, removed reads: `forbidden`
    (`42501`).

  - Voluntary-left owner add/re-add: `member_left` (`22023`).

  - Blocked self-rejoin: `rejoin_blocked` (`P0001`), generic; never reveal block direction.

  - Unknown thread: existing `thread_not_found` (`P0002`).

- **Idempotency:** leave on already voluntary-left is a no-op success; rejoin on active is a no-op
  success; close/reopen on already-target state is a no-op success. Removed users can never
  self-rejoin/leave-return; owner leave always rejected.

- **Left-view member snapshot:** for a `my_status = 'left'` viewer, `get_thread` returns `members`
  and `member_count` as members active at the viewer's `left_at` cutoff using
  `joined_at <= viewer_left_at AND (left_at IS NULL OR left_at > viewer_left_at)`. Active viewers
  continue to see active members only.

- **Historical sender handles:** `get_thread` adds `participant_handles jsonb` mapping every
  participant row (active/left/removed) user id to profile handle, so ChatThread can render
  historical senders by handle instead of anonymous.

- **Left-thread list inclusion:** voluntary-left group threads remain in `get_my_threads` even if
  they have no visible messages; removed threads remain excluded. `p_user_id` chat filtering
  matches any participant row for history continuity.

- **`mark_thread_read`:** active member updates read mark; voluntary-left returns no-op success;
  removed/non-member forbidden.

- **Read/write split:** `_is_thread_member` stays active-only for send/membership/mutation checks.
  Reads use `_can_read_thread` / `_is_message_visible_to` with voluntary-left frozen cutoff. Active
  block freeze remains applied to visible history.

- **API append-only fields:** append fields to existing RPC return shapes; existing clients/tests
  may need updating only for expected new behavior.

- **UI priority:** left state hides/replaces composer with Rejoin. Otherwise composer disabled for
  `composer_blocked || chat_closed`; existing block placeholder copy takes precedence over
  closed-state copy when both apply.

## Codebase Context

- Working tree has uncommitted `0007_soft_thread_participants.sql` + tests. It adds `left_at`,
  filters all active queries/RLS, and makes `leave_group`/`sync_post_group_members` soft-delete;
  this plan extends those semantics so **voluntary left** rows are readable/frozen and **removed**
  rows stay inactive.

- Latest definitions to modify are in `0007_soft_thread_participants.sql` and `0006_blocks.sql`:
  `_is_thread_member`, `_is_message_visible_to`, `_can_send_message`, `_unread_thread_count_for`,
  `_can_read_message` (wrapper), `get_thread`, `get_my_threads`, `leave_group`,
  `get_post_group_candidates`, `sync_post_group_members`, `add_peer_to_post_group`,
  `ensure_post_group`, `start_chat`, `mark_thread_read`, `tg_notify_message_push`.

- App entry points: `app/src/pages/ChatThread.tsx` (leave/block/group controls, composer, message
  sender lookup), `app/src/pages/Chats.tsx` (list/left/closed markers), `app/src/lib/api.ts`,
  `app/src/lib/types.ts`, i18n `en.json`/`el.json`, `GroupSheet.tsx` (candidates server-driven).

- Existing blocks rules must stay intact: `_is_blocked_pair` either direction hides posts/direct
  and rejects group add/rejoin when originator/candidate blocked; originator block freezes/mutes
  active group targets; non-originator blocks do not restrict group behavior.

- Tests: `014_group_chats.sql` and `018_soft_thread_participants.sql` currently assert old
  leave-loses-access behavior and must be updated. Playwright `group-chat.spec.ts` asserts Bob's
  left group disappears and must be updated. `017_blocks.sql` must remain green.

- SQL style: SECURITY DEFINER + pinned search_path, explicit revoke/grant, `make fmt-sql`, pgTAP
  fixtures seeded author `111...`/viewer `222...`.

## Phases

### Phase 1 — Migration 0008: membership states, RLS, mutations

> Prerequisite: existing `0007_soft_thread_participants.sql` in working tree. Create
> `app/supabase/migrations/0008_leave_close_chats.sql`.

1. **Schema changes in `0008_leave_close_chats.sql`:**
   - `ALTER TABLE public.threads ADD COLUMN IF NOT EXISTS closed_at timestamptz;`

   - `ALTER TABLE public.thread_participants ADD COLUMN IF NOT EXISTS left_reason text;`

   - `ALTER TABLE public.thread_participants ADD COLUMN IF NOT EXISTS closed_at timestamptz;`

   - Backfill legacy rows:
     `UPDATE public.thread_participants SET left_reason = 'removed' WHERE left_at IS NOT NULL AND left_reason IS NULL;`

   - Add checks (drop/recreate if needed):
     `left_reason IN ('left','removed') OR left_reason IS NULL`;
     `(left_at IS NULL AND left_reason IS NULL) OR (left_at IS NOT NULL AND left_reason IS NOT NULL)`.

   - Add partial active/left lookup indexes if needed; existing active indexes cover active reads.

2. **Read helpers + RLS (`0008`):**
   - Add `public._can_read_thread(p_thread_id uuid) RETURNS boolean STABLE SECURITY DEFINER` with
     pinned search_path: true iff caller has a `thread_participants` row with
     `left_at IS NULL OR left_reason = 'left'`. Revoke public/anon; grant execute to authenticated
     (threads RLS calls it).

   - Replace `threads_select_member` policy to `USING (public._can_read_thread(id))`.

   - Update `_is_message_visible_to(p_user,p_thread,p_created_at)`:
     - membership condition becomes participant row where
       `left_at IS NULL OR (left_reason = 'left' AND p_created_at <= left_at)`;

     - keep originator active-block freeze
       (`ACTIVE block performer = owner target=p_user AND p_created_at > started_at` => hidden);
       removed rows (`left_reason='removed'`) hidden.

   - Update `_can_send_message(p_thread_id)`:
     - require active participant (`left_at IS NULL`);

     - reject if direct and any direct participant has `closed_at IS NOT NULL`;

     - reject if group and `threads.closed_at IS NOT NULL`;

     - keep existing direct block either-direction and group owner-block checks.

   - Keep `messages_select_member` => `_can_read_message` and `messages_insert_member` =>
     `_can_send_message`.

   - Update `mark_thread_read`: active updates `last_read_at`; voluntary-left no-op success;
     removed/non-member raises `forbidden`.

3. **Mutation RPCs (`0008`):**
   - Replace `leave_group(p_thread_id uuid)`:
     - auth; thread group exists else `thread_not_found`.

     - Load caller participant row (`role, left_at, left_reason`).

     - If row missing or `left_reason='removed'`: `forbidden`.

     - If active owner: `owner_cannot_leave`.

     - If active non-owner: `UPDATE ... SET left_at = now(), left_reason = 'left'`.

     - If already voluntary left: no-op success.

   - Add `rejoin_group(p_thread_id uuid)`:
     - auth; thread group exists else `thread_not_found`.

     - Load caller row; active => no-op success; missing/removed => `forbidden`.

     - Load active owner participant; if `_is_blocked_pair(auth.uid(), owner_id)` raise
       `rejoin_blocked` (`P0001`).

     - Do not check post status or thread closed state.

     - `UPDATE ... SET left_at = NULL, left_reason = NULL, joined_at = now() WHERE thread_id=p_thread_id AND user_id=auth.uid() AND left_reason='left'`;
       preserve `last_read_at` so missed messages can surface unread after rejoin.

   - Add `close_thread(p_thread_id uuid)`:
     - auth; load thread else `thread_not_found`.

     - Direct: caller active participant else `forbidden`; set caller
       `closed_at = COALESCE(closed_at, now())`.

     - Group: caller active owner (`role='owner' AND left_at IS NULL`) else `forbidden`; set
       `threads.closed_at = COALESCE(closed_at, now())`.

   - Add `reopen_thread(p_thread_id uuid)`:
     - Direct: caller active participant else `forbidden`; clear only caller's `closed_at = NULL`.

     - Group: caller active owner else `forbidden`; clear `threads.closed_at = NULL`.

   - Revoke/grant all new/changed functions following existing patterns (`authenticated` only;
     internal helpers revoked). `_can_read_thread` must be executable by authenticated because
     policy invokes it.

### Phase 2 — Migration 0009: thread/list/group read paths and guards

> Prerequisite: Phase 1 complete. Create `app/supabase/migrations/0009_leave_close_reads.sql`.

1. **Replace `get_thread(p_thread_id uuid)`** (`DROP FUNCTION IF EXISTS public.get_thread(uuid)`
   first; recreate with appended columns):
   `... existing columns ..., my_status text, chat_closed boolean, you_closed boolean, other_closed boolean, participant_handles jsonb`.
   - Authorize caller with `_can_read_thread`; else `forbidden`.

   - `my_status = 'left'` iff caller row has `left_reason='left'`; otherwise `'active'`.

   - Group:
     - `chat_closed = threads.closed_at IS NOT NULL`; `you_closed=false`, `other_closed=false`.

     - `members`/`member_count`: active viewer => active members only (current); left viewer =>
       snapshot rows where
       `joined_at <= viewer.left_at AND (left_at IS NULL OR left_at > viewer.left_at)`, joined
       profiles, role/blocked fields preserved.

     - `is_owner`: caller is active owner.

   - Direct:
     - `my_status='active'`; `you_closed = caller.closed_at IS NOT NULL`;
       `other_closed = other active participant.closed_at IS NOT NULL`;
       `chat_closed = you_closed OR other_closed`.

     - existing `other_handle/other_user_id` reveal, block fields, `can_add_to_group` preserved.

   - `participant_handles`: JSON object from all `thread_participants` rows in this thread joined
     to profiles (`user_id -> handle`, fallback `'someone'`); includes left/removed historical
     senders.

   - `can_add_to_group`: false if blocked pair OR peer has a voluntary-left row in this post's
     group thread (`left_reason='left'`); removed peers can still be re-added.

   - Preserve `post_unavailable`/`post_excerpt`, block display fields, `composer_blocked`,
     `outgoing_block_active`, `incoming_blocker_handle` logic; UI handles left/closed separately.

   - Reapply revoke/grant for `get_thread(uuid)`.

2. **Replace `get_my_threads(...)`**
   (`DROP FUNCTION IF EXISTS public.get_my_threads(integer,text,text,uuid,uuid)` first; recreate
   with appended `my_status text, chat_closed boolean` before `row_cursor`).
   - Viewer membership selection: participant rows where user matches and
     `left_at IS NULL OR left_reason = 'left'`; removed excluded.

   - Compute per-thread frozen cutoff = min non-null of viewer `left_at` (if left) and active
     originator block `started_at` (existing block freeze); active viewer uses block cutoff as
     today.

   - Include active threads as today; include voluntary-left group threads even without visible
     messages.

   - `last_body`, `last_msg_at`, `last_at`, ordering/sort cursor, `unread`: use only messages
     visible under cutoff; force `unread = false` for `my_status='left'`.

   - `member_count`: active count for active viewer; snapshot count at viewer `left_at` for left
     viewer. `members` not in summary.

   - `post_excerpt`/`post_unavailable` keep block-author hiding; `other_handle/other_user_id`
     direct reveal and `other_blocked` direct outgoing block unchanged.

   - `my_status`;
     `chat_closed = group threads.closed_at IS NOT NULL OR direct any participant closed_at IS NOT NULL`.

   - `p_user_id` filter: match any `thread_participants` row for that user (active/left/removed) so
     historical handle filtering still finds threads.

   - Reapply revoke/grant.

3. **Update group candidate/add/sync paths:**
   - `get_post_group_candidates`: omit candidates with a voluntary-left row in the existing post
     group (`left_reason='left'`); keep removed candidates visible as `in_group=false` so owner can
     re-add; keep active membership/in-group and blocked logic. Return shape unchanged.

   - `sync_post_group_members`:
     - preload active targets and any left row reasons for the group;

     - reject any requested target with voluntary-left row with `member_left` (`22023`);

     - existing active members keep current behavior; removed rows remain eligible for re-add
       (subject to direct eligibility and blocked-pair check);

     - removal path sets `left_at=now(), left_reason='removed'` only where `left_at IS NULL` (do
       not overwrite voluntary-left state);

     - revive insert clears `left_at=NULL, left_reason=NULL, joined_at=now(), last_read_at=NULL`
       only when conflicting row has `left_at IS NOT NULL`.

   - `add_peer_to_post_group`: reject voluntary-left peer in existing group with `member_left`;
     revive removed row clearing both `left_at` and `left_reason`; clear `left_reason` on owner
     revive. Keep block check.

   - `ensure_post_group` / `start_chat`: all revive `ON CONFLICT` updates clear `left_reason` too
     (direct revive preserves `closed_at`; do not auto-reopen direct close flags).

   - Keep `_unread_thread_count_for` active-only; keep `tg_notify_message_push` active-recipient
     filtering (closed sends rejected by RLS; left users receive no push).

   - Update privileges for replaced functions as needed.

### Phase 3 — App API/types/i18n

> Prerequisite: Phase 2 complete.

1. **Update `app/src/lib/types.ts`:**
   - `ThreadSummary`: add `my_status: 'active' | 'left'; chat_closed: boolean;`.

   - `ThreadDetail`: add
     `my_status: 'active' | 'left'; chat_closed: boolean; you_closed: boolean; other_closed: boolean; participant_handles: Record<string, string>;`.

2. **Update `app/src/lib/api.ts`:**
   - Keep `leaveGroup`; on success `notifyChatsChanged()` (existing).

   - Add `rejoinGroup(threadId)` -> `rpc<void>('rejoin_group', { p_thread_id })`, close/reopen
     wrappers `closeThread(threadId)` / `reopenThread(threadId)`, each dispatching
     `notifyChatsChanged()` on success.

   - `getThread`/`getMyThreads` pass through new fields.

3. **i18n keys in `app/src/i18n/locales/en.json` and `el.json`** (natural Greek; run
   `npm run i18n:validate`):
   - `chats.leftBadge` ("Left"), `chats.closedBadge` ("Closed").

   - `chatThread.rejoin` ("Rejoin"), `chatThread.leftThisGroup` ("You left this group. History is
     read-only until you rejoin."), `chatThread.rejoinError`, `chatThread.rejoinBlockedError`.

   - Update existing `chatThread.leaveTitle/leaveBody/leaveError` copy to explain history stays
     frozen, rejoin is self-service, originator cannot re-add you.

   - `chatThread.closeChat`, `chatThread.reopenChat`, `chatThread.closeGroupTitle/Body`,
     `chatThread.closeDirectTitle/Body`, `chatThread.closeError`, `chatThread.reopenError`.

   - Composer closed copy: `chatThread.closedComposer` ("Chat closed"),
     `chatThread.youClosedComposer` ("You closed this chat"), `chatThread.bothClosedComposer`
     ("Both people must reopen this chat").

   - Do not hardcode new UI copy (noHardcodedText test).

### Phase 4A — ChatThread controls and states

> Prerequisite: Phase 3 complete. ⟳ runs in parallel with Phase 4B.

Edit `app/src/pages/ChatThread.tsx`:

1. Derive state from detail: `isLeft = detail.my_status === 'left'`, composer disabled when
   `sending || isLeft || detail.composer_blocked || detail.chat_closed`.

2. Header actions:
   - Group active owner: `Manage people` existing plus `Close chat` when `!chat_closed`,
     `Reopen chat` when `chat_closed`. Close opens confirmation Sheet; confirm calls
     `api.closeThread`; reopen immediate calls `api.reopenThread`; busy/error state; reload on
     success.

   - Group active non-owner: existing `Leave group` always (even closed); remove top-level
     `navigate('/chats')` after leave — stay on thread and `await load()` so frozen left view
     shows.

   - Group left: no Leave/Manage; Rejoin action available in composer area.

   - Direct: existing Add to group / Block actions plus `Close chat` whenever `!detail.you_closed`
     (even if other closed), `Reopen chat` when `detail.you_closed`; close opens confirmation
     Sheet, reopen immediate; reload after success.

3. Composer area:
   - If `detail.my_status === 'left'`: render no input/Send; render left notice + `Rejoin` button.
     Rejoin calls `api.rejoinGroup(threadId)` immediately (no confirm); on success `await load()`
     to restore full history; on error show generic rejoin error (never reveal block direction);
     busy disable.

   - Else input disabled per above; placeholder precedence:
     - `detail.composer_blocked` -> existing blocked placeholder logic;

     - else `detail.chat_closed`:
       - direct with `you_closed && other_closed` -> bothClosed;

       - direct with `you_closed` -> youClosed;

       - else -> closedComposer;

     - else existing placeholder.

   - Send guard includes `detail.chat_closed || detail.my_status === 'left'`.

4. Historical sender handles:
   - Build sender lookup: active `detail.members.find(...)` first; if absent use
     `detail.participant_handles[message.sender_id]`; render `@handle` (link via
     `chatsUserPath(message.sender_id, handle)` when handle exists) instead of anonymous for
     departed/removed senders. Keep blocked label for active blocked members.

5. Confirmations:
   - Reuse/add Sheets for Leave and Close with confirmation copy; confirm disabled while busy;
     errors inline; success close sheet and reload. Reopen/Rejoin no confirm.

   - Keep existing Manage people (`GroupSheet` only when active owner; server candidates control
     add/remove).

### Phase 4B — Chats list left/closed markers

> Prerequisite: Phase 3 complete. ⟳ runs in parallel with Phase 4A.

Edit `app/src/pages/Chats.tsx`:

1. Render localized `chats.leftBadge` on `thread.my_status === 'left'` rows (and optionally
   `chats.closedBadge` when active + `thread.chat_closed`), preserving click-to-open frozen left
   thread.

2. Rely on server-filtered `get_my_threads` fields for frozen preview/last_at/unread and member
   count; do not locally mutate left rows on realtime events (RLS prevents hidden post-leave
   events; left threads have unread false from server).

3. Keep filtered-chats/block CTA behavior unchanged.

### Phase 5 — Tests and verification

> Prerequisite: Phase 1/2 for DB tests; Phase 4 for e2e.

1. **Update existing pgTAP tests:**
   - `app/supabase/tests/014_group_chats.sql`: B leave now sets `left_reason='left'`; B can still
     `get_thread` with `my_status='left'` (not forbidden) and thread appears in `get_my_threads`
     frozen; B cannot send; owner still can. Update assertions accordingly while keeping owner
     cannot leave/invalid member/closed-post-removal tests.

   - `app/supabase/tests/018_soft_thread_participants.sql`: update for voluntary-left frozen +
     rejoin behavior and removal reason; test both left and removed states distinct; remove
     assertions that left row loses all reads/candidates.

2. **Add `app/supabase/tests/019_leave_close_chats.sql`** covering:
   - leave sets `left_reason='left'`; RLS hides messages after `left_at` from leaver but shows
     history <= left_at; leaver cannot insert; `get_thread` shows `my_status='left'`, snapshot
     members, participant_handles; `get_my_threads` includes left thread with frozen preview,
     unread false, chat_closed flag; owner active member count excludes; owner candidates omit left
     user; sync/add_peer reject `member_left`; left user rejoin clears state/full history; rejoin
     while blocked either direction raises `rejoin_blocked`; rejoin allowed while group closed/post
     closed; leave idempotent.

   - originator removal (`sync` deselect) sets `left_reason='removed'`; removed cannot get_thread,
     list hidden, cannot self-rejoin; owner can re-add reviving same row (unless blocked).

   - group close: owner sets `threads.closed_at`; owner and active members inserts fail RLS;
     non-owner close/reopen forbidden; reads/list remain; leave/rejoin/member management still
     allowed while closed; owner reopen clears `closed_at` and sends work again; close/reopen
     idempotent; post close/expiry doesn't alter `closed_at`.

   - direct close: either member close blocks sends both under RLS;
     `you_closed/other_closed/ chat_closed` fields; member can close while other already closed;
     both closed requires both reopen; reopen only clears caller's flag; idempotent; block still
     blocks after reopen.

   - push/unread suppression for left/removed as applicable; legacy backfill assertions where
     possible.

3. **Add e2e `app/e2e/leave-close.spec.ts`** covering UI:
   - Group leave from active group: confirmation, stays on thread showing frozen history + left
     badge in Chats, no composer, Rejoin button; rejoin restores active history/composer.

   - Group originator close/reopen with confirmation/control visibility; non-owner can still
     leave/rejoin while closed; closed composer copy.

   - Direct close/reopen: A closes (confirmation) -> both read-only; B closes too -> both see
     both-closed copy; A reopen alone stays read-only; B reopen restores composer; block behavior
     still respected.

   - Update `app/e2e/group-chat.spec.ts` final Bob leave expectations: group remains in Bob's Chats
     with left badge/frozen content and Rejoin CTA instead of disappearing; verify Bob cannot see
     later messages until rejoin.

4. **Run verification commands:**
   - `make fmt-sql`

   - `make db-seed && make db-test` (all pgTAP incl updated 014/018 + 019 + 017 blocks)

   - `make check` (lint, SQL format, typecheck, i18n validation, unit/Hardcoded text)

   - `make e2e` (all incl new spec + updated group-chat)

   - `make build`

## Testing Strategy

- **pgTAP (`app/supabase/tests/019_leave_close_chats.sql` + updates):** use temporary fixture
  users/threads like `014`/`018`; switch claims and `SET LOCAL ROLE authenticated` for message RLS
  checks; test leave/rejoin/close/reopen matrix, block composition, removed vs left, RLS write/read
  denial and frozen cutoff, thread list/detail fields, owner add/sync guards, direct close flags,
  idempotence, push/unread suppression. Commands: `make db-seed && make db-test`.

- **Playwright (`app/e2e/leave-close.spec.ts` + `group-chat.spec.ts`):** multi-context browser
  flows for group leave/rejoin, group close/reopen, direct close/reopen both-side states,
  confirmation sheets, left badges/frozen view, composer copy. Command: `make e2e` or
  `cd app && npx playwright test e2e/leave-close.spec.ts e2e/group-chat.spec.ts`.

- **Regression:** `make check` must pass including `noHardcodedText.test.ts`, i18n validation,
  typecheck, lint/SQL format, unit tests; `017_blocks.sql` and all existing pgTAP/e2e must stay
  green.

## Success Criteria

- [ ] `0008`/`0009` apply cleanly after `0007`; schema has `threads.closed_at`,
      `thread_participants.closed_at`, `left_reason`; legacy left rows backfilled `'removed'`.

- [ ] Voluntary group leave sets `left_reason='left'`, retains row, freezes leaver reads/list at
      `left_at`, hides post-leave activity from messages/unread/push/realtime, and exposes Rejoin.

- [ ] Self-rejoin rejected while active block either direction with originator; otherwise restores
      active membership and full history even if group closed/post closed; removed cannot
      self-rejoin.

- [ ] Originator candidates/sync/add_peer reject voluntary leavers; removed members remain
      re-addable unless blocked; existing owner removal behavior preserved.

- [ ] Originator close/reopen blocks all group sends while closed including their own; membership
      changes/leave/rejoin remain possible; post lifecycle does not affect closure.

- [ ] Direct per-member close flags: any flag read-only, own reopen only, both closed requires both
      reopen, idempotent, blocks still authoritative.

- [ ] Left/closed UI controls, confirmations, composer copy, left/closed badges, historical sender
      handles, and localized copy all implemented and tested.

- [ ] Updated/added pgTAP, unit/i18n checks, e2e, and build all pass.

## Gotchas

- Existing `0007` already has `left_at`; only add `left_reason`/`closed_at` in `0008` and backfill
  before adding the consistency check. Legacy soft-deleted rows must not become voluntary leavers.

- Do not use `_is_thread_member` for read access; it stays active-only for send/membership/public
  mutations. Use `_can_read_thread` for thread visibility and update `_is_message_visible_to` for
  left cutoff; removed users remain denied.

- Left message visibility must apply both the voluntary `left_at` cutoff and active originator
  block freeze cutoff (`min` of non-null cutoffs), and must exclude removed participants.

- `_can_send_message` must reject closed direct threads if **any** participant has `closed_at`, and
  closed group threads if `threads.closed_at` is set, after checking active membership; keep block
  checks independent.

- `get_thread`/`get_my_threads` return signatures change: drop before recreate and reapply
  revoke/grant; don't forget `participant_handles` and new fields in TypeScript types.

- Frozen left thread list preview/last_at/unread must never include messages after `left_at` or
  leak via realtime/push/unread; left thread `unread` forced false.

- Owner removal vs voluntary leave: `sync` removal sets `left_reason='removed'` only for active
  rows; don't overwrite voluntary left; sync/candidate/add must reject `left` but allow reviving
  `removed`; revive paths must clear both `left_at` and `left_reason`.

- Direct close/reopen: Close action must remain available to a member whose own flag is unset even
  when the other already closed; Reopen clears only caller's flag; never auto-reset close flags in
  `start_chat` revival.

- Group close/reopen is owner-only and idempotent; non-owner calls forbidden; closed state must not
  block leave/rejoin/member management or post fallback behavior.

- Historical sender handles: update ChatThread lookup to use `participant_handles` fallback; do not
  render departed senders as anonymous.

- Rejoin block error must be generic (`rejoin_blocked`) without disclosing block direction; UI copy
  must not leak it.

- Update existing 014/018/e2e group leave expectations; otherwise stale assertions will fail.

- Run `make fmt-sql`; no hand-formatted SQL.
