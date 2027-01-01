# Plan: User Blocking

## Assumptions

- **Blocked screen route:** add `/settings/blocked` inside the authenticated `AppLayout` in
  `app/src/app/router.tsx`. Settings gets a button navigating there.

- **Group originator identity:** use the group thread's `thread_participants.role = 'owner'`
  participant as the post originator for all group block checks, display labels, and RLS. This
  matches existing group creation and survives post deletion.

- **Direct-chat identity privacy:** existing direct-thread handle reveal stays intact. The direct
  block action is shown only when the peer is already revealed (`other_user_id`/`other_handle`
  non-null). If an incoming direct block exists while the blocker's handle is still anonymous,
  return `incoming_blocker_handle = NULL` and render generic blocked placeholder copy
  (`chatThread.blockedGeneric`).

- **Direct both-direction display precedence:** if the viewer has an outgoing active block, render
  `@other (blocked)` and disable composer. If the viewer has no outgoing block but has incoming
  block, keep normal handle and show incoming placeholder. Composer placeholder uses
  `incoming_blocker_handle` only when `outgoing_block_active` is false; otherwise keep normal
  composer placeholder while disabled.

- **New RPC/field names:** `block_user(p_target_id uuid)`, `unblock_user(p_target_id uuid)`,
  `get_my_blocks()` returning `target_id`, `handle`, `started_at`; additional thread fields named
  as specified below. Keep existing RPC names and existing fields intact.

- **Generic blocked-post error:** blocked post interactions raise `post_unavailable` (`P0001`), the
  same as closed/expired/missing posts, to avoid exposing block state through RPC errors.

- **Filtered Chats block CTA:** use the existing `user`/`handle` query params. Hide the CTA when
  `userFilter` is absent or equals the signed-in user's id.

- **No live notification to target:** blocking does not publish blocks or push to the target.
  Target UIs pick up new restrictions on next fetch/load or after a failed send refresh.

- **Out of scope preserved:** `leave_group` and existing leave behavior are not changed.

## Codebase Context

- **Migrations are consolidated/latest-wins:** do not edit earlier migrations. Add
  `app/supabase/migrations/0006_blocks.sql`. Copy the latest versions of functions being replaced:
  - `get_deck`, `swipe_post` from `0001_init.sql`

  - `get_interested`, `count_my_interested`, `start_chat`, `get_post_group_candidates`,
    `sync_post_group_members`, `_unread_thread_count_for`, `tg_notify_message_push` from
    `0002_group_chats.sql`

  - `get_my_threads` from `0005_group_in_chats.sql`

  - `get_thread`, `add_peer_to_post_group` from `0004_add_to_group.sql`

- **SQL conventions:** `SECURITY DEFINER`, pinned `SET search_path = public, extensions, pg_temp`,
  `auth.uid()` checks, explicit `REVOKE ... FROM public, anon` +
  `GRANT EXECUTE ... TO authenticated` for RPCs. Internal helpers must be revoked from
  `authenticated`. Tables added after baseline need explicit
  `REVOKE ALL ... FROM public, anon, authenticated`.

- **RLS helpers called from policies must be executable by `authenticated`:** `_is_thread_member`
  is granted to authenticated because policies call it. Keep internal `_is_blocked_pair` revoked;
  expose only user-scoped policy helpers `_can_read_message` / `_can_send_message` to
  authenticated.

- **Messages use direct client inserts/selects:** `app/src/lib/api.ts` uses
  `supabase.from('messages')`. Enforcement must be in RLS on `public.messages`; UI disabling alone
  is insufficient.

- **Group chat model:** one optional group per post; post author is `thread_participants` owner.
  Direct and group threads share `thread_participants`, `messages`, realtime, unread, and push.

- **App patterns:** Settings/Blocked use `Sheet` for confirmations with busy/error state (see
  `Settings.tsx` delete-account sheet and `ChatThread.tsx` leave-group sheet). All UI copy uses
  i18n keys in `app/src/i18n/locales/en.json` and `el.json`; `noHardcodedText.test.ts` must pass.

- **Tests/formatting:** pgTAP tests live in `app/supabase/tests` and rely on seeded users `111...`
  author / `222...` viewer. Playwright e2e uses local Supabase helpers. SQL must pass
  `make fmt-sql` / `make lint-sql`.

## Phases

### Phase 1 — Database foundation + enforcement

> Prerequisite: none

