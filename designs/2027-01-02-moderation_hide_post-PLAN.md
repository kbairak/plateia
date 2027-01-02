# Plan: Report-cycle Moderation Actions

## Assumptions

- Post moderation state is stored in a private `post_moderation_state` side table keyed by
  `post_id` rather than new columns on `public.posts`. `authenticated` currently has table-wide
  `SELECT` on `posts`, so columns would expose moderator metadata to authors through direct
  PostgREST selects. The side table has no client privileges and is read only through
  `SECURITY DEFINER` RPCs.

- Existing localized `chats.postUnavailable` and `chatThread.postUnavailable` copy is reused for
  the hidden-post placeholder in normal thread surfaces by mapping hidden posts to
  `post_unavailable` and returning `post_excerpt = null`. The only new normal-app catalog key is
  `myPosts.removedByModeration` (`en` + `el`).

- `get_my_posts()` replaces the direct own-posts select so My Posts receives only a derived
  `moderation_hidden` boolean, never moderator actor/timestamp metadata.

- `get_thread` gains a trailing `post_moderation_hidden` boolean so an owner can manage
  group-member removals while additions are blocked; direct-chat/group UI continues using existing
  `post_unavailable` placeholder behavior.

- Error names: `moderator_access_denied`, `invalid_resolution`, `report_cycle_unavailable`,
  `report_cycle_already_resolved`, `post_unavailable`, `post_not_report_linked`,
  `post_already_hidden`, `post_not_hidden`, `invalid_hidden_state`.

- Moderation action audit schema: `action_type` (`resolve_cycle`/`hide_post`/`restore_post`),
  nullable `actor_id` (`ON DELETE SET NULL`), retained `cycle_id`/`post_id` UUIDs without FKs,
  nullable `resolution` (`dismissed`/`actioned`), required `resulting_state jsonb`, and
  `created_at`.

- Moderation UI confirmations/dialog errors are internal English strings under `src/moderation/`.

- Translation delivery: after adding the normal-app key to both catalogs and validating, push the
  app source resource and Greek (`el`) translations as unreviewed with `tx`; landing catalogs are
  unchanged.

- Concurrency proof uses a dedicated PostgreSQL `dblink` integration test with a committed,
  uniquely-named fixture cleaned up at test end because two sessions cannot see an uncommitted
  single-session pgTAP fixture.

## Codebase Context

- Existing moderation inbox: `0012_moderation_inbox.sql` (`get_moderation_report_cycles`),
  `app/src/moderation/*`, `app/src/lib/api.ts`/`types.ts`, and
  `app/supabase/tests/022_moderation_inbox.sql`. Moderator authorization is inline allowlist checks
  with `auth.uid()`, `SECURITY DEFINER`, pinned `search_path`, and explicit `REVOKE`/`GRANT` to
  `authenticated`.

- Report storage: `0010_reports.sql` defines `report_cycles`/`reports` and reporting RPCs. Latest
  read/write definitions that must be overridden rather than edited live in `0006_blocks.sql`
  (`get_deck`, `swipe_post`, `get_interested`, `count_my_interested`),
  `0007_soft_thread_participants.sql`, `0009_leave_close_reads.sql` (`get_thread`,
  `get_my_threads`, group RPCs, `start_chat`), and `0011_post_nsfw.sql`.

- `public.posts`/`public.messages` have direct participant/owner SELECT policies plus authenticated
  table reads; private moderation metadata must stay out of exposed table columns.
  `threads.post_id` is nullable on post deletion; existing thread list/detail placeholders use
  `post_unavailable` and null `post_excerpt`.

- Normal UI affected: `app/src/pages/MyPosts.tsx` (owner actions),
  `GroupSheet.tsx`/`ChatThread.tsx` (group owner management), `Chats.tsx` (thread placeholder),
  `app/src/lib/types.ts`.

