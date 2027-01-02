# Plan: Read-only Open Reports Inbox

## Assumptions

- The read RPC follows the existing keyset RPC convention with optional `p_limit` and `p_cursor`
  parameters, clamped to `1..100` with default `20`. The only client caller always requests
  `PAGE_SIZE` (20). Cursors use the existing `sort-key|uuid` text convention.

- Reports within a cycle are ordered oldest first by `(created_at, id)`. Message context is ordered
  chronologically by `(created_at, id)`.

- The linked-post excerpt is the first 200 characters of the current linked post, or `null` if the
  thread's post was deleted (`threads.post_id` is nullable). No ellipsis is added in SQL.

- Profile handles are nullable in the payload only as a defensive fallback for malformed/legacy
  rows without a profile. Normal rows always include handles. The UI displays an internal English
  fallback such as `Unknown`.

- Manual **Refresh** fetches the first page again and replaces the loaded list on success. On
  failure it preserves all currently loaded rows. **Load more** appends rows and preserves the
  previous cursor on failure. These behaviors keep the screen predictable without realtime updates.

- A signed-in user without a profile keeps the existing onboarding guard and is redirected to
  `/onboarding`; an authenticated non-moderator with a profile reaches the moderation page,
  receives the RPC denial, and then sees the shared `NotFound` component at `/moderation`.

- The moderation implementation lives under `app/src/moderation/`, outside the hardcoded-copy
  scanner's current roots (`src/app`, `src/components`, `src/pages`). Its exclusion is intentional
  and narrowly scoped; normal app code must remain scanned.

## Codebase Context

- Reports already exist in `app/supabase/migrations/0010_reports.sql`: `report_cycles` has one
  target (`post_id` or `message_id`), `closed_at`, and one-open-cycle partial unique indexes;
  `reports` has one row per `(cycle_id, reporter_id)` plus nullable `details`. Both tables already
  revoke client access. Existing `report_post`/`report_message` behavior must not change.

- New database work must be an additive migration after `0011_post_nsfw.sql`, using the repo's
  `SECURITY DEFINER`, pinned `search_path = public, extensions, pg_temp`, `auth.uid()`, explicit
  `REVOKE`/`GRANT`, and keyset `row_cursor` conventions seen in `0001_init.sql` and
  `0006_blocks.sql`.

- `app/src/app/router.tsx` has `/` -> `/deck`, a `Protected` guard that redirects unauthenticated
  users to `/login` and profileless users to `/onboarding`, and a wildcard `*` route rendering
  `app/src/pages/NotFound.tsx`. The moderation route must not use `AppLayout` or inherit
  `Protected`'s login redirect behavior.

- `app/src/lib/api.ts` wraps Supabase RPCs with `ApiError`, exposes `PAGE_SIZE = 20`, `Page<T>`,
  and `toPage`. `app/src/lib/types.ts` holds shared client DTOs. Existing `rpc()` behavior and all
  normal app API methods must stay compatible.

- `app/public/_redirects` is an explicit SPA route allowlist (no catch-all). The injected service
  worker already serves `index.html` for navigation requests, so only `_redirects` needs the new
  path.

- Database tests are transaction-scoped pgTAP files (`app/supabase/tests/0NN_*.sql`); UI tests are
  Vitest with jsdom opt-in per file; E2E uses Playwright with mobile defaults and service-role
  helpers in `app/e2e/helpers/auth.ts` that strictly refuse non-local Supabase URLs.

## Phases

### Phase 1 — Database allowlist, paginated read RPC, and pgTAP coverage

> Prerequisite: none

1. Create `app/supabase/migrations/0012_moderation_inbox.sql` with:
   - `public.moderation_allowlist(user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE, created_at timestamptz NOT NULL DEFAULT now())`.

   - RLS enabled on `moderation_allowlist`, no client policies, and
     `REVOKE ALL ON TABLE public.moderation_allowlist FROM public, anon, authenticated;`.

   - Indexes supporting the new reads: `report_cycles(opened_at, id) WHERE closed_at IS NULL` and
     `reports(cycle_id, created_at, id)`.

   - `public.get_moderation_report_cycles(p_limit integer DEFAULT 20, p_cursor text DEFAULT NULL)`
     returning `TABLE(row_cursor text, cycle jsonb)`.

