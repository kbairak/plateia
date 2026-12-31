# Plan: Moderation Console for Reported Posts

## Assumptions

- **Lifetime vs open report counts.** `posts.report_count` stays the cumulative lifetime report
  count (existing tests depend on it). Auto-hide threshold, the Open reports filter, Keep
  eligibility, Needs review and open-report counts use reports in the post's current unresolved
  `report_cycles` row. "Most reported" sort and the detail reason breakdown use lifetime reports.

- **Fresh cycles are lazy.** Keep and Remove resolve the current open cycle. Restore leaves old
  cycles resolved. A new `report_cycles` row is created by the report-insert trigger only when the
  next report arrives. This satisfies "fresh cycle / old reports do not reopen" without creating
  empty cycles.

- **Moderator actor privacy.** `posts` stores only `moderator_removed_at` (needed for author My
  posts label). The acting moderator is stored only in the private `moderation_audit_events` row,
  because authors can directly select their own `posts` rows. No `moderator_removed_by` column is
  added to `posts`.

- **Restore and lifecycle.** Restore clears moderator removal only. Lifecycle stays independent:
  restoring an unexpired `closed` post leaves it `closed`; an unexpired `open` post becomes
  publicly visible. Expired posts (status `expired` or `expires_at <= now()`) cannot be restored.

- **Moderation state precedence.** `removed` if `moderator_removed_at IS NOT NULL`; otherwise
  `auto_hidden` if `hidden_at IS NOT NULL`; otherwise `visible`. Remove clears `hidden_at` so
  restoring cannot resurrect an old report auto-hide.

- **Pagination mechanism.** Server pagination is keyset cursor pagination with a `Load more`
  control, matching `get_deck`/`get_interested`, not numbered pages.

- **Preset + filters.** The Needs review preset forces open-report filtering and urgency ordering;
  moderation state, lifecycle and search still combine with it. Open-reports toggle and sort are
  disabled while the preset is active. Clearing the preset sends no preset and uses the explicit
  filters/sort.

- **Restore audit cycle.** Remove and Keep audit rows include the affected cycle id when present.
  Restore audit rows use `NULL` cycle id.

- **No moderator-management UI.** The first moderator row is inserted manually in SQL as designed;
  E2E local helper may insert one with the service-role client.

## Codebase Context

- Database schema and RPCs live in `app/supabase/migrations/0001_init.sql` (consolidated final
  state) plus additive migrations `0002`–`0007`. **Never edit applied migrations.** Add
  `app/supabase/migrations/0008_moderation.sql` and format it with `make fmt-sql`; do not
  hand-format SQL.

- Existing RPC pattern: `SECURITY DEFINER`, pinned `SET search_path = public, extensions, pg_temp`,
  `auth.uid()` checks, `REVOKE ALL ... FROM public, anon`, `GRANT EXECUTE ... TO authenticated`.
  Return-type changes require `DROP FUNCTION` then `CREATE FUNCTION` plus re-grant
  (`0007_profile_locale.sql` is the example).

- Existing visibility checks use `status = 'open'`, `expires_at > now()`, `hidden_at IS NULL`.
  These must additionally exclude `moderator_removed_at IS NOT NULL` where public discovery/new
  interactions are blocked. Report auto-hide remains `hidden_at`; do not overload it for moderator
  removal.

- Client RPC wrapper is `app/src/lib/api.ts` (`rpc`, `ApiError`, `toPage`, `PAGE_SIZE`). Types are
  in `app/src/lib/types.ts`; pure reusable UI logic lives in `app/src/lib/domain/*`.

- Routing is in `app/src/app/router.tsx`; the protected `Outlet` can render a standalone route
  sibling to `AppLayout`. `NotFound` (`app/src/pages/NotFound.tsx`) is the 404 experience to reuse.

- UI copy must be in `app/src/i18n/locales/en.json` and `el.json` and read through `t(...)`;
  `app/src/lib/i18n/noHardcodedText.test.ts` scans `pages/` and `components/`. Tests use Vitest
  (jsdom tests opt in via `// @vitest-environment jsdom`), pgTAP in `app/supabase/tests/`, and
  Playwright in `app/e2e/`.

- Existing pgTAP tests insert directly into `public.reports` (for example `003_chat_safety.sql`)
  without `cycle_id`; the new report trigger must assign a cycle automatically so those tests keep
  passing.

## Phases