Create `app/supabase/migrations/0006_blocks.sql`.

1. **Create `public.blocks` table.**
   - Columns: `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`,
     `performer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE`,
     `target_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE`,
     `started_at timestamptz NOT NULL DEFAULT now()`, `ended_at timestamptz`.

   - Constraints: `CHECK (performer_id <> target_id)`,
     `CHECK (ended_at IS NULL OR ended_at >= started_at)`.

   - Partial unique index for one active row per directed pair:
     `CREATE UNIQUE INDEX blocks_one_active_per_pair ON public.blocks (performer_id, target_id) WHERE ended_at IS NULL;`

   - Add partial indexes `blocks_active_performer_idx` on `(performer_id) WHERE ended_at IS NULL`
     and `blocks_active_target_idx` on `(target_id) WHERE ended_at IS NULL`.

   - `ALTER TABLE public.blocks ENABLE ROW LEVEL SECURITY;`
     `REVOKE ALL ON TABLE public.blocks FROM public, anon, authenticated;`

2. **Add internal + policy helper functions** (all `SECURITY DEFINER`, pinned search_path):
   - `public._is_blocked_pair(p_a uuid, p_b uuid) RETURNS boolean STABLE` — true when an active
     block exists in either direction between `p_a` and `p_b`. Revoke from public, anon,
     authenticated (server-only).

   - `public._is_message_visible_to(p_user uuid, p_thread_id uuid, p_created_at timestamptz) RETURNS boolean`
     — server-only. True when `p_user` is a thread participant AND either thread is not a group or
     no active block from the thread owner (`role='owner'`) to `p_user` has
     `started_at < p_created_at` (allow messages with `created_at <= started_at`; hide strictly
     after). Direct threads always return membership-only visibility for existing history. Revoke
     from public, anon, authenticated.

   - `public._can_read_message(p_thread_id uuid, p_created_at timestamptz) RETURNS boolean` — grant
     execute to authenticated. Wraps
     `_is_message_visible_to(auth.uid(), p_thread_id, p_created_at)`.

   - `public._can_send_message(p_thread_id uuid) RETURNS boolean` — grant execute to authenticated.
     True only if `auth.uid()` is a thread member and:
     - direct thread: no active block exists either direction between caller and any other
       participant;

     - group thread: no active block exists with `performer_id = thread owner` and
       `target_id = auth.uid()`.

3. **Add block RPCs:**
   - `public.block_user(p_target_id uuid) RETURNS void`: require auth; reject
     null/self/non-existent target with `invalid_target` (`22023`); insert active row idempotently
     using `ON CONFLICT (performer_id, target_id) WHERE ended_at IS NULL DO NOTHING`. Do not touch
     reverse block rows, swipes, participants, messages, or posts.

   - `public.unblock_user(p_target_id uuid) RETURNS void`: require auth; reject null target with
     `invalid_target`;
     `UPDATE blocks SET ended_at = now() WHERE performer_id = auth.uid() AND target_id = p_target_id AND ended_at IS NULL;`
     no-op when none.

   - `public.get_my_blocks() RETURNS TABLE(target_id uuid, handle text, started_at timestamptz)`:
     active rows where `performer_id = auth.uid()`, joined to `profiles`, ordered by
     `started_at DESC, handle, target_id`. Never return reverse rows.

   - Apply explicit `REVOKE ALL ... FROM public, anon` and `GRANT EXECUTE ... TO authenticated`.

4. **Replace message RLS policies on `public.messages`:**
   - `DROP POLICY IF EXISTS messages_select_member` then create
     `FOR SELECT USING (public._can_read_message(thread_id, created_at))`.

   - `DROP POLICY IF EXISTS messages_insert_member` then create
     `FOR INSERT WITH CHECK (sender_id = auth.uid() AND public._can_send_message(thread_id))`.

   - Leave table grants (`GRANT INSERT ON messages TO authenticated`, select grant from baseline)
     unchanged.