2. Implement the RPC as
   `LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions, pg_temp`:
   - Read `v_uid := auth.uid()`. Raise `not_authenticated` (`28000`) if null. Raise
     `moderator_access_denied` (`P0001`) unless a row exists in `moderation_allowlist` for `v_uid`.

   - Clamp limit to `1..100`, default `20`. Parse `p_cursor` as `epoch|uuid`; reject malformed
     cursors with `invalid_cursor` (`22023`).

   - Select only cycles where `closed_at IS NULL`, the post/message target still exists, and at
     least one report remains. Order by `opened_at ASC, id ASC`, page with numeric
     `EXTRACT(EPOCH FROM opened_at)::numeric` plus UUID tiebreaker, and emit
     `format('%s|%s', opened_epoch, id)` as `row_cursor`.

   - Build explicit JSON only; never `to_jsonb(post/profile/message)`. Return an object per cycle
     with exactly these fields:
     - `cycle_id`, `target_kind` (`post`/`message`), `target_id`, `opened_at`, `report_count`

     - `reports`: array of `{reporter_handle, reason_code, details, created_at}`, oldest first.
       Join reporter profiles with `LEFT JOIN` and return only the handle.

     - `post`: `null` for message cycles; otherwise
       `{id, text, author_handle, lang, nsfw, area_label, status, created_at}`.

     - `message`: `null` for post cycles; otherwise `{thread_id, post_excerpt, messages}` where
       `thread_id` comes from the reported message, `post_excerpt` is `LEFT(posts.text, 200)`
       through the thread's current `post_id` (nullable), and `messages` is a chronological array
       of `{id, body, sender_handle, created_at, is_reported}`.

   - For message context, combine exactly the target message, up to five preceding messages ordered
     newest-first then limited to five, and up to five following messages ordered oldest-first then
     limited to five, using `(created_at, id)` comparisons. Reorder the combined window
     chronologically and mark only the target with `is_reported = true`. Context is based on
     current rows at read time.

   - Do not join the reports aggregate and message-context aggregate in a way that multiplies rows;
     use separate CTEs/subqueries per cycle.

   - Revoke function execution from `public, anon`; grant execute to `authenticated`.

3. Create `app/supabase/tests/022_moderation_inbox.sql` covering:
   - Table privileges: `authenticated` cannot select/insert/update/delete `moderation_allowlist`;
     `anon` cannot execute the RPC; `authenticated` can.

   - Authorization: unauthenticated call fails `28000`; signed-in non-moderator and a moderator
     whose allowlist row was deleted fail `moderator_access_denied`; allowlisted user succeeds.

   - Eligibility: open cycles with reports appear; closed cycles, zero-report cycles after reporter
     deletion, and cycles with no remaining target are omitted.

   - Ordering and keyset pagination: fixed timestamps, stable UUID tiebreaker, `p_limit`, cursor
     continues without overlap and covers every eligible cycle; malformed cursor rejected.

   - Post payload: full text, author handle, language, NSFW, area label, status, timestamps, report
     count, reporter handles, reason/details, and no
     `location`/`longitude`/`latitude`/`reporter_id`/ `email` keys or exact seed coordinate values.

   - Message payload: reported body, sender handle, thread ID, linked post excerpt/truncation/null
     behavior, chronological maximal 5-before/5-after window (excludes farther messages), exactly
     one `is_reported = true`, and no sender IDs/reporter IDs/emails/coordinates.

4. Format SQL with `make fmt-sql`; do not hand-format. Apply locally with
   `cd app && npx supabase migration up` (or `make db-reset && make db-seed` for a clean local DB).

### Phase 2A — Client types and API wrapper ⟳ runs in parallel with Phase 2B

> Prerequisite: Phase 1 contract complete

1. Add moderation DTOs to `app/src/lib/types.ts`:
   - `ModerationTargetKind = 'post' | 'message'`

   - `ModerationReport`, `ModerationPostTarget`, `ModerationContextMessage`,
     `ModerationMessageTarget`, `ModerationReportCycle` (discriminated by `target_kind`), and
     `ModerationReportCycleRow = { cycle: ModerationReportCycle; row_cursor: string }`.

   - Handles are `string | null`; `post_excerpt` and report `details` are nullable.