### Phase 1 — Database schema, report-cycle engine, moderation RPCs, surface guards

> Prerequisite: none

Create one additive migration `app/supabase/migrations/0008_moderation.sql` (and format with
`make fmt-sql`). Do not modify `0001`–`0007`.

1. **Add private moderation tables** (RLS enabled, **no RLS policies**, explicit
   `REVOKE ALL ON TABLE ... FROM public, anon, authenticated`):
   - `public.moderators(user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE, created_at timestamptz NOT NULL DEFAULT now())`.

   - `public.report_cycles(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), post_id uuid NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE, opened_at timestamptz NOT NULL DEFAULT now(), resolved_at timestamptz, resolution text CHECK (resolution IN ('kept','removed')), resolved_by uuid REFERENCES auth.users(id) ON DELETE SET NULL, CONSTRAINT report_cycles_resolution_pair CHECK ((resolved_at IS NULL) = (resolution IS NULL)))`.
     Add
     `CREATE UNIQUE INDEX report_cycles_one_open_per_post ON public.report_cycles(post_id) WHERE resolved_at IS NULL;`
     and `CREATE INDEX report_cycles_post_idx ON public.report_cycles(post_id, opened_at DESC);`.

   - `public.moderation_audit_events(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL, post_id uuid NOT NULL REFERENCES public.posts(id) ON DELETE CASCADE, action text NOT NULL CHECK (action IN ('keep','remove','restore')), cycle_id uuid REFERENCES public.report_cycles(id) ON DELETE SET NULL, created_at timestamptz NOT NULL DEFAULT now())`.
     Add index on `(post_id, created_at)`. No UPDATE/DELETE RPCs; private table is append-only from
     the app.

   - Grant service-role use only if needed for local E2E helper; never grant these tables to
     `authenticated`/`anon`.

2. **Add post/report state columns and backfill cycles**:
   - `ALTER TABLE public.posts ADD COLUMN IF NOT EXISTS moderator_removed_at timestamptz;` plus a
     partial index
     `posts_moderator_removed_idx ON public.posts(moderator_removed_at) WHERE moderator_removed_at IS NOT NULL`
     if useful.

   - `ALTER TABLE public.reports ADD COLUMN IF NOT EXISTS cycle_id uuid REFERENCES public.report_cycles(id) ON DELETE CASCADE;`

   - Backfill exactly once:
     `INSERT INTO public.report_cycles(post_id, opened_at) SELECT post_id, min(created_at) FROM public.reports GROUP BY post_id ON CONFLICT DO NOTHING;`
     then
     `UPDATE public.reports r SET cycle_id = c.id FROM public.report_cycles c WHERE c.post_id = r.post_id AND r.cycle_id IS NULL;`
     then `ALTER TABLE public.reports ALTER COLUMN cycle_id SET NOT NULL;`.

   - Preserve existing `reports` unique constraint `(reporter_id, post_id)` unchanged. Preserve
     existing `posts.hidden_at` values so existing auto-hidden posts stay hidden/reviewable.

3. **Replace report triggers** in the same migration:
   - Add `public.tg_report_assign_cycle()` as `SECURITY DEFINER`, pinned search path. Before
     insert: lock the post row (`SELECT 1 FROM public.posts WHERE id = NEW.post_id FOR UPDATE`),
     and if `NEW.cycle_id IS NULL`, find the latest `report_cycles` row for `NEW.post_id` with
     `resolved_at IS NULL`; if none, insert `(post_id, opened_at = now())` returning id. Set
     `NEW.cycle_id`. This lock serializes reports per post and makes direct inserts in existing
     pgTAP tests work without specifying a cycle.

   - Replace `public.tg_report_count()` (AFTER INSERT on `public.reports`): count reports for
     `NEW.post_id` where `cycle_id = NEW.cycle_id` into a local `v_open_count`; update
     `posts SET report_count = report_count + 1, hidden_at = CASE WHEN v_open_count >= 3 AND moderator_removed_at IS NULL THEN COALESCE(hidden_at, now()) ELSE hidden_at END WHERE id = NEW.post_id`.
     Do not reset cumulative `report_count`.

   - Drop the old `reports_count` trigger and recreate: `reports_assign_cycle` BEFORE INSERT
     `FOR EACH ROW EXECUTE FUNCTION public.tg_report_assign_cycle();` `reports_count` AFTER INSERT
     `FOR EACH ROW EXECUTE FUNCTION public.tg_report_count();`

   - Revoke execute on trigger functions from `public, anon, authenticated`.