5. **Add mutual post filtering/guards:**
   - `get_deck`: add `AND NOT public._is_blocked_pair(v_uid, p.author_id)` to `WHERE`. Keep return
     shape/cursor unchanged.

   - `swipe_post`: after post/status checks, if `_is_blocked_pair(v_uid, v_post.author_id)` raise
     `post_unavailable` (`P0001`). Do not delete existing swipes.

   - `get_interested`: add `AND NOT public._is_blocked_pair(v_uid, p.author_id)` to `WHERE`. Keep
     latest 0002 direct-thread lookup logic.

   - `count_my_interested`: use latest 0002 body and add
     `AND NOT public._is_blocked_pair(auth.uid(), p.author_id)`.

   - `start_chat`: use latest 0002 body; after post/status/own checks, if
     `_is_blocked_pair(v_uid, v_post.author_id)` raise `post_unavailable` (`P0001`).

6. **Replace `get_my_threads`** (drop existing `(integer,text,text,uuid,uuid)` overload first, then
   create with appended fields):
   `RETURNS TABLE(thread_id uuid, post_id uuid, post_excerpt text, other_handle text, other_user_id uuid, last_body text, last_at timestamptz, kind text, member_count integer, unread boolean, my_role text, post_unavailable boolean, other_blocked boolean, row_cursor text)`.
   - Keep existing membership/filter/pagination behavior.

   - For group threads, compute viewer's frozen cutoff: active block where `performer_id` is group
     owner and `target_id = v_uid`; use its `started_at`, else infinity.

   - Compute `last_msg_at`, `last_body`, and `unread` from only messages visible to viewer (for
     frozen group target, `created_at <= started_at`); use visible latest for `last_at`/sort
     cursor.

   - Post excerpt: resolve post author; if post exists and `_is_blocked_pair(v_uid, author_id)`,
     return `post_excerpt = NULL` and `post_unavailable = TRUE`; otherwise existing excerpt and
     `FALSE`.

   - `other_blocked`: for direct threads true when active block
     `performer_id = v_uid AND target_id = other_id` (outgoing only). False for
     group/incoming-only.

   - Keep existing `other_handle`/`other_user_id` reveal rule unchanged.

   - Reapply revoke/grant.

7. **Replace `get_thread`** (drop existing `(uuid)` overload first, then create):
   `RETURNS TABLE(thread_id uuid, post_id uuid, post_excerpt text, other_handle text, other_user_id uuid, kind text, member_count integer, members jsonb, is_owner boolean, can_add_to_group boolean, post_unavailable boolean, composer_blocked boolean, outgoing_block_active boolean, incoming_blocker_handle text)`.
   - `post_unavailable`/`post_excerpt`: same blocked post-author check as `get_my_threads`; return
     NULL excerpt when unavailable.

   - Existing direct `other_handle`/`other_user_id` reveal logic unchanged.

   - Group `members` jsonb: keep existing objects and add `'blocked', boolean` where true iff
     active block from group owner to that member. For direct return `'[]'::jsonb`.

   - `composer_blocked`: direct = active block either direction between viewer and other; group =
     active block from group owner to viewer.

   - `outgoing_block_active`: direct = active block viewer -> other; false for group.

   - `incoming_blocker_handle`: direct = other's handle when active block other -> viewer AND
     other_handle is revealed (null otherwise); group = owner handle when active block owner ->
     viewer, else null.

   - `can_add_to_group`: current 0004 condition plus
     `AND NOT public._is_blocked_pair(v_uid, v_other)`.

   - Reapply revoke/grant.

8. **Update unread count helper:** replace `_unread_thread_count_for(p_user uuid)` with latest 0002
   shape plus visibility filter: for group threads where owner has active block on `p_user`, count
   only messages `created_at <= started_at`; direct threads unchanged. Keep `count_unread_threads`
   wrapper and internal revoke.

9. **Update push trigger:** replace `tg_notify_message_push()` from 0002. In the participant loop,
   skip any recipient where
   `NOT public._is_message_visible_to(v_recipient, NEW.thread_id, NEW.created_at)`. Keep
   payload/unread count and fire-and-forget behavior; direct insert is already blocked by RLS.
   Reapply internal revoke.

10. **Update group add/candidate RPCs:**
    - `get_post_group_candidates` (drop/recreate because return shape changes): add
      `blocked_by_me boolean` to output (active block viewer -> candidate). Candidate WHERE keeps
      existing members (`in_group = TRUE`) even if blocked; omits blocked non-members
      (`_is_blocked_pair(v_uid, candidate)`). Reapply grants.

    - `sync_post_group_members`: determine existing group and existing member ids before
      validation. Reject with `invalid_group_member` (`22023`) any requested target that is not
      already a member and has an active block either direction with `v_uid`. Existing blocked
      members already in the group remain allowed in `p_user_ids` so group-save does not silently
      drop them. Preserve normal delete/insert behavior for explicitly omitted existing members.

    - `add_peer_to_post_group`: after resolving `v_peer`, reject with `invalid_group_member`
      (`22023`) if `_is_blocked_pair(v_uid, v_peer)`.

    - `ensure_post_group` unchanged.

