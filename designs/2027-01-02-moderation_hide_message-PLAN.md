# Plan: Message Moderation Hide/Restore

## Assumptions

- Normal message history uses a new server-authorized RPC `get_thread_messages(p_thread_id uuid)`
  returning the same message fields plus `moderation_hidden boolean`; hidden rows return
  `body = NULL`, metadata/order retained, and the current 200-row bound. It uses the same
  `_is_message_visible_to` visibility rule as the current RLS policy, ordered by `created_at ASC, id ASC`.
- RLS `messages_select_member` continues to use `_can_read_message` but additionally excludes rows
  present in `message_moderation_state`; `messages_insert_member`/send behavior is unchanged.
- `moderation_actions` gains nullable retained `message_id uuid` (no FK), `hide_message`/
  `restore_message` action types, and updated shape constraints. Existing resolve/post rows remain
  valid. Message hide/restore rows have `message_id` non-null, `post_id`/`cycle_id`/`resolution` null.
- Message moderation error names: `invalid_hidden_state`, `message_unavailable`,
  `message_not_report_linked`, `message_already_hidden`, `message_not_hidden`, `moderator_access_denied`.
- `get_my_threads` gains trailing `last_message_moderation_hidden boolean` and suppresses
  `last_body` (null) when the latest message is hidden; no fallback to older messages.
- Normalization strings: `chats.messageRemoved` and `chatThread.messageRemoved` added to `en` and `el`
  (`el`: "Το μήνυμα αφαιρέθηκε" / "Το μήνυμα αφαιρέθηκε από τη διαχείριση"); push app source and Greek
  translations unreviewed to Transifex (`plateia-app.app`) after catalog validation.
- Message moderation UI keeps internal English copy under `src/moderation/`; no catalog keys for it.
- Race proof uses a committed `dblink` fixture cleaned at end, matching existing `025` pattern; no
  report-data reset/backfill in the migration.

## Codebase Context

- Moderation foundation: `app/supabase/migrations/0013_moderation_cycle_resolution.sql` defines
  `moderation_actions` and locked `report_message`/`moderator_resolve_report_cycle` message handling;
  `0014_post_moderation.sql` defines moderation inbox JSON, `get_my_threads`, `get_thread`, and
  post-moderation patterns to mirror. `moderation_actions` currently has action types
  `resolve_cycle`/`hide_post`/`restore_post`, `cycle_id`, `post_id`, `resolution`,
  `resulting_state` and a named `moderation_actions_shape` check.
- Normal message reads bypass RPCs: `app/src/lib/api.ts` `getMessages` directly selects
  `id, thread_id, sender_id, body, created_at` from `messages`; `ChatThread` renders raw `message.body`
  and attaches report buttons to non-mine messages; `messages_select_member` in `0006_blocks.sql` uses
  `_can_read_message(thread_id, created_at)` → latest `_is_message_visible_to` from `0008`.
- `get_my_threads` latest definition in `0014` computes `last_body` via a latest-message subquery and
  returns it to `Chats.tsx`; `ThreadSummary` lives in `app/src/lib/types.ts`.
- Moderation read RPC `/moderation` is `get_moderation_report_cycles` in `0014`; it returns message
  target/context JSON with original bodies and has `ModerationCycleCard.tsx` actions/confirm dialog
  plus `ModerationPage.tsx` central confirmation/error/refresh flow. Extend rather than replacing
  post/cycle action behavior.
- New migration must be additive after `0014`, format with `make fmt-sql`, and tests follow pgTAP
  transaction isolation (`023`/`024`) or committed dblink fixture cleanup (`025`).

## Phases

### Phase 1 — Message moderation schema, RLS, and RPCs

> Prerequisite: none