4. **Add access helper and moderation RPCs**:
   - Internal `public._require_moderator() RETURNS uuid`: raise `not_authenticated` (`28000`) if
     `auth.uid() IS NULL`; raise `not_moderator` (`42501`) if no `public.moderators` row for
     caller; return uid. Revoke execute from public/anon/authenticated.

   - `public.get_moderation_access() RETURNS boolean` (`SECURITY DEFINER`, stable, pinned path):
     returns whether `auth.uid()` is in `public.moderators`; returns false when unauthenticated
     instead of raising. Revoke public/anon, grant authenticated.

   - `public.get_moderation_posts(p_preset text DEFAULT NULL, p_moderation_state text DEFAULT NULL, p_lifecycle text DEFAULT NULL, p_open_reports boolean DEFAULT NULL, p_search text DEFAULT NULL, p_sort text DEFAULT NULL, p_limit integer DEFAULT NULL, p_cursor text DEFAULT NULL)`
     returning
     `TABLE(post_id uuid, post_text text, author_handle text, area_label text, is_remote boolean, lang text, nsfw boolean, status public.post_status, moderation_state text, report_count integer, open_report_count integer, oldest_open_report_at timestamptz, created_at timestamptz, expires_at timestamptz, updated_at timestamptz, hidden_at timestamptz, moderator_removed_at timestamptz, row_cursor text)`.
     - Call `_require_moderator()` first. Validate optional enum params; null/empty means any.
       Allowed: `p_preset = 'needs_review'`,
       `p_moderation_state IN ('visible','auto_hidden','removed')`,
       `p_lifecycle IN ('open','closed','expired')`,
       `p_sort IN ('newest','oldest','most_reported')` (default `newest`); invalid values raise
       `invalid_filter` (`22023`). Clamp `p_limit` 1..100, default 20.

     - Join `posts p LEFT JOIN profiles au ON au.id = p.author_id`; compute `open_report_count` and
       `oldest_open_report_at` from reports in the post's current unresolved cycle
       (`report_cycles.resolved_at IS NULL`), and moderation state with removed > auto_hidden >
       visible precedence. Never select location columns.

     - Apply filters independently: moderation state; lifecycle/status; `p_open_reports = true`
       requires `open_report_count > 0`; trimmed non-empty search matches case-insensitive
       substring of post text, author handle, or `p.id::text` via
       `position(lower(q) in lower(...)) > 0` (avoids wildcard escaping); preset also requires open
       reports.

     - Ordering/keyset cursor, all ascending tuples like `get_deck`
       (`string_to_array(p_cursor,'|')`): Needs review preset key
       `(CASE WHEN hidden_at IS NOT NULL THEN 0 ELSE 1 END, extract(epoch from oldest_open_report_at), post_id)`;
       `newest` key `(-extract(epoch from created_at), post_id)`; `oldest` key
       `(extract(epoch from created_at), post_id)`; `most_reported` key
       `(-report_count, -extract(epoch from created_at), post_id)`. Emit
       `row_cursor = format(...)`. Ignore `p_sort` when preset is active.

   - `public.get_moderation_post(p_post_id uuid)` returning the same row columns as the list
     (without `row_cursor`) plus `report_reason_counts jsonb`; check `_require_moderator()`.
     Aggregate lifetime reports grouped by `reason` into `[{"reason": ..., "count": ...}]` ordered
     by count desc then reason; never return `reporter_id`, emails, coordinates or moderator actor.
     Return zero rows if post missing.

   - `public.moderate_post(p_post_id uuid, p_action text, p_expected_updated_at timestamptz) RETURNS void`:
     check `_require_moderator()` first. Require `p_action IN ('keep','remove','restore')` else
     `invalid_state`. `SELECT ... FROM posts WHERE id = p_post_id FOR UPDATE`; missing ->
     `post_not_found` (`P0002`). Compare `v_post.updated_at IS DISTINCT FROM p_expected_updated_at`
     (or null expected) -> raise `stale_state`. Then branch:
     - `remove`: reject if already `moderator_removed_at IS NOT NULL` (`invalid_state`). Lock
       unresolved `report_cycles` row if any; if present update
       `resolved_at = now(), resolution = 'removed', resolved_by = v_uid`. Update post
       `moderator_removed_at = now(), hidden_at = NULL`. Insert audit
       `(v_uid, p_post_id, 'remove', v_cycle_id)`.

     - `keep`: reject if `moderator_removed_at IS NOT NULL` (`invalid_state`). Lock unresolved
       cycle and require it has at least one report, else `invalid_state`. Update cycle
       `resolved_at = now(), resolution = 'kept', resolved_by = v_uid`. Update post
       `hidden_at = NULL` (lifecycle untouched). Insert audit
       `(v_uid, p_post_id, 'keep', v_cycle_id)`.

     - `restore`: require `moderator_removed_at IS NOT NULL` and `status <> 'expired'` and
       `expires_at > now()`, else `invalid_state`. Update post
       `moderator_removed_at = NULL, hidden_at = NULL`. Insert audit
       `(v_uid, p_post_id, 'restore', NULL)`.

     - All cycle/post updates and the audit insert are in this one function transaction so a failed
       audit insert rolls back state. Rely on `posts_set_updated_at` trigger to bump `updated_at`;
       next action sees new `updated_at`.

   - Explicitly `REVOKE ALL ON FUNCTION ... FROM public, anon` and
     `GRANT EXECUTE ... TO authenticated` for `get_moderation_access`, `get_moderation_posts`,
     `get_moderation_post`, `moderate_post`.