11. **Privileges + formatting:** ensure every new/updated function has correct revoke/grant and
    search_path. Run `make fmt-sql` so all SQL uses `pg_format` formatting.

### Phase 2 — App API/types + shared copy

> Prerequisite: Phase 1 complete

1. **Update `app/src/lib/types.ts`:**
   - Add `ActiveBlock { target_id: string; handle: string; started_at: string }`.

   - `ThreadMember`: add `blocked: boolean`.

   - `ThreadSummary`: add `post_unavailable: boolean; other_blocked: boolean;`.

   - `ThreadDetail`: add
     `post_unavailable: boolean; composer_blocked: boolean; outgoing_block_active: boolean; incoming_blocker_handle: string | null;`.

   - `GroupCandidate`: add `blocked_by_me: boolean;`.

2. **Update `app/src/lib/api.ts`:**
   - Add `blockUser: (targetId: string) => rpc<void>('block_user', { p_target_id: targetId })` and
     `unblockUser` similarly; after success dispatch `notifyInterestedChanged()` and
     `notifyChatsChanged()` so nav badges/lists refresh.

   - Add `getMyBlocks: () => rpc<ActiveBlock[]>('get_my_blocks')`.

   - Existing `getThread`, `getMyThreads`, `getPostGroupCandidates` pass through new fields without
     signature changes.

3. **Add i18n keys to `app/src/i18n/locales/en.json` and `el.json`** (use natural Greek
   translations; no hardcoded UI strings):
   - `settings.blocked` — Settings button label.

   - `blocked.title`, `blocked.back`, `blocked.loading`, `blocked.errorLoad`, `blocked.empty`,
     `blocked.unblock`, `blocked.unblockTitle`, `blocked.unblockBody` (with `{handle}`),
     `blocked.unblockError`.

   - `chats.postUnavailable`, `chats.blockedHandle` (`@{handle} (blocked)`), `chats.block`,
     `chats.unblock`, `chats.blockTitle`, `chats.blockBody` (`{handle}`), `chats.unblockTitle`,
     `chats.unblockBody` (`{handle}`), `chats.blockError`, `chats.unblockError`.

   - `chatThread.blockedHandle` or reuse `chats.blockedHandle` consistently; `chatThread.blockedBy`
     (`@{handle} has blocked you`), `chatThread.blockedGeneric`, `chatThread.postUnavailable`,
     `chatThread.blockUser` (`Block @{handle}`), `chatThread.blockTitle`, `chatThread.blockBody`
     (`{handle}`), `chatThread.blockError`.

   - `group.block`, `group.blockTitle`, `group.blockBody` (`{handle}`), `group.blockConfirm`,
     `group.blockError`.

   - Run `cd app && npm run i18n:validate` after adding both catalogs.

### Phase 3A — Chats page: CTA, confirmations, and blocked rows

> Prerequisite: Phase 2 complete. ⟳ runs in parallel with Phase 3B and Phase 3C.

Edit `app/src/pages/Chats.tsx`:

1. When `userFilter` is present, fetch `api.getMyBlocks()` (and refetch after block/unblock) to
   compute whether viewer has an active outgoing block on `userFilter`. Store loading/error state
   without blocking chat list.

2. In the filtered banner (currently Clear filter button), add a second button next to Clear filter
   when `userFilter && userFilter !== user?.id`: label `chats.block` or `chats.unblock` from state.
   Clicking opens a confirmation `Sheet` with localized title/body (use `userHandle ?? fallback` in
   copy). Confirm calls `api.blockUser(userFilter)` or `api.unblockUser(userFilter)`, disables
   while busy, shows error banner on failure, reloads active block + `load()` on success, then
   closes.

3. Render thread rows:
   - If `thread.post_unavailable` is true, render localized `chats.postUnavailable` in place of the
     post excerpt (do not show `post_excerpt`).

   - For direct threads with `thread.other_blocked` and `thread.other_handle`, render handle text
     as localized `chats.blockedHandle` (`@handle (blocked)`), retaining link to filtered chats.