- Hardcoded-copy test scans `src/app`, `src/components`, `src/pages` only; new normalization
  strings must be in catalogs, moderation strings stay in `src/moderation/`. E2E helper
  `createConfirmedUserAccount` already returns user IDs for local service-role fixture setup.

## Phases

### Phase 1 — Cycle-resolution migration and locking

> Prerequisite: none

1. Create `app/supabase/migrations/0013_moderation_cycle_resolution.sql`:
   - Clear existing report data for the accepted clean invariant:
     `DELETE FROM public.report_cycles;` (cascades reports). Do not edit applied migrations.

   - Extend `public.report_cycles` with
     `resolution text CHECK (resolution IN ('dismissed','actioned'))` and
     `resolved_by uuid REFERENCES auth.users(id) ON DELETE SET NULL`; add constraint
     `report_cycles_resolution_consistent` requiring:
     `(closed_at IS NULL AND resolution IS NULL AND resolved_by IS NULL)` OR
     `(closed_at IS NOT NULL AND resolution IS NOT NULL)`.

   - Create private append-only `public.moderation_actions`:
     `id uuid PK default gen_random_uuid()`,
     `action_type text NOT NULL CHECK IN ('resolve_cycle','hide_post','restore_post')`,
     `actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL`, `cycle_id uuid`, `post_id uuid`,
     `resolution text CHECK (resolution IN ('dismissed','actioned'))`,
     `resulting_state jsonb NOT NULL`, `created_at timestamptz NOT NULL DEFAULT now()`. Add shape
     check: `resolve_cycle` requires non-null `cycle_id` and `resolution`; hide/restore requires
     non-null `post_id`, null `cycle_id`, null `resolution`. Enable RLS, no policies, revoke all
     from `public, anon, authenticated`. Add indexes for `post_id` and `cycle_id` lookups.

   - Create `public.moderator_resolve_report_cycle(p_cycle_id uuid, p_outcome text) RETURNS void`:
     auth+allowlist check; validate outcome `dismissed`/`actioned` (`invalid_resolution`, `22023`);
     read cycle target IDs; reject missing cycle (`report_cycle_unavailable`, `P0001`); lock target
     row first (`posts FOR UPDATE` for post cycle, `messages FOR UPDATE` for message cycle); reject
     missing target (`report_cycle_unavailable`); lock cycle row `FOR UPDATE`; reject already
     closed (`report_cycle_already_resolved`, `P0001`); update
     `closed_at = now(), resolution = p_outcome, resolved_by = v_uid`; insert `moderation_actions`
     with action `resolve_cycle`, actor, cycle_id, post_id for post cycles (null for message
     cycles), resolution, and
     `resulting_state = jsonb_build_object('status','closed','resolution',p_outcome)`. Revoke
     public/anon execute; grant authenticated.

   - Replace `report_post` and `report_message` definitions from `0010_reports.sql`: lock the
     post/message target row `FOR UPDATE` before eligibility checks; reject hidden posts
     (`post_moderation_state` check present from migration 0014? Phase 1 standalone deployment
     cannot reference table before 0014—see step note below); select/lock the open cycle
     `FOR UPDATE` before creating/reusing; ensure a resolver-first race never inserts into a closed
     cycle. For Phase 1 migration independence, keep the target-locking/report-cycle locking
     changes here and add the hidden-post predicate only in migration 0014's replacement if needed;
     prefer a single final replacement in `0014` if cross-migration dependency is undesirable.

   - Ensure all function privileges explicitly
     `REVOKE ... FROM public, anon; GRANT ... TO authenticated`.

2. Update existing report tests for the strict resolution invariant:
   - `app/supabase/tests/020_reports.sql`: manual close test sets `resolution = 'dismissed'`
     alongside `closed_at`.

   - `app/supabase/tests/022_moderation_inbox.sql`: closed fixture insert includes `resolution`.

   - Add `app/supabase/tests/023_moderation_cycle_actions.sql` covering authorization, invalid
     outcome, post/message resolution outcomes, resolver/time/audit row, inbox omission, stale
     close rejection with no extra audit row, fresh cycle after close, and target unchanged.