5. **Update existing database behavior** in the same migration with `CREATE OR REPLACE` (preserve
   signatures/grants):
   - `get_deck`: add `AND p.moderator_removed_at IS NULL` to WHERE.

   - `get_interested` and `count_my_interested`: add `AND p.moderator_removed_at IS NULL`.

   - `swipe_post` and `start_chat`: include `v_post.moderator_removed_at IS NOT NULL` in their
     unavailable/post_unavailable condition.

   - `report_post`: if target post has `moderator_removed_at IS NOT NULL`, raise `post_unavailable`
     (`P0001`); otherwise keep existing behavior/rate limit/conflict semantics.

   - Drop/recreate RLS policy `messages_insert_member` on `public.messages`: keep existing
     sender/participant/block checks and add
     `AND NOT EXISTS (SELECT 1 FROM public.posts p WHERE p.id = t.post_id AND p.moderator_removed_at IS NOT NULL)`
     inside the thread-participant `EXISTS`.

   - `get_thread`: return type changes, so `DROP FUNCTION IF EXISTS public.get_thread(uuid);` then
     create with columns
     `thread_id, post_id, post_excerpt, other_handle, blocked, post_removed boolean`;
     `post_removed` is
     `EXISTS (SELECT 1 FROM public.posts p WHERE p.id = t.post_id AND p.moderator_removed_at IS NOT NULL)`.
     Re-grant authenticated only. Do not alter `get_my_threads`; removed threads remain
     listed/readable through it.

### Phase 2A — Client contracts, API, pure moderation domain logic

> Prerequisite: Phase 1 complete

1. Update `app/src/lib/types.ts`:
   - Add `ModerationState = 'visible' | 'auto_hidden' | 'removed'`,
     `ModerationLifecycle = PostStatus`, `ModerationSort = 'newest' | 'oldest' | 'most_reported'`.

   - Add `ModerationListRow` matching `get_moderation_posts` return fields, and
     `ModerationPostDetail = ModerationListRow & { report_reason_counts: Array<{ reason: string; count: number }> }`.

   - Add `post_removed: boolean` to `ThreadDetail`; add `moderator_removed_at: string | null` to
     `MyPost`.

2. Update `app/src/lib/api.ts`:
   - Add `api.getModerationAccess(): Promise<boolean>` -> `rpc<boolean>('get_moderation_access')`.

   - Add `api.getModerationPosts(params)` using `rpc` and existing `toPage`/`PAGE_SIZE`; map
     camel-case filter fields to `p_*` args, return `Page<ModerationListRow>`. Include `limit` and
     `cursor`.

   - Add `api.getModerationPost(postId): Promise<ModerationPostDetail | null>` using `firstRow`.

   - Add `api.moderatePost(postId, action: 'keep'|'remove'|'restore', expectedUpdatedAt: string)`
     -> `rpc<void>('moderate_post', { p_post_id, p_action, p_expected_updated_at })`.

   - Change `getMyPosts` select string to include `moderator_removed_at`.

   - Add exported helper `isModerationDenied(error: unknown): boolean` checking `ApiError`
     message/code contains `not_moderator`.