4. Confirm realtime `applyMessage` never leaks blocked group messages: rely on RLS, but after
   block/unblock success call `load()` so existing rows refresh.

### Phase 3B — Chat thread + group management entry points

> Prerequisite: Phase 2 complete. ⟳ runs in parallel with Phase 3A and Phase 3C.

1. **Edit `app/src/pages/ChatThread.tsx`:**
   - Post preview: if `detail.post_unavailable`, show `t('chatThread.postUnavailable')` instead of
     `detail.post_excerpt`.

   - Direct header handle: if
     `detail.kind === 'direct' && detail.outgoing_block_active && detail.other_handle`, render
     `@handle (blocked)` via localized key; otherwise keep existing link/anonymous behavior.

   - Group members: when rendering member list and message sender handles, if `member.blocked` and
     `member.user_id !== user?.id`, append localized `(blocked)` suffix (reuse
     `chats.blockedHandle` or chatThread key). Keep self unlabeled; links for other members remain.

   - Composer/input: disable input and Send button when `sending || detail.composer_blocked`. Set
     input placeholder:
     - if
       `detail.composer_blocked && detail.incoming_blocker_handle && !detail.outgoing_block_active`
       → `t('chatThread.blockedBy', { handle: detail.incoming_blocker_handle })`

     - if `detail.composer_blocked` and no revealed blocker handle →
       `t('chatThread.blockedGeneric')`

     - otherwise existing `t('chatThread.placeholder')`. Guard `send()` against
       `detail.composer_blocked`; on send failure set error and refetch `getThread`/`getMessages`
       so race-induced blocking shows disabled state.

   - Direct block action: in direct header when
     `detail.other_user_id && detail.other_handle && !detail.outgoing_block_active`, show a ghost
     button `t('chatThread.blockUser', { handle: other_handle })`. Add state for confirmation
     `Sheet`; confirmation copy uses `chatThread.blockTitle/blockBody`; confirm calls
     `api.blockUser(detail.other_user_id)`, busy/error state, close + `void load()` on success. Do
     not show block action for anonymous unrevealed peer.

   - Keep Add to group hiding when `detail.can_add_to_group` false (server sets false for blocks).

   - `GroupSheet` `onSaved` continues to close and reload thread; pass/update as needed for block
     refresh.

2. **Edit `app/src/components/GroupSheet.tsx`:**
   - Extend `GroupCandidate` usage with `blocked_by_me`.

   - For each candidate row where `in_group` is true, render a small `Block` button unless
     `blocked_by_me` is true (then show `@handle (blocked)` text). Keep checkbox behavior; existing
     blocked members remain listed/checked so Save does not silently drop them.

   - Clicking Block opens an in-sheet confirmation view/panel (title/body/confirm/cancel using
     `group.block*` copy) and, on confirm, calls `api.blockUser(candidate.user_id)` with busy/error
     state. On success reload candidates (`api.getPostGroupCandidates`) and call `onSaved()` so
     ChatThread reloads with updated labels/blocked state; on failure show error inside sheet.

   - Non-originators never open this sheet (existing `detail.is_owner` guard in ChatThread), so no
     group block action for them.

### Phase 3C — Settings Blocked screen

> Prerequisite: Phase 2 complete. ⟳ runs in parallel with Phase 3A and Phase 3B.

1. **Add `app/src/pages/Blocked.tsx`:**
   - Load `api.getMyBlocks()` on mount; states loading (Splash), error banner with retry/close,
     empty state, list.

   - Header with back button to `/settings` and `blocked.title`.

   - List each active block showing `@handle` and started time (localized date/time via
     `RelativeTime` or `toLocaleString`), sorted as returned; each row has `blocked.unblock`
     button.

   - Unblock opens confirmation `Sheet` (`blocked.unblockTitle/Body` with handle); confirm button
     disabled while busy; calls `api.unblockUser(target_id)`, on success closes and reloads list,
     on failure shows error banner inside sheet.

2. **Update `app/src/app/router.tsx`:** add protected AppLayout route
   `{ path: '/settings/blocked', element: <Blocked /> }`.

3. **Update `app/src/pages/Settings.tsx`:** add ghost button (e.g. near My posts/actions) labeled
   `t('settings.blocked')` navigating to `/settings/blocked`.

### Phase 4 — Tests and verification

> Prerequisite: Phase 1 for DB tests; Phase 3A/B/C + Phase 2 complete for e2e. DB tests can start
> after Phase 1 in parallel with app phases.