### Phase 2A — Post-moderation schema and guards

> Prerequisite: Phase 1 complete

1. Create `app/supabase/migrations/0014_post_moderation.sql`:
   - Create
     `public.post_moderation_state(post_id uuid PRIMARY KEY REFERENCES public.posts(id) ON DELETE CASCADE, hidden_at timestamptz NOT NULL DEFAULT now(), hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL)`.
     Enable RLS, no policies, revoke all from `public, anon, authenticated`.

   - Create `public.moderator_set_post_hidden(p_post_id uuid, p_hidden boolean) RETURNS void`:
     auth+allowlist; reject null hidden (`invalid_hidden_state`, `22023`); lock post `FOR UPDATE`
     (missing -> `post_unavailable`); require at least one `report_cycles` row with `post_id`
     (`post_not_report_linked`); lock/check current state row; hide requires currently visible
     (`post_already_hidden`) then insert state with actor and audit `hide_post`; restore requires
     currently hidden (`post_not_hidden`) then delete state and audit `restore_post`. Audit
     `resulting_state` is `{"moderation_hidden":true|false}`, post_id set, cycle_id/resolution
     null. No cycle changes. Revoke public/anon; grant authenticated.

   - Replace `get_moderation_report_cycles` to add `moderation_hidden` boolean inside the post JSON
     (`EXISTS` on `post_moderation_state`), keeping existing payload/privacy/order/pagination.

   - Replace latest definitions of normal RPCs adding hidden guards without changing unrelated
     behavior:
     - `get_deck`, `get_interested`, `count_my_interested`: exclude rows with hidden state.

     - `swipe_post`: lock post `FOR UPDATE` and reject hidden as `post_unavailable`.

     - `start_chat`: lock post `FOR UPDATE`, reject hidden as `post_unavailable`.

     - `report_post`, `report_message`: final locked versions with hidden-post rejection on
       `report_post` and cycle `FOR UPDATE` locks from Phase 1.

     - `get_my_threads`: hidden post -> null `post_excerpt`, `post_unavailable = true`.

     - `get_thread`: add trailing `post_moderation_hidden boolean`; hidden ->
       `post_unavailable = true`, null `post_excerpt`, `can_add_to_group = false`; keep existing
       blocked-author behavior. Drop/recreate the function because return type changes; reapply
       privileges.

     - `sync_post_group_members`: hidden post blocks creating a group or additions, but removals/no
       additions still succeed (mirror existing closed-post branches, post is already locked).

     - `add_peer_to_post_group`: hidden rejects as `post_unavailable`.

     - `ensure_post_group`: hidden rejects creating a new group if none exists; returns an existing
       group unchanged.

     - `close_post`, `set_post_nsfw`: reject hidden posts via the existing failure errors.

   - Add `public.get_my_posts()` returning the `MyPost` columns plus derived `moderation_hidden`
     boolean for `auth.uid()` ordered `created_at DESC`; auth check, security definer, grant
     authenticated, revoke public/anon. Update API `getMyPosts()` to call this RPC.

   - Replace `get_moderation_report_cycles` after state table exists (single final definition
     only).

   - Update privileges on every replaced function (`REVOKE public, anon; GRANT authenticated`).

2. Add `app/supabase/tests/024_post_moderation.sql` covering:
   - Function/table privileges, unauth/nonmod/revoked denial, unlinked/wrong-target post rejection.

   - Hide linked open/closed/expired post; state + actor + audit; lifecycle/expiry/swipes/threads/
     messages/cycles unchanged; inbox still returns open cycle + original text +
     `moderation_hidden`.

   - Duplicate hide/restore rejection with no duplicate audit; restore clears hidden state and
     audit.

   - Hidden effects: deck/interested/counts omit post; swipe/start_chat/report_post reject hidden;
     `close_post`/`set_post_nsfw` reject hidden; group creation/addition reject hidden while member
     removals and existing chat message sends still work; thread/detail placeholders and My Posts
     RPC.

   - Restore after resolved cycle via same RPC; post deletion cascades state but audit retains IDs;
     moderator deletion nulls audit actor while row remains.

   - Update existing tests only where strict state/resolution expectations changed.