3. Create `app/src/lib/domain/moderation.ts` with pure, unit-testable logic:
   - `ModerationFilters` interface and `DEFAULT_MODERATION_FILTERS` (`preset: true`,
     moderationState `'any'`, lifecycle `'any'`, openReportsOnly `false`, search `''`, sort
     `'newest'`).

   - `toModerationRpcParams(filters)` returning server args: preset `'needs_review' | null`, null
     for "any" values, trimmed search or null; when preset active omit/ignore sort/openReports.

   - `moderationFilterKey(filters)` for cursor/request race protection.

   - `moderationActionAvailability(post, nowMs)` returning `{ remove, keep, restore }` per design:
     Remove iff state != removed; Keep iff state != removed and open_report_count > 0; Restore iff
     state == removed and status != 'expired' and `expires_at > nowMs`.

4. Add `app/src/lib/domain/moderation.test.ts` covering default/preset filter payload mapping,
   clearing preset, combined filters, and the full action-availability matrix (visible+reports,
   visible no reports, auto-hidden+reports, removed unexpired, removed expired, removed closed
   unexpired). Run `cd app && npx vitest run src/lib/domain/moderation.test.ts`.

### Phase 2B — pgTAP database tests ⟳ runs in parallel with Phase 2A

> Prerequisite: Phase 1 complete (may start once migration exists; do not touch client files)

1. Create `app/supabase/tests/013_moderation.sql` as a `BEGIN; ... ROLLBACK;` pgTAP file (like
   existing tests, `SET local search_path = extensions, public`, explicit `plan(n)`).

2. Build deterministic extra fixtures inside the transaction using auth users/profiles/posts
   distinct from the seeded fixture. Cover:
   - Non-moderator: `get_moderation_access()` false;
     `get_moderation_posts`/`get_moderation_post`/`moderate_post` raise `not_moderator`; anon lacks
     execute privilege. Insert moderator row as superuser -> access true; delete row -> next call
     denied.

   - List/filter/search/sort/pagination: default preset requires open reports, puts auto-hidden
     first then oldest open report; clear preset returns all including removed/closed/expired;
     moderation state/lifecycle/open-reports/search by text/handle/id combine;
     newest/oldest/most_reported order; `limit` + `row_cursor` pages with no overlap/gaps.

   - Report cycles/auto-hide: 3 distinct reports hide post and open count is 3; Keep resolves
     cycle, clears `hidden_at`, writes audit with actor/cycle, old reports no longer count; 3 new
     distinct users hide again in a new cycle; a previously resolved reporter's `report_post` does
     not insert/count; duplicate reports do not double count.

   - Remove: closes open cycle, sets `moderator_removed_at`, clears `hidden_at`, writes audit;
     deck/interested/count/swipe/start_chat reject/exclude; existing thread remains readable via
     `get_my_threads`/`get_thread` with `post_removed = true`; direct message insert as
     authenticated is blocked by RLS; Restore unexpired clears removal; expired removed Restore
     raises `invalid_state`; Restore does not reopen old reports, next new report starts fresh
     cycle.

   - Concurrency/staleness: capture `updated_at`, perform one action, replay another action with
     old `p_expected_updated_at` -> `stale_state` and state remains first verdict; invalid
     transition (Keep with no open reports, Remove already removed) -> `invalid_state`.

   - Audit atomicity: temporarily create a failing BEFORE INSERT trigger on
     `public.moderation_audit_events` inside the transaction, assert `moderate_post` fails and
     post/cycle state is unchanged, then drop the trigger.

   - Privacy/grants: `get_moderation_posts`/`get_moderation_post` result definitions contain no
     `location`, `reporter`, or `email`; authenticated has no direct table privilege/RLS access to
     moderators/report_cycles/audit; moderation RPCs never expose reporter identity.

3. Run `make db-seed && make db-test` from repo root (existing `001`–`012` must still pass,
   especially `003_chat_safety.sql` direct report inserts).

### Phase 3A — Moderation console UI + route

> Prerequisite: Phase 2A complete

1. Add route in `app/src/app/router.tsx`: a direct child under `Protected` (sibling of
   `AppLayout`), `{ path: '/moderation', element: <Moderation /> }`. Keep it outside `AppLayout` so
   there is no mobile nav/FAB/header chrome. No navigation link anywhere.