1. Create `app/supabase/migrations/0015_message_moderation.sql`:
   - Create private `public.message_moderation_state(message_id uuid PRIMARY KEY REFERENCES
     public.messages(id) ON DELETE CASCADE, hidden_at timestamptz NOT NULL DEFAULT now(),
     hidden_by uuid REFERENCES auth.users(id) ON DELETE SET NULL)`, enable RLS, no policies, revoke
     all from `public, anon, authenticated`.
   - Extend `public.moderation_actions` with `message_id uuid`, add index
     `(message_id, created_at)`. Drop/recreate `moderation_actions_action_type_check` (or current
     generated name) allowing `resolve_cycle`, `hide_post`, `restore_post`, `hide_message`,
     `restore_message`; drop/recreate `moderation_actions_shape`:
     resolve requires `cycle_id`+`resolution`; post actions require `post_id` non-null with
     `cycle_id/message_id/resolution` null; message actions require `message_id` non-null with
     `post_id/cycle_id/resolution` null. Existing rows must pass.
   - Create `public.moderator_set_message_hidden(p_message_id uuid, p_hidden boolean) RETURNS void`:
     auth/allowlist; reject null hidden (`invalid_hidden_state`, `22023`); lock message row
     `FOR UPDATE` (missing/unknown -> `message_unavailable`); require at least one `report_cycles`
     row with `message_id=p_message_id` else `message_not_report_linked`; lock/check state row;
     hide requires visible (`message_already_hidden`) then insert state with actor and audit
     `hide_message`/`message_id`/resulting `{"moderation_hidden":true}`; restore requires hidden
     (`message_not_hidden`) then delete state and audit `restore_message` with false. Do not alter
     message/thread/post/report rows. Revoke public/anon execute; grant authenticated.
   - Update `messages_select_member` policy to
     `USING (public._can_read_message(thread_id, created_at) AND NOT EXISTS (SELECT 1 FROM
     public.message_moderation_state mms WHERE mms.message_id = messages.id))`. Keep insert policy
     and message send eligibility unchanged.
   - Replace latest `report_message` from `0013`/`0014` to keep message `FOR UPDATE` and cycle
     `FOR UPDATE` locking and add hidden check after message lock/visibility:
     `OR EXISTS (SELECT 1 FROM public.message_moderation_state mms WHERE mms.message_id=p_message_id)`
     → `message_unavailable`.
   - Create `public.get_thread_messages(p_thread_id uuid)` `SECURITY DEFINER` returning
     `(id uuid, thread_id uuid, sender_id uuid, body text, created_at timestamptz,
     moderation_hidden boolean)`: auth check; select rows for thread where
     `public._is_message_visible_to(v_uid, m.thread_id, m.created_at)`, left join state, return
     null body when hidden, preserve chronological order and `LIMIT 200`. Revoke public/anon; grant
     authenticated. Ensure hidden rows are still returned as tombstones.
   - Replace latest `get_my_threads` from `0014` (drop/recreate because return type changes):
     add trailing `last_message_moderation_hidden boolean`; latest-message subquery returns null
     `last_body` when hidden and derived hidden boolean; all other columns/visibility/ordering
     unchanged. Reapply revoke/grant.
   - Replace latest `get_moderation_report_cycles` message JSON: add top-level
     `moderation_hidden` for target message and per-message `moderation_hidden` in context entries
     while keeping original bodies visible to moderators; preserve pagination/privacy.

2. Add pgTAP coverage:
   - Create `app/supabase/tests/026_message_moderation.sql` transaction-isolated fixture covering:
     table/function privileges, unauth/nonmod/revoked denial, unlinked/non-message/unknown/invalid
     targets, hide/restore on message linked to open/resolved/closed cycles, state/actor/audit rows,
     duplicate/stale rejection with no extra audit, message/thread/post/cycle unchanged, report_message
     rejection while hidden and fresh report/restore behavior, direct participant RLS cannot read
     hidden row/bodies, sender and other participant `get_thread_messages` get tombstones while
     moderator inbox gets original and hidden flags, `get_my_threads` hidden latest preview/body null
     vs older hidden message, restore reveals body, message deletion retains audit IDs and cascades
     state, moderator deletion nulls actor.
   - Create `app/supabase/tests/027_message_moderation_races.sql` using committed `dblink` fixture
     and cleanup: prove resolver-first reporter wait creates fresh cycle/no report in closed cycle,
     hide-first blocks report, reporter-first report remains before resolution, and hide/report
     locking serializes consistently; use host `db` credentials pattern from `025`.
   - Update existing pgTAP only where new return columns/fixtures require; existing 022–025 should
     remain green.

3. Run `make fmt-sql && make lint-sql`; apply locally via `cd app && npx supabase migration up` or
   `make db-reset && make db-seed` as appropriate.

### Phase 2A — Client message redaction contract ⟳ runs in parallel with Phase 2B

> Prerequisite: Phase 1 complete

1. Update `app/src/lib/types.ts`:
   - `Message.body: string | null`; add `Message.moderation_hidden: boolean`.
   - `ThreadSummary.last_message_moderation_hidden: boolean`.
   - `ModerationContextMessage.moderation_hidden: boolean`.
   - `ModerationMessageTarget.moderation_hidden: boolean`.