2. Add
   `api.getModerationReportCycles(cursor: string | null = null): Promise<Page<ModerationReportCycle>>`
   in `app/src/lib/api.ts` near the reports section:
   - Call
     `rpc<ModerationReportCycleRow[]>('get_moderation_report_cycles', { p_limit: PAGE_SIZE, p_cursor: cursor })`.

   - Map rows to `cycle` objects and set `nextCursor` from the last `row_cursor` when
     `rows.length >= PAGE_SIZE`, otherwise `null`.

   - Normalize any `ApiError` whose code/message includes `moderator_access_denied` to
     `new ApiError('moderator_access_denied')` so UI can distinguish denial from transient
     failures.

   - Do not change `rpc()`, `toPage()`, or existing API methods.

### Phase 2B — Route gate, production redirect, and copy-scan boundary ⟳ runs in parallel with Phase 2A

> Prerequisite: Phase 1 contract complete

1. Update `app/src/app/router.tsx`:
   - Import `ModerationPage` from `../moderation/ModerationPage`.

   - Add a route-level gate outside `AppLayout` and outside `Protected`. It must render
     `<Splash />` while auth loading; redirect unauthenticated users to `/` with
     `<Navigate to="/" replace />`; send signed-in users without a profile to `/onboarding`
     matching the existing guard; otherwise render an `<Outlet />`.

   - Register `{ path: '/moderation', element: <ModerationPage /> }` under that gate before the `*`
     wildcard. Do not add any link in `AppLayout` or elsewhere.

   - The gate must not preserve `/moderation` as a login return path.

2. Add `/moderation /index.html 200` to `app/public/_redirects` without introducing a catch-all.

3. Keep all moderation UI and strings under `app/src/moderation/`. Add a short comment to
   `app/src/lib/i18n/noHardcodedText.test.ts` documenting that this directory is intentionally
   outside the localized-copy scan; do not add any keys to `app/src/i18n/locales/*.json` or
   Transifex files.

### Phase 3 — Standalone moderation inbox UI

> Prerequisite: Phase 2A and Phase 2B complete

1. Create `app/src/moderation/ModerationPage.tsx`:
   - Full-height scrollable neutral desktop layout (`h-full overflow-y-auto` because `body` is
     overflow-hidden), no `AppLayout`, no header/FAB/mobile nav. All copy is plain English internal
     strings; do not import `useTranslation`.

   - Load the first page on mount. States: initial loading, initial retryable error, empty inbox,
     loaded list, and access denied rendering the existing `app/src/pages/NotFound.tsx` component.
     Access denied must never be shown as a transient error; transient errors must never render
     `NotFound`.

   - Header includes a manual **Refresh** button that fetches cursor `null`, replaces rows and
     `nextCursor` on success, preserves existing rows on failure, and shows a retryable error
     banner. Ignore stale/overlapping responses (request sequence ref or equivalent).

   - Render a `<ul>` of expandable cycle rows. Each row toggle is a native button with
     `aria-expanded` and `aria-controls`; only the requested expanded row renders inline detail. No
     detail routes.

   - **Load more** appears only when `nextCursor` is non-null, calls the API with that cursor,
     appends returned cycles, updates the cursor, preserves existing rows/cursor on failure, and is
     disabled while in flight.

   - Any later call returning `moderator_access_denied` immediately switches to `<NotFound />`.

2. Create `app/src/moderation/ModerationCycleCard.tsx` and small internal helpers
   (`app/src/moderation/format.ts` or similar) for rendering:
   - Cycle summary: cycle ID, target kind, target ID, open timestamp, report count.

   - Copyable IDs using a small internal `CopyableId` control for cycle ID, target ID, and— for
     message cycles—thread ID. Use `navigator.clipboard.writeText` when available, guard
     failures/absence, and keep the raw ID selectable. Reset any "Copied" state cleanly.

   - Report list: reporter handle (fallback `Unknown`), human-readable English reason label mapped
     from `ReportReasonCode`, details (show a non-empty fallback), and timestamp.

   - Post target: text, author handle, language, NSFW state, area label (fallback), lifecycle
     status, creation timestamp.

   - Message target: thread ID, linked-post excerpt (fallback if null), and chronological context
     messages with sender handle, timestamp, and body. The reported message must have a visible
     text badge such as **Reported message** in addition to border/background styling so
     identification is not color-only.

   - English timestamp formatting with a fixed locale such as `Intl.DateTimeFormat('en-US', ...)`.