2. Create `app/src/pages/Moderation.tsx` and small components under
   `app/src/components/moderation/` as needed (`ConfirmDialog`, `FilterBar`, `PostList`,
   `PostDetail`). Keep it desktop-first (`lg:grid-cols-[minmax(320px,420px)_1fr]`, stacked on small
   screens) and keyboard operable.
   - **Access gate:** on mount call `api.getModerationAccess()`. False or `isModerationDenied`
     error -> render `<NotFound />`; network/other failure -> error banner/retry. Loading ->
     `<Splash />`. Any later moderation API call returning `not_moderator`/`isModerationDenied`
     switches to `<NotFound />`. Revoked access must stop working on the next request.

   - **State/filters:** start with `DEFAULT_MODERATION_FILTERS` (Needs review preset on). Filter
     bar controls: Needs review toggle/chip; moderation state select/segmented
     (Any/Visible/Auto-hidden/Removed); lifecycle (Any/Open/Closed/Expired); Open reports only
     checkbox/toggle; search input (post text/handle/ID); sort select (Newest/Oldest/Most
     reported). While preset is active disable/ignore Open reports toggle and sort; moderation
     state/lifecycle/search still apply. Clearing preset sends no preset and shows all posts with
     current filters/sort. Debounce search ~250ms and key requests/cursors by `moderationFilterKey`
     so stale responses cannot overwrite newer filters.

   - **List/pagination:** call `api.getModerationPosts` with mapped params; render rows with post
     excerpt, author handle, lifecycle and moderation state text badges (not color-only), open
     report count, timestamps (area label/remote if useful). Use cursor `Load more` (disable while
     loading); reset list/cursor when filters change. Clicking a row loads
     `api.getModerationPost(post_id)` into detail pane.

   - **Detail:** show post text, author handle, lifecycle, moderation state, lifetime report reason
     counts/counts from `report_reason_counts`, created/expires/hidden/removed timestamps, area
     label or Remote. Never show coordinates/reporter info/emails/account moderation. Empty detail
     state when no selection.

   - **Actions:** derive availability from `moderationActionAvailability(detail, Date.now())`;
     render only available action buttons (Remove always for non-removed; Keep only open reports;
     Restore only removed+unexpired). All actions open an accessible confirmation dialog describing
     that action's effect (`role="dialog"`, `aria-modal`, focusable confirm/cancel, Escape closes,
     keyboard labels); no action fires until confirm. Pass `detail.updated_at` as expected
     timestamp.

   - **After action / errors:** no optimistic list/detail changes. Confirm button busy while
     pending. On success refresh detail and list (increment a refresh counter that refetches
     current filters page 1 and selected detail). On `stale_state`/`invalid_state` show a specific
     error banner ("post changed / action no longer valid; refreshed") and refresh detail+list. On
     `not_moderator` -> 404. On network/other error show error banner and leave state unchanged.

3. Add all new interface strings to both `app/src/i18n/locales/en.json` and `el.json` under
   `moderation.*` (filters, states, lifecycle, action labels, confirmation titles/bodies, messages,
   errors, empty/loading states, navigation/back if any). Never hardcode JSX text or user-facing
   attributes; use `t(...)`.

### Phase 3B — Removed-post author label and read-only chat UI ⟳ runs in parallel with Phase 3A

> Prerequisite: Phase 2A complete; do not edit `Moderation.tsx` or `router.tsx` files owned by
> Phase 3A

1. `app/src/pages/MyPosts.tsx`: show a text badge `t('myPosts.removedByModeration')` when
   `post.moderator_removed_at` is non-null (label “Removed by moderation.” / Greek equivalent). Do
   not label auto-hidden posts; `MyPost` has no auto-hide field. Keep existing status/close
   behavior otherwise.

2. `app/src/pages/ChatThread.tsx`: treat `detail.post_removed` like `detail.blocked` for write
   controls while keeping messages readable. Disable input and Send when
   `detail.blocked || detail.post_removed`; show a distinct banner for removed post
   (`t('chatThread.removedBanner')`) and a read-only placeholder when only removed
   (`t('chatThread.removedPlaceholder')`). Existing blocked banner/placeholder behavior stays when
   `detail.blocked`.

3. Add keys to both catalogs: `myPosts.removedByModeration`, `chatThread.removedBanner`,
   `chatThread.removedPlaceholder` (and Greek text).