2. Update `app/src/lib/api.ts`:
   - `getMessages(threadId)` calls `moderationRpc`/`rpc<Message[]>('get_thread_messages', {
     p_thread_id: threadId })`.
   - `sendMessage` maps returned row to include `moderation_hidden: false` (new sent message is
     visible).
   - Add `setModerationMessageHidden(messageId, hidden)` calling
     `moderator_set_message_hidden` and normalizing moderator denial like existing moderation
     mutations.
   - Keep existing message insert/send behavior and return shape.

3. Update normal chat UI:
   - `app/src/pages/ChatThread.tsx`: render localized `t('chatThread.messageRemoved')` instead of
     body when `message.moderation_hidden`; keep mine/other alignment, sender labels, timestamps;
     use tombstone styling visually distinct from normal body; do not show report button for
     tombstoned messages; server still rejects reports.
   - `app/src/pages/Chats.tsx`: if `thread.last_message_moderation_hidden`, render localized
     `t('chats.messageRemoved')` in preview instead of body/fallback; preserve timestamp/order and
     existing post unavailable/blocked logic.
   - Use existing `Message` maps in ChatThread and Chats; ensure hidden body null never renders as
     blank/`null`.

4. Add catalog keys to `app/src/i18n/locales/en.json` and `el.json`:
   - `chatThread.messageRemoved`: `Message removed by moderation` /
     `Το μήνυμα αφαιρέθηκε από τη διαχείριση`
   - `chats.messageRemoved`: `Message removed` / `Το μήνυμα αφαιρέθηκε`
   Validate catalogs; later push source + Greek unreviewed to Transifex app resource.

### Phase 2B — Moderation inbox message actions ⟳ runs in parallel with Phase 2A

> Prerequisite: Phase 1 complete

1. Extend `app/src/moderation/ModerationConfirmDialog.tsx` `ModerationActionKind` with
   `hide-message` / `restore-message`; add internal English confirmation titles/descriptions/confirm
   labels for Message actions.

2. Update `app/src/moderation/ModerationCycleCard.tsx`:
   - Add message moderation state display (`Visible` / `Hidden by moderation`) for the target and
     mark any hidden context message with a clear text badge (not color-only).
   - Add post-cycle post action and message-cycle message action (`Hide message` / `Restore message`)
     alongside existing Dismiss/Mark actioned controls; context non-target messages have no action
     controls. Disable controls while pending. Pass action request callbacks.

3. Update `app/src/moderation/ModerationPage.tsx`:
   - Handle hide-message/restore-message confirm actions via API; no optimistic updates; refresh first
     page after success; map denial to NotFound clearing data; map `message_already_hidden`,
     `message_not_hidden`, `message_unavailable`, `message_not_report_linked` to inline action errors;
     stale transitions trigger refresh; preserve existing post/cycle behavior.
   - Update `app/src/moderation/ModerationPage.test.tsx` for message hide/restore confirmation,
     pending/state/refresh, error, denial, and message context hidden labels; keep existing tests.

### Phase 3 — E2E, docs, translations, and verification

> Prerequisite: Phases 2A and 2B complete

1. Update `app/e2e/moderation.spec.ts`:
   - Existing moderation tests account for message challenge controls (message row has Hide message,
     no post Hide/Restore).
   - Add end-to-end message hide/restore test with a thread whose reported target is latest:
     moderator confirms Hide message -> row shows hidden state and Restore control; participant chat
     shows localized tombstone with no original body/report button and chat list shows removed
     preview; participant can still send; moderator restores -> reload shows original body; no
     out-of-scope account/email actions.
   - Ensure hidden message report action unavailable and existing reporting tests remain green.

2. Update `README.md` moderation runbook with `moderator_set_message_hidden('<message-uuid>', TRUE/FALSE)`
   and note message hide/restore/audit/Studio transaction claims and raw-table unsupported.

3. Push translations:
   - Run `make translations-validate` / `make check`.
   - Push app source (`./tx push --source --force plateia-app.app` using configured token) and Greek
     translations unreviewed (`./tx push --translation --force --languages el plateia-app.app`).
   - Do not commit/push git.

## Testing Strategy