3. Accessibility/quality: use semantic headings and lists, native buttons, visible focus styles,
   `whitespace-pre-wrap break-words` for untrusted text, and no dangerous HTML rendering. Ensure
   copy and load-more controls are keyboard-operable and disabled states are exposed.

### Phase 4 — Vitest/E2E coverage and README runbook

> Prerequisite: Phase 3 complete

1. Create `app/src/moderation/ModerationPage.test.tsx` with `// @vitest-environment jsdom`, mocking
   `../lib/api` and stubbing `../pages/NotFound`:
   - First load transitions loading -> empty or populated.

   - Post and message details render after expanding a cycle; reported message is identifiable by
     its text badge; report fields/handles/timestamps render.

   - Load more passes the cursor, appends rows, and survives a failed load-more without losing
     rows.

   - Refresh replaces rows on success, preserves rows on error, and displays a retryable banner.

   - Initial failure shows retry UI, not the empty state; retry succeeds.

   - `moderator_access_denied` renders the NotFound stub and hides inbox data.

   - Copy control calls the mocked clipboard with the requested ID when available.

2. Extend `app/e2e/helpers/auth.ts` with
   `createConfirmedUserAccount(tag): Promise<{ email: string; id: string }>` (existing
   `createConfirmedUser` delegates to it and still returns the email). Do not weaken local-Supabase
   guards.

3. Create `app/e2e/moderation.spec.ts` with a desktop viewport override and local-only assertion:
   - Seed fixtures with the service-role admin client only in the test: confirmed users/profiles, a
     remote post, a direct thread with linked post and messages, open report cycles/reports, and an
     allowlist row for the moderator user. Include at least one closed/irrelevant cycle to confirm
     it is absent.

   - Unauthenticated direct `/moderation` lands on `/login` through `/` without returning to
     moderation after login.

   - Signed-in non-moderator `/moderation` shows the at-least-same visible Not Found content as
     `/gibberish`, stays on `/moderation`, and sees no moderation content.

   - Allowlisted moderator direct-loads `/moderation`, expands post and message cycles, sees report
     fields, handles, context window, highlighted reported message, copy controls, and no mutation
     controls (no resolve/hide/ban/suspend/email actions).

   - Manual Refresh picks up a newly inserted report cycle; revoked moderator (delete allowlist
     row) sees Not Found after the next refresh.

   - Loading/error behavior may be covered by Vitest; E2E must at least cover production-style
     direct route load, access outcomes, and read-only rendering.

4. Update `README.md` with an internal **Moderation inbox** runbook under Privacy & security /
   setup notes: local and hosted SQL to grant/revoke allowlist access by auth user UUID, note that
   the table has no client privileges, that `/moderation` is hidden/English-only/unlinked, and that
   revocation takes effect on the next request.

## Testing Strategy

- **DB pgTAP**: add `app/supabase/tests/022_moderation_inbox.sql`; self-contained transaction
  fixture with explicit `plan(N)`. Run:
  - `make fmt-sql && make lint-sql`

  - From repo root: `make db-reset && make db-seed && make db-test`

  - Existing `020_reports.sql` must remain green and unchanged behaviorally.

- **Vitest**: add `app/src/moderation/ModerationPage.test.tsx`; run:
  - `cd app && npx vitest run src/moderation/ModerationPage.test.tsx`

  - Full unit/check: `make check` (also runs hardcoded-copy test, confirming normal app scanning
    still passes and moderation strings are outside catalogs).

- **Playwright**: add `app/e2e/moderation.spec.ts`; run:
  - `cd app && npx playwright test e2e/moderation.spec.ts`

  - Full suite: `make e2e` (needs local stack + `.env.local` service role).

- **Build/deploy artifacts**: `make build`; inspect `app/dist/_redirects` contains the
  `/moderation` rule and no catch-all.

## Success Criteria

- [ ] `0012_moderation_inbox.sql` adds private `moderation_allowlist` with RLS/no client privileges
      and grants and integrates read RPC with exact payload/privacy contract.