1. **Add `app/supabase/tests/017_blocks.sql`** (pgTAP, `BEGIN; ... ROLLBACK;`, create extra users
   as in `014_group_chats.sql`; use `SET LOCAL ROLE authenticated` + `request.jwt.claims` whenever
   exercising RLS on direct table inserts/selects, and reset role for setup/assertions as needed).
   Cover:
   - unauthenticated block/unblock rejected; self-block rejected; table not accessible directly
     (select/insert privileges revoked); `block_user` idempotent; `unblock_user` sets `ended_at`
     and is idempotent; re-block inserts new active row; reverse block independent; `get_my_blocks`
     only own outgoing rows, with handle/started_at.

   - mutual post hide: seed author post + viewer-authored post, shortlist each; block hides both
     from deck/interested/count for opposite user, retains swipe rows (assert count in swipes
     unchanged), unblock restores visible shortlist/deck; blocked `swipe_post` / `start_chat` throw
     `post_unavailable`.

   - direct chat: existing thread/message; after block both participants' message inserts fail
     under RLS; old messages remain selectable by both; `get_thread` fields show
     outgoing/incoming/composer states; both-direction block states; `get_my_threads` direct row
     shows `other_blocked` only to blocker and keeps post excerpt hidden when post belongs to
     blocked author.

   - group owner block: owner blocks member B; B message insert fails under RLS, owner/third member
     inserts succeed; B sees only messages `<= started_at` via RLS and `get_thread` composer
     blocked
     - incoming handle; owner/third see member `blocked=true`; `get_my_threads` for B uses old
       visible `last_body`/`last_at`, unread false for post-block messages, thread still listed,
       post excerpt hidden (`post_unavailable=true`); `_unread_thread_count_for` excludes hidden
       post-block messages; third-party originator groups unaffected by non-originator block;
       owner's post-group member labels.

   - group membership: blocked candidate omitted from `get_post_group_candidates`, existing blocked
     member retained and saveable via `sync_post_group_members`; adding blocked pair via
     `add_peer_to_post_group` / new sync throws `invalid_group_member`; `can_add_to_group` false.

   - push trigger: with local vault push secrets seeded, blocked group target gets no queued
     `net.http_request_queue` dispatch for post-block message, while visible member gets one;
     direct blocked insert produces no dispatch.

   - account delete cascades blocks (delete user via `delete_my_account` or auth delete; assert
     block rows for that user removed).

2. **Add `app/e2e/blocking.spec.ts`** covering end-to-end UI flows (use existing helpers
   `createConfirmedUser`, `signIn`, `completeOnboarding`; create two/three browser contexts):
   - Direct chat block: viewer messages author; author blocks from direct chat after confirmation;
     author sees `@viewer (blocked)` + disabled composer; viewer reloads and sees history +
     disabled composer placeholder `@author has blocked you`; both cannot send.

   - Filtered Chats CTA + Settings Blocked screen: handle link opens filtered chats; Block CTA next
     to Clear filter with confirmation toggles to Unblock; Settings → Blocked lists user with
     Unblock confirmation; unblocking restores CTA/visibility; self filter hides CTA if tested.

   - Post hiding: both users shortlist each other's posts pre-block; after block posts disappear
     from Deck/Interested/count; after unblock Interested reappears for retained swipe.

   - Group originator block: author creates post, viewer + third user message/start chats; author
     creates group/manages members, blocks viewer with confirmation; owner/third see
     `@viewer (blocked)`; viewer reload sees only messages up to block time and disabled
     placeholder; third-party new message after block is not visible to viewer, owner/third can
     still send; non-owner does not see group block controls.

3. **Verification commands (run from repo root):**
   - `make fmt-sql`

   - `make check` (ESLint + pg_format check + typecheck + i18n validation + Vitest)

   - `make db-start` if needed; `make db-seed && make db-test` (all pgTAP incl `017_blocks.sql`)

   - `make e2e` (all Playwright incl `blocking.spec.ts`; requires local stack/env)

   - `make build`

   - Fix any existing tests affected by new `get_thread`/`get_my_threads` fields or group sheet
     changes.

## Testing Strategy

