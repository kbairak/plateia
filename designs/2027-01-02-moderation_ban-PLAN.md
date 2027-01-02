# Plan: Account Suspension and Ban Moderation

## Assumptions

- New additive migration is `app/supabase/migrations/0016_account_restrictions.sql`; no existing
  migration is edited and no report/user data is reset or backfilled.
- Private table `account_restrictions(user_id uuid PK references auth.users on delete cascade,
  kind text check in ('suspended','banned'), suspended_until timestamptz, updated_by uuid references
  auth.users on delete set null, updated_at timestamptz not null default now())` with check:
  suspended requires non-null `suspended_until`; banned requires null `suspended_until`.
- Server helper names:
  - `_account_standing_kind(p_user uuid) returns text`: active/suspended/banned, treating missing row
    or expired suspension as active; private/revoked.
  - `_is_account_active() returns boolean` (no args, checks `auth.uid()`): granted to authenticated for
    RLS policy use only.
  - `_assert_account_active() returns void`: raises `not_authenticated` (28000) when no JWT and
    `account_restricted` (P0001) when current standing is not active; revoked from clients, called by
    server-side RPCs.
  - `get_my_account_standing()` returns `(standing text, suspended_until timestamptz)`; allowed when
    restricted; granted authenticated.
- Action RPC names/errors:
  - `moderator_suspend_user(p_user_id uuid, p_days integer)` (`invalid_suspension_days`,
    `user_is_banned`, `cannot_restrict_self`, `moderator_target_forbidden`, `user_unavailable`,
    `user_not_report_linked`)
  - `moderator_lift_suspension(p_user_id uuid)` (`user_not_suspended`)
  - `moderator_ban_user(p_user_id uuid)` (`user_already_banned`)
  - `moderator_unban_user(p_user_id uuid)` (`user_not_banned`)
  - common auth/moderator errors: `not_authenticated`, `moderator_access_denied`,
    `account_restricted`.
- Moderation read payload adds top-level `target_user_id uuid`, `target_standing
  ('active'|'suspended'|'banned')`, `target_suspended_until timestamptz|null` to each cycle; UI uses
  these for account controls while preserving existing post/message controls.
- Full lockout uses one shared `_assert_account_active()` call in every normal authenticated RPC.
  `get_my_account_standing`, `delete_my_account`, trigger functions (`tg_*`), and maintenance
  `expire_posts` are exempt. `delete_my_account` remains allowed while restricted; background
  triggers/maintenance without end-user JWT are not checked.
- Blocked route is `/account-blocked` with localized screen; normal/moderation gates redirect
  restricted sessions there before onboarding/profile routing. Existing `/settings/blocked` remains
  the user-blocks screen.
- New normal-app catalog keys use `accountBlocked.*` plus shared existing settings delete/sign-out
  strings where appropriate; Greek translations added and app source + Greek pushed unreviewed to
  Transifex. Moderation controls/confirmation copy remain internal English under `src/moderation/`.
- Race tests use committed `dblink` fixture cleanup pattern from `025`/`027` with `host=db` and
  credentials.

## Codebase Context

- Current migrations end at `0015_message_moderation.sql`. `0013` defines private
  `moderation_actions` (action_type/shape constraints, cycle/post/message fields, actor FK null-on-
  delete) and reports/cycle resolution; `0014` defines post moderation helpers/actions, `get_my_posts`,
  and `get_moderation_report_cycles`; `0015` adds message moderation state/actions and message RLS
  helper pattern (`_is_message_moderation_hidden` granted for policy use).
- Authenticated client role currently has execute on public functions from `0001_init` and direct
  SELECT on public tables via RLS. Policies exist for `profiles`, `posts`, `swipes`, `threads`,
  `messages` (select/insert); `messages` select uses `_can_read_message` + hidden-message helper.
  `SECURITY DEFINER` RPCs bypass RLS, so all normal RPCs need explicit standing checks.