- [ ] pgTAP tests pass for auth denial/revocation, eligibility, ordering, keyset pagination,
      context bounds, target/context fields, and privacy exclusions.

- [ ] `api.getModerationReportCycles` and DTOs compile under strict TypeScript; existing API
      methods and catalogs are unchanged.

- [ ] `/moderation` has a standalone gate: unauthenticated -> `/` -> existing login flow; signed-in
      non-moderators/revoked moderators -> existing NotFound at `/moderation`; allowlisted
      moderators -> inbox; no AppLayout/nav links.

- [ ] Inbox displays post and message report cycles with report handles/reasons/details/timestamps,
      copyable cycle/target/thread IDs, linked post excerpt, and 5-before/5-after context with the
      reported message labeled non-color-only.

- [ ] Load more appends, Refresh replaces on success/preserves on failure, empty/loading/error
      states are distinct, and denied responses never leak rows.

- [ ] Production `_redirects` includes `/moderation`; moderation strings are absent from i18n
      catalogs/Transifex and no normal user-facing behavior changed.

- [ ] README documents local/hosted allowlist grant/revoke SQL and access behavior.

- [ ] `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build`
      pass.

## Gotchas

- `report_cycles` target deletion and reporter deletion both cascade reports; empty open cycles can
  exist and must be filtered out, not displayed with zero reports. Target deletion can remove a
  cycle entirely; do not add snapshots.

- Never aggregate reports and message context in the same query without separate CTEs/subqueries;
  cross-joining multiplies report_count/arrays.

- Message context must compare `(created_at, id)` tuples, not timestamps alone, and must exclude
  messages equal to the target from both before/after sets. Use select-then-limit for the two
  sides, then final chronological aggregation; max 11 rows including target.

- `threads.post_id` is nullable after post deletion (`ON DELETE SET NULL`); message cycles can
  remain with `post_excerpt = null`. Do not inner-join the linked post in a way that drops the
  cycle.

- Reporter/profile deletion cascades reports; still use `LEFT JOIN profiles` and nullable handles
  so malformed data cannot cause a report to disappear or a cycle count to disagree with its report
  list.

- The JSON object must whitelist fields; do not serialize `posts`, `profiles`, or `messages` rows
  with `to_jsonb` because `posts.location` contains exact coordinates. Exclude reporter/sender IDs,
  emails, and moderation-unrelated account fields.

- Authorization must happen before any query work in the RPC, and function execution must remain
  unavailable to `anon`. Every later page/refresh/load-more call re-checks the allowlist through
  the RPC; UI routing is not authorization.

- Do not use the `Protected` route wrapper for `/moderation`: it redirects unauthenticated users to
  `/login` and would defeat the required `/` redirect/no-return-path behavior. Keep the wildcard
  NotFound route intact.

- Do not redirect signed-in non-moderators to `/`; render the shared `NotFound` component so the
  URL remains `/moderation` and the experience matches `/gibberish`.

- `ApiError` currently stores `error.message` as `code`; normalize only the moderation denial
  message in the new API method instead of changing shared `rpc()` semantics used by
  reporting/other flows.

- `body` is `overflow: hidden`; a full-height page without its own vertical scroll container will
  be unusable. Use `h-full overflow-y-auto` and guard against `body` background assumptions.

- Avoid request race bugs: Refresh/Load more can overlap if buttons are clicked quickly; disable
  while busy and ignore responses from older request IDs. Preserve rows/cursor on transient
  failure.

- External text is untrusted: render via React text nodes with `whitespace-pre-wrap break-words`;
  never use `dangerouslySetInnerHTML`. Clipboard API may be absent/reject; guard it and keep IDs
  selectable.

- Keep moderation strings out of `en.json`/`el.json` and Transifex; use internal English constants
  in `src/moderation` only. Add no link from `AppLayout` or normal pages.

- `_redirects` requires an explicit per-route rule; never add `/*` because hashed assets must
  still 404. The service worker already handles navigation fallback; do not change it.

- `make fmt-sql` owns SQL formatting; run it rather than hand-formatting. Do not run
  `make db-types` (the configured generated types file is not present in this repo style) and do
  not edit old migrations `0001`–`0011`.

- E2E must use service role only through the local test helper; never expose it in SPA code. Use
  unique fixture data/IDs and keep `assertLocalSupabase()` guards intact.