3. Add `app/supabase/tests/025_moderation_races.sql` using `dblink`:
   - Committed unique fixture (cleaned at end) with post, reporter, moderator allowlist, cycle.

   - Connection A holds resolver transaction; connection B asynchronously calls `report_post`;
     assert B waits on a lock, commit A, then assert B created a fresh open cycle with its report
     and no report landed in the closed cycle. Also cover hide-vs-swipe/start_chat or
     resolve-vs-message reporter ordering if practical; clean fixture via connection(s).

### Phase 2B — Normal-app UI and localization ⟳ runs in parallel with Phase 3A after Phase 2A API contract

> Prerequisite: Phase 2A complete

1. Update `app/src/lib/types.ts`:
   - `MyPost`: add `moderation_hidden: boolean`.

   - `ThreadDetail`: add `post_moderation_hidden: boolean`.

   - `ModerationPostTarget`: add `moderation_hidden: boolean`.

2. Update `app/src/lib/api.ts`:
   - `getMyPosts` calls `rpc<MyPost[]>('get_my_posts')`.

   - Add moderation action methods accepting cycle ID/outcome and post ID/hidden boolean; normalize
     moderator denial to `ApiError('moderator_access_denied')` like the read method.

3. Update `app/src/pages/MyPosts.tsx`:
   - When `post.moderation_hidden`, show localized `t('myPosts.removedByModeration')` label; do not
     render Close, NSFW, or Group chat creation controls; retain Open chats and text/status
     display.

4. Update `app/src/components/GroupSheet.tsx` and `app/src/pages/ChatThread.tsx`:
   - Pass `allowAdd={!detail.post_moderation_hidden}` to GroupSheet; when false show only existing
     group members (removals remain possible; no addition controls). Keep existing placeholder text
     for `post_unavailable`; ensure group Manage button remains for removals but additions
     disabled.

   - Ensure Chats/ChatThread already render existing `postUnavailable` strings when server returns
     `post_unavailable`/null excerpt; add/adjust tests only if needed.

5. Add `myPosts.removedByModeration` to `app/src/i18n/locales/en.json` (`Removed by moderation`)
   and `app/src/i18n/locales/el.json` (`Αφαιρέθηκε από τη διαχείριση`). Validate catalogs; later
   push source + Greek translation unreviewed to Transifex app resource (see Testing).

### Phase 3A — Moderation UI actions and confirmations ⟳ runs in parallel with Phase 2B

> Prerequisite: Phase 2A complete

1. Extend `app/src/moderation/ModerationCycleCard.tsx`:
   - Show post moderation visibility in post details (`Visible` / `Hidden by moderation`) and a
     clear non-color-only hidden badge for post targets.

   - Add post-cycle `Hide post` or `Restore post` according to `cycle.post.moderation_hidden`, plus
     `Dismiss reports` and `Mark actioned` for every open cycle. Message cycles have no post
     action.

   - Buttons disabled while an action is pending. Add event callbacks for confirm requests instead
     of mutating directly.

2. Add internal `app/src/moderation/ModerationConfirmDialog.tsx` (or equivalent in moderation
   area):
   - Accessible modal confirmation for Hide/Restore/Dismiss/Mark actioned with action-specific
     description; Confirm/Cancel, pending disabled state, Escape/Cancel when not busy, focus
     management, inline action error (`role="alert"`), internal English strings only.