### Phase 4 — Component tests, E2E, verification

> Prerequisite: Phase 3A and 3B complete; Phase 2B complete or running

1. Add JSX component tests:
   - `app/src/pages/Moderation.test.tsx` with `// @vitest-environment jsdom`, `initI18n('en')`,
     `@testing-library/react`/`user-event`, mocked `api` module. Cover: non-moderator sees
     `NotFound` and no moderation data; moderator opens with Needs review preset
     (`getModerationPosts` receives preset), clearing preset changes params, filters/search/sort
     combine; action availability buttons per state (visible+reports, removed unexpired, expired
     removed, auto-hidden); Remove/Keep/Restore requires confirmation before `moderatePost`;
     confirm passes `updated_at`; success refreshes detail/list; `stale_state` shows stale banner
     and refreshes without optimistic removal; `not_moderator` switches to 404.

   - `app/src/pages/MyPosts.test.tsx` with jsdom: mock `api.getMyPosts` with one
     `moderator_removed_at` post and one non-removed post; assert “Removed by moderation” appears
     only for the removed post (and not for unlabeled/auto-hidden rows). Wrap in `MemoryRouter` and
     initialize i18n.

   - Optionally add a small `ChatThread` jsdom test if needed to assert `post_removed` disables
     Send and shows banner; at minimum verify via E2E/pgTAP.

2. Add E2E helper in `app/e2e/helpers/auth.ts` (e.g. `createModeratorUser(tag)`): assert local
   Supabase, create confirmed user via service-role admin client, insert `{ user_id }` into
   `public.moderators` via admin client (service role), return email. Do not change existing helper
   return contracts used by other specs.

3. Add `app/e2e/moderation.spec.ts` (local Supabase, service-role helper): non-moderator opening
   `/moderation` sees existing 404 experience; moderator opens `/moderation` and sees default Needs
   review state; clears preset, searches by post text, selects post, confirms Remove -> state
   updates and list refreshes; author's `/posts/mine` shows “Removed by moderation”; moderator
   confirms Restore -> author label gone. Keep assertions resilient to en copy keys. Run
   `cd app && npx playwright test e2e/moderation.spec.ts` with local stack running.

4. Update `README.md` todo “Moderation review UI” to checked only if implementing docs update is
   desired; do not touch `CHECKLIST.md` unless infra/ops steps changed.

5. Run full verification commands from repo root:
   - `make fmt-sql` (format new SQL) then `make check` (ESLint, SQL format check, typecheck, Vitest
     including no-hardcoded-copy test and new unit/component tests).

   - `make db-seed && make db-test` (all pgTAP tests).

   - `make build`.

   - `cd app && npx playwright test e2e/moderation.spec.ts` (or `make e2e`).

## Testing Strategy

- **Unit/domain:** `app/src/lib/domain/moderation.test.ts` — Vitest, exact command
  `cd app && npx vitest run src/lib/domain/moderation.test.ts`. Covers filter/preset payload and
  action availability matrix.

- **Component:** `app/src/pages/Moderation.test.tsx` and `app/src/pages/MyPosts.test.tsx` —
  Vitest + jsdom + Testing Library, mock `api`. Covers route guard/404, preset/filter behavior,
  action validity, confirmation, stale/conflict refresh, revoked access, and author removed label.
  `cd app && npx vitest run src/pages/Moderation.test.tsx src/pages/MyPosts.test.tsx`.

- **Database/RLS/RPC:** `app/supabase/tests/013_moderation.sql` — pgTAP, run
  `make db-seed && make db-test`. Covers authorization/revocation, filters/search/sort/cursor
  pagination, report cycles/reporting uniqueness/re-hide, Keep/Remove/Restore state transitions,
  removed post visibility/interaction blocking/read-only thread RLS, audit atomicity, stale
  concurrent actions, and privacy/result columns. Existing `001`–`012` tests must pass unchanged.

- **E2E:** `app/e2e/moderation.spec.ts` — Playwright, run
  `cd app && npx playwright test e2e/moderation.spec.ts`. Covers non-mod 404, moderator console
  default/filter/selection/confirmation/Remove/Restore, and author My posts label.

- **Static/format:** `make check` (ESLint, `pg_format` check, typecheck, unit tests including
  `noHardcodedText.test.ts` and i18n catalog validation via build/script), `make build`.