- Current authenticated RPC surface (from local DB):
  `_can_read_message`, `_can_read_thread`, `_can_send_message`, `_is_message_moderation_hidden`,
  `_is_thread_member`, `add_peer_to_post_group`, `block_user`, `close_post`, `close_thread`,
  `count_my_interested`, `count_unread_threads`, `create_post`, `delete_my_account`,
  `delete_push_subscription`, `discard_interested`, `ensure_post_group`, `expire_posts`, `get_deck`,
  `get_interested`, `get_moderation_report_cycles`, `get_my_blocks`, `get_my_posts`,
  `get_my_profile`, `get_my_threads`, `get_post_group_candidates`, `get_thread`,
  `get_thread_messages`, `leave_group`, `mark_thread_read`, `moderator_resolve_report_cycle`,
  `moderator_set_message_hidden`, `moderator_set_post_hidden`, `rejoin_group`, `reopen_thread`,
  `report_message`, `report_post`, `save_push_subscription`, `set_my_locale`, `set_post_nsfw`,
  `start_chat`, `swipe_post`, `sync_post_group_members`, `tg_set_updated_at`, `tg_swipe_count`,
  `unblock_user`, `undo_swipe`, `upsert_my_profile`. SQL-language functions include
  `_can_read_message`, `_can_read_thread`, `_is_message_moderation_hidden`, `_is_thread_member`,
  `count_my_interested`, `count_unread_threads`, `expire_posts`, `get_my_blocks`, `get_my_profile`.
- `AuthProvider.tsx` currently calls `api.getMyProfile()` after session validation and catches all
  errors to `profile = null`; router sends missing profile to onboarding. `api.ts` `rpc()` wraps
  Supabase errors as `ApiError(error.message, error.message)`; no global account-restricted event
  exists. `Login.tsx` redirects any session to `/deck`; `Protected`/`ModerationGate` guard profile and
  auth. `Settings.tsx` delete-account flow shows existing delete confirmation pattern.
- Moderation UI lives in `src/moderation/` with `ModerationConfirmDialog` action-kind switch,
  `ModerationCycleCard` actions/state display, `ModerationPage` confirmation/pending/error/refresh
  handling. `ModerationReportCycle` types in `src/lib/types.ts`; API moderation methods use
  `moderationRpc`.

## Phases

### Phase 1 — Schema, standing helpers, account action RPCs, and moderation payload

> Prerequisite: none

1. Create `app/supabase/migrations/0016_account_restrictions.sql`:
   - Create private `public.account_restrictions` table/check described in Assumptions; enable RLS,
     no policies, revoke all from `public, anon, authenticated`.
   - Extend `public.moderation_actions` with `target_user_id uuid` (no FK), index
     `(target_user_id, created_at)`, drop/recreate action-type and shape constraints to include
     `suspend_user`, `lift_suspension`, `ban_user`, `unban_user`. Account rows require
     `target_user_id` non-null and no cycle/post/message/resolution; existing post/message/cycle rows
     remain valid with `target_user_id` null. Keep actor FK `ON DELETE SET NULL`.
   - Add `_account_standing_kind(uuid)` private SQL helper and `_is_account_active()` SQL helper
     granted authenticated, plus `_assert_account_active()` plpgsql helper revoked from clients.
     Ensure `_account_standing_kind` evaluates `now()` on every call and treats expired suspension as
     active.
   - Add `get_my_account_standing()` allowed for restricted users; revoke public/anon, grant
     authenticated. Returns active/suspended/banned and non-null expiry only for active suspension.
   - Add private helper `_moderator_begin_account_action(p_user_id uuid)` (SECURITY DEFINER, revoked
     from clients) that: asserts active auth; checks allowlist; locks `auth.users` target row
     `FOR UPDATE`; rejects missing target (`user_unavailable`), self (`cannot_restrict_self`), current
     allowlisted target (`moderator_target_forbidden`); validates target is post author/message sender
     referenced by any report cycle (`user_not_report_linked`); locks restriction row `FOR UPDATE`;
     computes current standing/expiry and returns it.
   - Add `moderator_suspend_user`, `moderator_lift_suspension`, `moderator_ban_user`,
     `moderator_unban_user` using that helper, validating transitions/days per Assumptions, writing
     `account_restrictions` + atomic `moderation_actions` audit with result state
     (`standing`/`suspended_until` as applicable). `suspend` upsert replaces standing; `ban` clears
     suspension expiry; `lift`/`unban` delete restriction row; invalid/no-op transitions raise and
     write no audit. Revoke public/anon, grant authenticated.
   - Replace latest `get_moderation_report_cycles` (from `0015`) to add target user/standing fields:
     derive target user ID from post author/message sender, add top-level `target_user_id`,
     `target_standing`, `target_suspended_until` (null unless actively suspended) while preserving all
     existing payload/privacy/order/pagination fields.