3. Extend `app/src/moderation/ModerationPage.tsx`:
   - Replace “Read-only triage view.” header copy; manage confirm target/action state and pending
     action state centrally. On confirm call API; no optimistic update. On success close dialog and
     refresh first page from server (cycle disappears after resolve; hide/restore refreshes state).

   - On moderator denial close/hide data and render NotFound. On action errors keep current data
     and show action-specific inline error; map
     already-resolved/already-hidden/not-hidden/unavailable/ generic messages. Refresh failure
     behavior remains as before.

   - Update `ModerationPage.test.tsx` and existing e2e moderation assertions for new allowed
     buttons and action flows; keep read-only/unavailable error state coverage.

### Phase 4 — E2E, Studio runbook, and Transifex push

> Prerequisite: Phases 2A, 2B, 3A complete

1. Update `app/e2e/moderation.spec.ts`:
   - Existing test: assert allowed action controls exist; remove blanket no-resolve/hide assertion.

   - Add real UI resolution flow (confirmation -> confirm -> cycle removed after refresh; cancel
     path).

   - Add Hide/Restore post flow through moderator UI with confirmation and state label; assert
     message cycle has no content-hide action and no account/email actions.

   - Add normal-user end-to-end test: hidden post disappears from Deck/list; existing chat shows
     localized placeholder and can still send; author My Posts shows “Removed by moderation” and
     hides Close/NSFW/Group chat controls while Open chats remains; restore returns visibility.

   - Keep unauthenticated/non-moderator/revoked tests and copy assertions.

2. Update `README.md` moderation runbook:
   - Document transaction-local moderator identity:
     `BEGIN; SET LOCAL ROLE authenticated; SET LOCAL request.jwt.claims = '{"sub":"<allowlisted-user-uuid>","role":"authenticated"}'; SELECT public.moderator_resolve_report_cycle('<cycle-uuid>','dismissed'); SELECT public.moderator_set_post_hidden('<post-uuid>', true); COMMIT;`
     (actual examples separately).

   - Note same RPCs used by UI/Studio, restoration after resolution via
     `moderator_set_post_hidden(..., false)`, raw report-cycle/post state updates are unsupported,
     and revocation rules.

3. Push translations to Transifex:
   - Run `make translations-validate` / `make check`.

   - Push app source (`npx tx push --source --force plateia-app.app` or equivalent existing script)
     and Greek translations unreviewed
     (`npx tx push --translation --force --languages el plateia-app.app`) using configured
     `TX_TOKEN`; verify command success and report. Do not commit/push git.

## Testing Strategy

- SQL formatting and checks: `make fmt-sql`, `make lint-sql`, `make check`.

- DB: `make db-reset && make db-seed && make db-test`; existing 020/022 updated for resolution
  fields; new 023/024/025 cover actions, hidden effects, and `dblink` race proof. Run
  `make db-test` again after E2E data exists to ensure isolation.

- Unit/UI: `cd app && npx vitest run src/moderation/ModerationPage.test.tsx`; `make check` runs all
  Vitest including hardcoded-copy and i18n validation. Add/adjust tests for MyPosts/GroupSheet only
  where existing unit infrastructure supports; E2E covers normal-app UI.

- E2E: `cd app && npx playwright test e2e/moderation.spec.ts`, then `make e2e` full suite (ensures
  existing reporting/chat/group behavior remains intact).

- Build: `make build`; verify `dist/_redirects` unchanged except moderation route.

- Translation push: run `tx push` source + Greek translation as above; no git commit/push.

## Success Criteria

- [ ] `0013`/`0014` migrations additive, applied cleanly after `0012`; report data cleared safely;
      strict cycle resolution invariant and private audit/post-state tables installed with RLS/no
      client grants.

- [ ] Resolve RPC works for post/message cycles, records close/resolver/outcome/action audit
      atomically, rejects nonmod/revoked/stale/unknown/invalid input, and preserves independence.

- [ ] Report/resolve lock ordering proven so reports cannot attach to just-closed cycles; fresh
      cycles work after close; hidden posts reject reports until restored.

- [ ] Hide/restore RPC works only for report-linked posts, preserves
      lifecycle/content/history/cycles, rejects stale transitions/unlinked targets, and audits
      atomically with retained IDs/actor null on deletion.