- **pgTAP:** `app/supabase/tests/017_blocks.sql` as detailed above; covers schema, RPC permissions,
  RLS message/select/insert enforcement, discovery filtering, thread list/detail fields,
  unread/push suppression, group candidate/sync/add guards, reverse-block independence, unblock
  restore, and account-deletion cascade. Run: `make db-seed && make db-test` (after local Supabase
  is running and migration applied via reset/migration up).

- **Playwright e2e:** `app/e2e/blocking.spec.ts` covers real browser UI entry points, confirmation
  sheets (block + unblock), blocked handle rendering, disabled composer/placeholders, frozen group
  view, hide/restore post shortlists, and Settings Blocked screen. Run: `make e2e` or
  `cd app && npx playwright test e2e/blocking.spec.ts` with local Supabase + `app/.env.local`
  including service role key.

- **Existing suites:** Run full `make check` and `make e2e`; existing group-chat, chat-filters,
  realtime-chat, push, settings, and delete-account tests must remain green. Any SQL function
  replacement must keep prior return columns used by existing tests; new columns are additive.

- **Unit/i18n:** `npm run i18n:validate`, `noHardcodedText.test.ts`, and Vitest suite must pass; no
  new pure domain helper is required.

## Success Criteria

- [ ] `0006_blocks.sql` applies on fresh reset and `blocks` has soft rows with one active row per
      directed pair, cascade on account deletion, no direct client table access.

- [ ] `block_user`/`unblock_user`/`get_my_blocks` enforce auth, idempotency, independent reverse
      blocks, and own-outgoing-only listing.

- [ ] Active block mutually hides posts from deck/interested/count and post-targeted RPCs while
      retaining swipes; unblock restores visibility.

- [ ] Direct threaded messaging is rejected for both parties under RLS; thread UI shows blocked
      handle/placeholder/disabled composer; both-direction and incoming/outgoing fields work.

- [ ] Group originator blocks mute target sends, filter target's message read/list/unread/push to
      `<= started_at`, label member blocked for others, and leave non-originator groups unchanged.

- [ ] Existing threads remain listed; blocked post references show "Post unavailable"; chat list
      previews/unread/push/realtime do not leak hidden messages.

- [ ] Group candidate/add/sync flows omit/reject new blocked pairs while preserving existing
      blocked memberships; non-blocked behavior unchanged.

- [ ] Entry points (direct chat, group management, handle-filtered Chats CTA, Settings Blocked
      screen) work with confirmation for block and unblock; Settings/Blocked screen localized.

## Gotchas

- Latest SQL definitions live in later migrations (`0002`, `0004`, `0005`); copy latest body before
  adding block checks, not the obsolete `0001` versions.

- Changing return shapes of `get_my_threads`, `get_thread`, or `get_post_group_candidates` requires
  `DROP FUNCTION IF EXISTS` first, then recreate and reapply `REVOKE`/`GRANT`. Forgetting grants
  breaks authenticated RPC access.

- Do not grant `authenticated` execute on `_is_blocked_pair` or `_is_message_visible_to` (would
  expose/probe blocks). Only grant `_can_read_message` and `_can_send_message` for RLS policies.

- `now()` is transaction-start time; use `<= started_at` visibility so messages at block boundary
  match design, and never filter direct history by `started_at`.

- Group originator checks must use the `role = 'owner'` participant, not `created_by` or post
  author alone; `sync_post_group_members` must allow existing blocked members in the submitted
  target list while rejecting newly added blocked pairs.

- Group freeze hides **all** post-block messages from target, including third-party senders; do not
  only filter messages authored by the target.

- Reverse blocks are independent: `unblock_user` must only end caller's outgoing row; do not delete
  active/history rows or touch reverse rows.

- Do not update `interested_count` or delete `swipes` when blocking; only filter read paths.

- Direct chat block action depends on peer identity reveal; keep `other_handle` reveal privacy and
  show generic blocked copy if blocker remains anonymous.

- `post_unavailable` must null/override `post_excerpt` in both `get_thread` and `get_my_threads`;
  UI must not render hidden post text from stale fields.

- Realtime `messages` insert delivery and push trigger must share the same visibility rule as RLS;
  hidden group messages must not leak via Chats `applyMessage`, unread badges, or push payloads.

- GroupSheet must keep existing blocked member checkboxes selected; omitting them would make Save
  remove membership via `sync_post_group_members`.

- Use i18n keys for every new UI string in both `en.json` and `el.json`; no hardcoded text.

- Run `make fmt-sql`; never hand-format SQL.