2. Add `app/supabase/tests/028_account_restrictions.sql` transaction-isolated coverage:
   - Table/function privileges, anon/nonmod/revoked denial, restricted acting moderator denial,
     self/moderator target rejection, unknown/arbitrary/unlinked users rejected with no audit.
   - Suspend valid days (1 and 30), replace existing suspension, reject 0/31/noninteger/banned,
     ban active/suspended, reject duplicate ban/suspend when banned, lift only active suspension,
     unban only ban, unban never revives old suspension, expired suspension acts active, exact audit
     rows/actor/resulting state, no duplicate audits.
   - Target linkage via post report cycle and via message report cycle; closed/resolved cycles still
     eligible; restriction leaves posts/messages/threads/reports/cycles untouched.
   - `get_my_account_standing` exact active/suspended/banned/expiry; denial codes.
   - `moderation_actions` target_user_id retained after user deletion, restriction row cascades on
     user deletion, actor null on moderator deletion.

3. Add `app/supabase/tests/029_account_enforcement.sql` covering:
   - A restricted user cannot call each normal authenticated RPC category (profile read/write,
     post/deck/swipe/interested, thread/chat/message/report/block/push, moderation read/action) and
     gets `account_restricted`; `get_my_account_standing` and `delete_my_account` still work.
   - Direct RLS: restricted authenticated user reads no profile/post/swipe/thread/message rows and
     cannot insert messages; normal active users still see same data (restriction does not alter
     other users' visibility); suspended expiry lets next request succeed.
   - Background/trigger functions (`expire_posts`, trigger updates) still execute without JWT and
     are not blocked; restricted user RLS-backed message/thread realtime-equivalent reads return no
     rows.
   - Concurrency with committed `dblink` fixture: simultaneous suspend/ban/lift/unban serialize per
     target with one winning audit row; concurrent self/other action doesn't corrupt standing; cleanup
     fixtures.

### Phase 2A — Full standing enforcement across DB RPCs and RLS ⟳ runs in parallel with Phase 2B

> Prerequisite: Phase 1 complete

1. Replace all normal authenticated RPC functions with their latest definitions (extract from current
   database or latest migration files, never edit old migrations), adding
   `PERFORM public._assert_account_active();` / SQL `SELECT public._assert_account_active();` before
   any normal logic. Include all authenticated functions from Codebase Context except the explicit
   exemptions (`_account_standing_kind`, `_is_account_active`, `_assert_account_active`,
   `get_my_account_standing`, `delete_my_account`, `expire_posts`, trigger functions). In particular
   include all `get_*`, `create_*`, `update`/upsert/profile/locale, post/swipe/chat/thread/group,
   notification/block/report, and three existing moderation read/mutation RPCs
   (`get_moderation_report_cycles`, `moderator_resolve_report_cycle`,
   `moderator_set_post_hidden`, `moderator_set_message_hidden`).
   - Reapply explicit `REVOKE public, anon; GRANT authenticated` for every replaced/changed function.
   - For helper functions (`_can_read_message`, `_can_read_thread`, `_can_send_message`,
     `_is_thread_member`), add active check into their definition or ensure direct policies check
     `_is_account_active()` so restricted callers cannot read/send; do not change `_is_message_visible_to`
     recipient semantics in triggers except through active-caller policy wrappers.
   - Preserve all existing hidden-post/message, locking, race, privacy invariants while inserting the
     standing check; do not drop transaction-lock behavior.

2. Recreate RLS policies with active checks while preserving current predicates:
   - `profiles_select_own`: `auth.uid() = id AND public._is_account_active()`
   - `posts_select_own`: `auth.uid() = author_id AND public._is_account_active()`
   - `swipes_select_own`: `auth.uid() = user_id AND public._is_account_active()`
   - `threads_select_member`: `public._is_account_active() AND public._can_read_thread(id)`
   - `messages_select_member`: active + current `_can_read_message` + not hidden-message helper
   - `messages_insert_member`: active + sender auth + `_can_send_message(thread_id)`
   Do not alter normal user policies for active users.

3. Verify no normal authenticated RPC remains unguarded by querying function inventory after
   migration; document exemptions in SQL comments.

### Phase 2B — Client auth/standing routing and blocked screen ⟳ runs in parallel with Phase 2A

> Prerequisite: Phase 1 contract complete

1. Update `app/src/lib/types.ts`:
   - Add `AccountStanding = 'active' | 'suspended' | 'banned'` and
     `AccountStandingInfo { standing: AccountStanding; suspended_until: string | null }`.
   - Extend `ModerationReportCycleBase` with `target_user_id: string`, `target_standing:
     AccountStanding`, `target_suspended_until: string | null`.

2. Update `app/src/lib/api.ts`:
   - Add `isAccountRestrictedError` helper and dispatch `window` event
     `plateia:account-restricted` from `rpc()` when an error message/code indicates
     `account_restricted` (keep `ApiError` behavior; moderationRpc still normalizes
     `moderator_access_denied`).
   - Add `getMyAccountStanding(): Promise<AccountStandingInfo>` via
     `get_my_account_standing()`.
   - Add moderation account mutation methods (`suspendModerationUser(userId, days)`,
     `liftModerationSuspension(userId)`, `banModerationUser(userId)`,
     `unbanModerationUser(userId)`) using `moderationRpc`; normalize access denial as existing code.
   - Ensure public normal errors with `account_restricted` remain detectable; don't swallow them.

3. Update `app/src/app/AuthProvider.tsx`:
   - Add standing state (`AccountStandingInfo | null`) and `refreshStanding` action.
   - Initial session validation: after `getUser` confirms live session, call
     `api.getMyAccountStanding()` **before** `getMyProfile()`. If standing restricted, set standing
     and leave profile null; if active, fetch profile as today.
   - `refreshProfile` must not silently treat `account_restricted` as missing profile: when it sees
     restriction, fetch standing and set blocked state; other profile failures keep existing behavior.
   - Listen for `plateia:account-restricted` window event and trigger `refreshStanding`; handle
     standing fetch errors without routing restricted user to onboarding.
   - Expose `standing`/`refreshStanding` in context; local sign-out must always clear local Supabase
     session even if push cleanup fails (safe best-effort wrapper).

4. Add localized `app/src/pages/AccountBlocked.tsx` and route:
   - Displays suspended (with localized expiry timestamp) or banned state, expired/check state.
   - **Check access** calls `api.refreshStanding`/context refresh, shows loading/error while checking;
     active result returns normal app routing.
   - **Sign out** calls signOut; **Delete my account** uses existing Settings deletion pattern
     (confirmation Sheet, `api.deleteMyAccount`, sign-out/local cleanup, error state).
   - Add route `/account-blocked` outside `AppLayout`/Moderation with gate: loading Splash; no
     session -> `/login`; active/no restriction -> `/deck`; restricted -> blocked page.
   - Update `Protected` and `ModerationGate` in `router.tsx` to redirect restricted sessions to
     `/account-blocked` before profile/onboarding checks; never send restricted profile-null to
     onboarding. Keep active-user behavior unchanged.
   - Update `Login.tsx` if needed so logged-in restricted users reach `/account-blocked` through gate
     instead of looping `/login`/`/deck`.

5. Add `accountBlocked.*` English/Greek catalog keys (title suspended/banned, expiry, check access,
   checking, check error, sign out, delete account, delete title/body/button/error, status labels)
   while preserving all existing localized strings; moderation console strings stay internal English.

### Phase 3 — Moderation UI account controls

> Prerequisite: Phase 2A and Phase 2B complete

1. Update `app/src/moderation/ModerationConfirmDialog.tsx`:
   - Add action kinds `suspend-user`, `lift-suspension`, `ban-user`, `unban-user`.
   - Add optional duration dropdown support (`1–30` whole days, default 1, labeled internal English,
     required for suspend) while preserving existing confirmation/focus/Escape behavior.

2. Update `app/src/moderation/ModerationCycleCard.tsx`:
   - Display target standing/expiry from cycle payload (active/suspended until date/banned) and
     available account action controls on both post/message cycles:
     active -> Suspend account + Ban account; suspended -> Lift suspension + Ban account;
     banned -> Unban account.
   - Keep existing post/message hide/restore and cycle dismiss/actioned controls independent.
   - Disable controls while actions pending; include standing text not color-only.

3. Update `app/src/moderation/ModerationPage.tsx`:
   - Handle suspend/lift/ban/unban confirmation actions and duration state; call API methods; no
     optimistic updates; refresh inbox after success; inline action-specific errors for
     `invalid_suspension_days`, `user_is_banned`, `user_not_suspended`, `user_already_banned`,
     `user_not_banned`, `cannot_restrict_self`, `moderator_target_forbidden`,
     `user_not_report_linked`, `user_unavailable`, `account_restricted`; stale transition errors
     trigger refresh; moderator denial clears data and renders NotFound.
   - Update `ModerationPage.test.tsx` with duration dropdown/default, all transitions, pending/error/
     refresh/denial, standing labels, and existing tests staying green.

### Phase 4 — Tests, docs, localization push

> Prerequisite: Phases 2A, 2B, 3 complete

1. Update/add unit tests:
   - `AuthProvider` tests (if component test infrastructure appropriate): active vs restricted init
     standing-before-profile, account_restricted error handling, event-triggered refresh, sign-out
     cleanup failure still local signout.
   - `AccountBlocked` page tests for suspended/banned/expiry/Check access/sign-out/delete states and
     localized messages; route/gate tests as feasible.
   - Existing moderation component tests extended; `noHardcodedText` scans new localized page and
     moderation exclusions unaffected.

2. Extend Playwright E2E (e.g. `app/e2e/moderation.spec.ts` or new `account-restrictions.spec.ts`):
   - Seed moderator/reported author/reporter + report cycle; moderator suspends via open-cycle detail
     dropdown/confirm, sees current standing/expiry after refresh; restricted user session sees
     blocked screen before onboarding, Check access, sign-out, and delete-account confirmation path.
   - Ban/unban and lift controls; active user restores after lift; existing content still visible to
     other users while restricted user is locked out; open cycle remains.
   - Ensure current E2E suite still passes with no new banner/layout conflicts.

3. Update `README.md` moderation runbook with exact RPCs and Studio transaction-local claims:
   `moderator_suspend_user('<user-uuid>', 7)`, `moderator_lift_suspension`,
   `moderator_ban_user`, `moderator_unban_user`, `get_my_account_standing`, note raw table edits
   unsupported and blocked-user behavior.

4. Validate catalogs and push:
   - `make translations-validate` / `make check`.
   - Push app source (`./tx push --source --force plateia-app.app`) and Greek translations
     (`./tx push --translation --force --languages el plateia-app.app`) unreviewed.
   - No git commit/push.

## Testing Strategy

- SQL formatting: `make fmt-sql`, `make lint-sql`.
- DB: `make db-reset && make db-seed && make db-test`; new 028/029 plus all existing 001–027 must
  pass. Re-run `make db-test` with E2E-persistent rows to prove isolation.
- Unit/UI: `cd app && npx vitest run src/moderation/ModerationPage.test.tsx src/pages/...`; `make check`
  (ESLint, SQL format, typecheck, i18n validate, no-hardcoded-copy, all Vitest).
- E2E: `cd app && npx playwright test e2e/moderation.spec.ts e2e/account-restrictions.spec.ts`
  (actual file names created), then `make e2e` full suite.
- Build: `make build`; verify production build has no dev-only artifacts plus normal assets.
- Translation: validate then push source + Greek app resource unreviewed; no git commit/push.

## Success Criteria

- [ ] Additive `0016` migration creates private restriction state/helpers, extends moderation audit
      shape with retained target user ID/account actions, adds exact action RPCs, and preserves
      applied migrations/data.
- [ ] Moderator suspend/lift/ban/unban transitions, duration/target/linkage/allowlist/self/mod checks,
      expiry semantics, locking, atomic audit, and user-deletion retention pass pgTAP.
- [ ] Every normal authenticated RPC plus direct table/RLS/realtime reads deny restricted users with
      `account_restricted`/no rows; self-standing, account deletion, background triggers/maintenance
      remain functional.
- [ ] Restricted client sees localized blocked screen before onboarding, with standing/expiry, Check
      access, sign-out, and account deletion; mid-session restriction redirects on next denied response.
- [ ] Moderation inbox shows target standing/expiry and drives all account controls with required
      1–30 day suspend dropdown, confirmations, pending/error/refresh/NotFound behavior; existing
      post/message/cycle controls unchanged.
- [ ] Existing content/users/cycles are unchanged by account restriction; concurrent actions
      serialize without duplicate audits.
- [ ] New blocked-screen strings exist in English/Greek and app source + Greek translations pushed
      unreviewed to Transifex; moderation strings stay internal English.
- [ ] `make fmt-sql`, `make lint-sql`, `make check`, `make db-seed && make db-test`, `make e2e`,
      `make build` pass; no git commit/push performed.

## Gotchas

- Do not rely on RLS for `SECURITY DEFINER` RPCs: explicitly assert active standing at the top of
  every normal authenticated RPC, including read-only RPCs and existing moderation RPCs. Background
  triggers (`tg_*`), `expire_posts` maintenance, `delete_my_account`, and self-standing are exempt;
  do not accidentally add auth checks to trigger functions.
- `_is_account_active()` must use `auth.uid()` no-arg form for RLS; `_account_standing_kind` remains
  private to avoid exposing arbitrary users' standing. Expired suspension must evaluate active on
  every request and action validation.
- Replace latest definitions from current migrations/DB; do not edit 0001–0015 or lose existing
  post/message moderation locks, hidden checks, pagination, privacy fields, or `get_thread` return
  shape when adding checks.
- Direct policies must cover profiles/posts/swipes/threads/messages select and message insert; update
  helper wrappers or policies consistently for realtime RLS reads. Do not change normal active users'
  visibility.
- AuthProvider must check standing before profile/onboarding and not convert account_restricted errors
  to missing profile. `get_my_account_standing` and delete-account must remain callable while
  restricted; sign-out must clear local session even if push cleanup RPCs fail.
- Blocked route must not loop with `Protected`/`ModerationGate` or Login; route restricted sessions to
  blocked screen and active sessions away from it.
- Account actions lock `auth.users`/restriction rows before transition validation; lock order must be
  consistent to prevent races/deadlocks. Ban must clear suspension expiry; lift expired suspension
  fails; unban never revives suspension; invalid/no-op actions write no audit.
- Target linkage checks any current or historical report cycle for post author/message sender, not
  only open cycles; reject self and allowlisted moderator targets before mutation. Do not expose target
  email or actor/audit data in moderation/client payloads.
- Moderation duration dropdown must be required for suspend, whole integer 1–30 default 1, and
  confirmations must state full lockout/content unchanged. No optimistic UI.
- Localization: new blocked-screen strings only in normal en/el catalogs; moderation UI copy internal
  English. Push source before Greek translation; use local `./tx` with `plateia-app.app`; no git
  commit/push.