## Success Criteria

- [ ] `/moderation` exists as a protected standalone route outside `AppLayout`; signed-in
      non-moderators see `NotFound` (including after revoked access), and unauthenticated
      navigation follows existing login guard.

- [ ] Every moderation read/action/access check is server-authorized by `public.moderators`; direct
      RPC calls by non-moderators/anon are denied, and revocation takes effect on the next request.

- [ ] Moderator list API/page supports all-posts browsing with combined moderation-state,
      lifecycle, open-reports, search (text/handle/post ID), sort filters and cursor pagination;
      default Needs review shows open-report posts with auto-hidden first then oldest open report;
      clearing preset exposes all posts.

- [ ] Detail response shows post content, author handle, lifecycle/moderation state, report reason
      counts, timestamps, area label and never returns coordinates, reporter identities, emails, or
      non-moderation account data.

- [ ] Keep requires open reports, resolves current cycle, clears report auto-hide, writes audit,
      and old reports stop counting; three new distinct reports can auto-hide again; same reporter
      cannot report the same post again in a later cycle.

- [ ] Remove soft-removes any non-removed post, closes its current report cycle, hides it from
      deck/interested/count/swipe/start_chat, freezes existing thread message inserts while reads
      remain, labels it in My posts, and writes audit atomically.

- [ ] Restore is available only for moderator-removed unexpired posts, clears removal, and expired
      removed posts are rejected with `invalid_state`.

- [ ] Remove/Keep/Restore confirmations are keyboard accessible and required; no optimistic
      updates; stale/concurrent actions (`stale_state`) and invalid states refresh the console with
      a clear message; audit insert failure rolls back post/cycle changes.

- [ ] Auto-hidden posts do not show the My posts removed label; closed/expired/removed states
      remain independent.

- [ ] `make check`, `make db-seed && make db-test`, `make build`, and moderation E2E pass.

## Gotchas

- **Do not edit `0001`–`0007`.** All schema/RPC/policy changes go into the new additive migration;
  `make fmt-sql` must own SQL formatting.

- **Existing pgTAP `003_chat_safety.sql` inserts into `reports` without `cycle_id`.** The BEFORE
  INSERT trigger must create/assign the open cycle when `cycle_id` is null, and the AFTER trigger
  must still hide at 3 reports and keep `report_count >= 3`.

- **Unique open cycle under concurrency.** Lock the post row in the BEFORE INSERT trigger (and
  `FOR UPDATE` in moderation actions) so concurrent reports/actions serialize; the partial unique
  index is a backstop, not the only guard.

- **Do not reset lifetime `posts.report_count`** on Keep/Remove unless rechecking existing tests;
  auto-hide threshold must count reports in the unresolved cycle only. `hidden_at` is auto-hide;
  `moderator_removed_at` is moderator removal. Remove clears `hidden_at`; Restore must not reopen
  old reports/cycles.

- **Return-type changes require DROP + CREATE + re-grant.** In particular `get_thread` adds
  `post_removed`; failure to drop first or re-grant breaks PostgREST/RPC access. Keep pinned
  `search_path`, `SECURITY DEFINER`, and explicit `REVOKE`/`GRANT` on every new function.

- **Privacy/grants:** new private tables must be RLS-enabled with no policies and explicitly
  revoked from `anon, authenticated, public` even though local Supabase auto-expose can grant
  tables. Never put actor in `posts` or reporter identity/email in moderation payloads. Moderation
  result definitions are asserted by pgTAP to contain no `location`/`reporter`/`email`.

- **RLS for messages:** blocking sends requires updating `messages_insert_member` policy, not only
  UI disable; existing reads must remain allowed. `get_my_threads` must continue listing the
  thread; only `get_thread` adds `post_removed`.

- **Stale actions rely on `updated_at`:** reports and moderation actions both update
  `posts.updated_at` through `posts_set_updated_at`; send the detail row's exact `updated_at` and
  refresh both detail/list after any conflict. Do not compare only client-side state.

- **Request race/cursor:** reset list/cursor on any filter/preset/search change; tag in-flight
  requests by `moderationFilterKey` so an old response cannot overwrite new filters or append wrong
  pages.

- **Copy:** every new string must exist in both `en.json` and `el.json` (valid ICU messages) and be
  accessed via `t()`; `noHardcodedText.test.ts` scans JSX text/attributes and `set*` error setters.