- [ ] Hidden posts excluded from deck/interested/counts; swipe/start-chat/report/group creation and
      additions rejected server-side; existing chats/message sends/group removals still work.

- [ ] `/moderation` exposes post visibility, enables Hide/Restore/Dismiss/Mark actioned with
      confirmations, pending states, inline errors, server refresh, no optimistic updates, and
      NotFound on revocation; message cycles have no hide action.

- [ ] Normal threads show localized `postUnavailable` placeholder and resume on restore; My Posts
      returns `moderation_hidden` via RPC, shows localized “Removed by moderation,” hides specified
      controls while retaining Open chats; new catalog key exists in en/el and is pushed to
      Transifex with Greek as unreviewed.

- [ ] Studio runbook documents transaction-local JWT RPC usage; no actor-parameter bypass; README
      accurate.

- [ ] `make fmt-sql`, `make lint-sql`, `make check`, `make db-seed && make db-test`, `make e2e`,
      and `make build` pass; no git commit/push performed.

## Gotchas

- Do not add moderation metadata columns to `public.posts`: authenticated has table-wide SELECT on
  posts, so an author could query moderator actor/timestamp directly. Keep `post_moderation_state`
  private and expose only derived booleans through RPCs.

- Do not edit migrations `0001`–`0012`; every replacement function must be copied from its latest
  defining migration with all behavior preserved plus guards/fields. Reapply explicit
  `REVOKE`/`GRANT` after replacements and after `DROP FUNCTION`/`get_thread` return-type change.

- Lock order is target-first, cycle-second everywhere: report_post locks post then cycle;
  report_message locks message then cycle; resolve locks the same target then cycle; hide/restore
  locks post; normal post write guards lock post before checking/writing. Re-read state after
  waiting for lock.

- `report_message` resolving locks the message row, not the linked post: post hide must not change
  message-cycle resolution/report behavior; message reports remain available while linked post
  hidden.

- Migration clears `report_cycles` (cascades reports) before adding the closed/resolution
  constraint; update existing test fixtures that directly insert/update closed cycles to satisfy
  the constraint.

- `get_thread` return type change requires drop/recreate; ensure tests and `ThreadDetail` type
  match trailing `post_moderation_hidden`; keep existing `can_add_to_group` false for
  blocked/hidden.

- Hidden post placeholder reuses existing `post_unavailable`/`postUnavailable` localized strings;
  do not add duplicate catalog keys. New key only `myPosts.removedByModeration` (en/el), validated
  before tx push; moderation dialog copy stays internal English outside catalogs.

- `insufficient`/`FOR UPDATE` cannot run in SQL-language functions or with aggregates; use PL/pgSQL
  target row locks and separate aggregate reads. Do not lock cycle before target.

- Group behavior: sync removals without additions must remain allowed while hidden; GroupSheet must
  show only existing in-group members when additions disallowed. `ensure_post_group` should return
  existing group but reject creating new hidden group.

- `moderation_actions` actor FK `ON DELETE SET NULL` requires actor FK nullable; do not add an
  append-only update-blocking trigger because FK nulling updates audit rows. Retained cycle/post
  IDs must not have FKs so target deletion does not cascade or block.

- Confirm dialog must not optimistic-update; after hide/restore refresh the same open row from
  server, after resolve refresh removes row. Pending disables duplicate submits; stale/action
  errors show inline and leave current data. Denial must clear moderation data and show existing
  NotFound.

- `get_my_posts()` must return only owner rows, same fields/order as old direct select plus derived
  boolean; revoke direct client table access not needed because existing RLS isolates own rows.

- `dblink` race test fixture is committed (separate connection visibility), use unique UUIDs and
  cleanup at end; avoid relying on uncommitted pgTAP fixture transaction.

- Translation push: source must be pushed before Greek translation; use app resource only
  (`plateia-app.app`); do not push landing; verify no secrets printed; leave changes uncommitted.