- SQL: `make fmt-sql`, `make lint-sql`; `make db-reset && make db-seed && make db-test` (or migration
  up then seed/test) covering 026/027 and all existing pgTAP (especially 022–025). Re-run `make
  db-test` with E2E-persistent data to verify isolation.
- Unit: `cd app && npx vitest run src/moderation/ModerationPage.test.tsx`; `make check` for lint,
  typecheck, i18n validation, no-hardcoded-copy, all Vitest.
- E2E: `cd app && npx playwright test e2e/moderation.spec.ts`, then `make e2e` full suite.
- Build: `make build`; verify production assets/redirects unaffected except expected.
- Translation: validate catalogs then tx source + Greek unreviewed push; no git commit/push.

## Success Criteria

- [ ] Additive `0015` migration applies cleanly after `0014`: private message state, extended audit
      shape, hidden RLS policy, locked report_message/resolve/hide behavior, tombstone-aware history
      RPC, hidden-latest `get_my_threads`, and moderation inbox hidden flags.
- [ ] Direct authenticated participant queries cannot read hidden message bodies; normal history RPC
      returns tombstones for sender and others while moderators retain original bodies.
- [ ] `moderator_set_message_hidden` checks auth/allowlist/linkage/transitions atomically, audits
      hide/restore with retained message IDs, survives deletion/mod deletion, and rejects stale/
      unlinked/nonmod calls without state/audit changes.
- [ ] Message report/resolve/hide races serialize via message-first locking and are proven by pgTAP
      dblink tests; hidden reports fail; fresh reports/restores work per rules.
- [ ] Chat history and chat-list UI never render hidden bodies; localized tombstones/removed previews
      render, report buttons are absent on tombstones, metadata/order/unread semantics remain intact,
      and existing sends remain allowed.
- [ ] Moderation inbox shows message hidden state/badges and Hide/Restore controls with confirmation,
      pending, inline error, NotFound denial, and server refresh behavior; context entries are not
      actionable; post/cycle behaviors remain unchanged.
- [ ] Studio README documents the same audited message RPC with transaction-local claims.
- [ ] New en/el strings validate and app source + Greek translations pushed unreviewed to Transifex;
      moderation UI strings stay internal English outside catalogs.
- [ ] `make fmt-sql`, `make lint-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and
      `make build` pass; no git commit/push.

## Gotchas

- Hard redaction requires both layers: RLS denial of direct hidden rows AND history RPC returning a
  tombstone/null body. Do not rely on UI filtering; sender is also denied original body.
- `get_thread_messages` must use `_is_message_visible_to` (latest behavior including left/frozen/group
  block rules) to match current raw select visibility; do not return all thread rows to unauthenticated
  or blocked/out-of-scope callers. Keep 200-row bound and chronological ordering.
- `get_my_threads` return type changes require `DROP FUNCTION`/recreate and privilege regrant; latest
  message subquery must suppress the hidden body and never fallback to an older body. Keep ordering,
  unread/read calculations, and frozen message timestamp rules unchanged.
- Extend moderation action check constraints carefully; existing `resolve_cycle`/post hide/restore
  rows must remain valid. Do not add an append-only update trigger because actor FK `SET NULL` needs
  updates; audit rows retain message_id without FK.
- Message lock order is message-first then cycle/state. `report_message`, resolution, and hide must
  all acquire the message target lock before revalidation; hide/restore locks state row after message.
- RLS policy expressions should reference `messages.id` correctly; keep insert policy/send helper
  unchanged. Direct `messages` INSERT returning body for newly sent messages remains visible.
- Moderation inbox message context currently includes target plus 5 before/5 after; add hidden flags
  without filtering out hidden context or dropping original moderator bodies. UI action buttons only
  for target message; context entries labels only.
- Tombstone styling should remain readable for mine/other bubbles and use text label (not color-only);
  hide report button for hidden messages; server error `message_unavailable` still maps in ReportSheet.
- Do not add realtime subscriptions for hidden-state updates; current raw `INSERT` subscriptions stay
  for new messages. Open screens update on next refetch/navigation.
- `get_thread_messages` and `get_my_threads` must not expose moderator actor/audit metadata; only
  derived hidden boolean/body null. Keep moderation original bodies only through moderator RPC.
- Use committed `dblink` + `host=db` fixture with cleanup for race tests; do not wrap in transaction
  that hides fixture from second session. Clean stale fixture IDs at start too.
- Translation push uses local `./tx` binary, not `npx tx`; source first, then Greek translations,
  only app resource. Do not commit/push git.
