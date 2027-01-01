# Plan: Reporting Posts and Messages

## Assumptions

- **Migration name:** create `app/supabase/migrations/0010_reports.sql` after current latest
  `0009_leave_close_reads.sql`.

- **Exact reason codes:** `spam`, `harassment`, `hate`, `violence`, `sexual_content`, `other`.
  Shared across post and message reports; `sexual_content` is UI-labeled **Unmarked NSFW** for
  posts and **Sexual content** for messages; posts with `posts.nsfw = true` reject `sexual_content`
  with `invalid_reason`.

- **Exact schema names:** `public.report_cycles` (`id`, `post_id`, `message_id`, `opened_at`,
  `closed_at`) and `public.reports` (`id`, `cycle_id`, `reporter_id`, `reason_code`, `details`,
  `created_at`). `report_cycles` has exactly-one-target check (`post_id` vs `message_id`), both FKs
  `ON DELETE CASCADE`; partial unique indexes enforce one open cycle per target. `reports` has
  unique `(cycle_id, reporter_id)`, reason `CHECK`, details length
  `CHECK (details IS NULL OR char_length(details) <= 500)`, cycle/reporter FKs `ON DELETE CASCADE`.

- **Exact RPCs:** `report_post(p_post_id uuid, p_reason_code text, p_details text)` and
  `report_message(p_message_id uuid, p_reason_code text, p_details text)`, both return `void`.
  Errors: auth `not_authenticated` (`28000`), bad reason `invalid_reason` (`22023`), details too
  long `invalid_details` (`22023`), post guards `post_unavailable` (`P0001`), message guards
  `message_unavailable` (`P0001`). Details are trimmed, empty becomes NULL. Duplicate
  reporter/cycle is an idempotent success that preserves the original reason/details.

- **Cycle behavior:** find/create the target's open cycle (`closed_at IS NULL`), then insert report
  with `ON CONFLICT (cycle_id, reporter_id) DO NOTHING`. No cycle-close RPC/UI ships; tests
  simulate future moderation by `UPDATE report_cycles SET closed_at = now()` directly as postgres.
  An open cycle with zero reports after reporter deletion is inert and allowed.

- **Eligibility implementation:** post checks use `posts.author_id`, `status = 'open'`,
  `expires_at > now()`, and `NOT _is_blocked_pair(auth.uid(), author_id)`. Message checks load
  `messages` joined to thread and require `NOT reporter=sender` and
  `_is_message_visible_to(auth.uid(), thread_id, created_at)` (covers active, voluntary-left frozen
  cutoff, removed denial, originator block freeze; closed chats remain readable).

- **Details max:** 500 chars in DB and UI `maxLength=500`; optional empty normalized to NULL.

- **UI placement:** Report actions on `PostList` cards, Deck card view action row, Interested
  cards, and non-own `ChatThread` message rows. Shared `ReportSheet` handles form, API call, and
  success callback; parent screens show brief info feedback without mutating target lists.

- **No existing read APIs:** this phase adds no report listing/read RPC/UI; reports/cycles are
  server-only tables with clients having no table privileges.

## Codebase Context

- Reporting is greenfield: no report/moderation tables now (`0001_init.sql` comment notes no
  moderation/report/block surface). Current migrations end at `0009_leave_close_reads.sql`.

- Existing server patterns to follow: `SECURITY DEFINER`, pinned
  `SET search_path = public, extensions, pg_temp`, `auth.uid()` checks,
  `REVOKE ALL ... FROM public, anon` + `GRANT EXECUTE ... TO authenticated`; table grants revoked
  from `authenticated` for server-only tables (`blocks`, `thread_participants`,
  `push_subscriptions`).

- Current message visibility helper `_is_message_visible_to(p_user,p_thread,p_created_at)` in
  `0008_leave_close_chats.sql` is the authority for message read eligibility; use it instead of
  duplicating block/left/removed rules.

- Post visibility model: deck/interested filter `_is_blocked_pair`, open status, expiry, and own
  author; report guard should mirror this with generic `post_unavailable`.

- UI building blocks: `Chip`/`Button`/`Sheet`/`TextArea`/`Banner` in `app/src/components/ui.tsx`;
  Deck has `PostList.tsx` + `SwipeCard.tsx`; Interested and ChatThread have local error banners;
  `Deck.tsx` has toast state; i18n en/el + noHardcodedText test.

- Tests follow pgTAP fixtures (`111...` author, `222...` viewer) and Playwright local-only flows
  (`createConfirmedUser`, `signIn`, `completeOnboarding`); latest DB tests are 019.

- Working tree has uncommitted design/docs from prior work; do not disturb unrelated files.

## Phases

### Phase 1 — Database report storage and submission RPCs

> Prerequisite: current `0009_leave_close_reads.sql` applied.

Create `app/supabase/migrations/0010_reports.sql`:

1. **Create `public.report_cycles`:**
   - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`

   - `post_id uuid REFERENCES public.posts(id) ON DELETE CASCADE`

   - `message_id uuid REFERENCES public.messages(id) ON DELETE CASCADE`

   - `opened_at timestamptz NOT NULL DEFAULT now()`

   - `closed_at timestamptz`

   - `CONSTRAINT report_cycles_one_target CHECK ((post_id IS NOT NULL) <> (message_id IS NOT NULL))`

   - Partial unique indexes:
     - `report_cycles_one_open_post ON public.report_cycles(post_id) WHERE closed_at IS NULL AND post_id IS NOT NULL`

     - `report_cycles_one_open_message ON public.report_cycles(message_id) WHERE closed_at IS NULL AND message_id IS NOT NULL`

   - Indexes for lookup covered by unique partial indexes; optionally index `post_id`/`message_id`
     for closed cycles.

2. **Create `public.reports`:**
   - `id uuid PRIMARY KEY DEFAULT gen_random_uuid()`

   - `cycle_id uuid NOT NULL REFERENCES public.report_cycles(id) ON DELETE CASCADE`

   - `reporter_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE`

   - `reason_code text NOT NULL CHECK (reason_code IN ('spam','harassment','hate','violence','sexual_content','other'))`

   - `details text CHECK (details IS NULL OR char_length(details) <= 500)`

   - `created_at timestamptz NOT NULL DEFAULT now()`

   - `UNIQUE (cycle_id, reporter_id)`

3. **Server-only access:** enable RLS on both tables;
   `REVOKE ALL ON TABLE ... FROM public, anon, authenticated`; no policies (SECURITY DEFINER RPCs
   bypass RLS). Ensure no direct client select/insert/update/delete privileges.

4. **Add `report_post(p_post_id uuid, p_reason_code text, p_details text)`** (plpgsql, SECURITY
   DEFINER, pinned search_path):
   - require auth; validate reason in six codes; trim details; if length >500 raise
     `invalid_details`; null/empty -> NULL.

   - fetch post; if missing, `post.status <> 'open'`, `post.expires_at <= now()`,
     `post.author_id = auth.uid()`, or `_is_blocked_pair(auth.uid(), post.author_id)` -> raise
     `post_unavailable`.

   - if `p_reason_code = 'sexual_content' AND post.nsfw` -> raise `invalid_reason`.

   - find open cycle for `post_id`; if absent, insert `report_cycles(post_id)`; handle concurrent
     creation by partial unique conflict (catch `unique_violation` and select existing open cycle,
     or `INSERT ... ON CONFLICT` partial inference then select).

   - insert report into `reports` with `ON CONFLICT (cycle_id, reporter_id) DO NOTHING`; idempotent
     success, original row unchanged.

5. **Add `report_message(p_message_id uuid, p_reason_code text, p_details text)`**:
   - same auth/reason/details validation.

   - fetch message + thread info; if missing, `sender_id = auth.uid()`, or
     `NOT _is_message_visible_to(auth.uid(), m.thread_id, m.created_at)` -> raise
     `message_unavailable` (generic, no target details).

   - find/create open cycle for `message_id` using same partial-index-safe pattern; insert report
     with `ON CONFLICT (cycle_id, reporter_id) DO NOTHING`.

6. **Privileges:** revoke execute from public/anon; grant execute to authenticated on both RPCs.
   Verify table privileges remain revoked.

### Phase 2 — App API/types/domain/i18n + shared ReportSheet

> Prerequisite: Phase 1 complete.

1. **Types/API/domain:**
   - In `app/src/lib/types.ts`: add exported
     `ReportReasonCode = 'spam' | 'harassment' | 'hate' | 'violence' | 'sexual_content' | 'other'`.

   - Create `app/src/lib/domain/reports.ts`:
     - ordered `REPORT_REASON_CODES` with all six codes;

     - `reportReasonLabelKey(code, kind: 'post' | 'message')`: returns `report.reason.sexualPost`
       for `sexual_content` on posts and `report.reason.sexualMessage` on messages, otherwise
       `report.reason.<code>`;

     - `allowedReportReasons(kind, nsfw)` omits `sexual_content` for `kind='post' && nsfw`;

     - `REPORT_DETAILS_MAX = 500`; `normalizeReportDetails(details)` trims and returns null for
       empty/whitespace; maybe validate length helper.

   - Add `app/src/lib/domain/reports.test.ts` unit tests for reason filtering/labels/details
     normalization.

   - In `app/src/lib/api.ts`: add
     `reportPost: (postId, reasonCode, details) => rpc<void>('report_post', { p_post_id, p_reason_code, p_details })`
     and analogous `reportMessage` using `report_message`. No notification events or report read
     APIs.

2. **i18n (`en.json` + `el.json`, natural Greek; run `npm run i18n:validate`):**
   - `report.action` ("Report"), `report.titlePost` ("Report post"), `report.titleMessage` ("Report
     message"), `report.reasonHeading`, `report.detailsLabel`, `report.detailsPlaceholder`,
     `report.submit` ("Submit report"), `report.success` ("Report sent. Thanks."),
     `report.errorUnavailable` ("This content is no longer available."), `report.errorSubmit`
     ("Could not send report. Try again.").

   - Reason labels: `report.reason.spam`, `report.reason.harassment`, `report.reason.hate`,
     `report.reason.violence`, `report.reason.sexualPost` ("Unmarked NSFW"),
     `report.reason.sexualMessage` ("Sexual content"), `report.reason.other`.

   - Use existing `common.cancel`.

3. **Create `app/src/components/ReportSheet.tsx`:**
   - Props: `open`,
     `target: { kind: 'post'; postId: string; nsfw: boolean } | { kind: 'message'; messageId: string } | null`,
     `onClose`, `onReported: () => void`.

   - Reset reason/details/error/busy when opened/target changes.

   - Render `Sheet` with title by target kind; required reason buttons/chips (`aria-pressed` or
     radio semantics), using `allowedReportReasons(target.kind, target.nsfw)` and labels via
     `reportReasonLabelKey`; optional `TextArea` with `maxLength={REPORT_DETAILS_MAX}`; Submit
     disabled without reason/busy; Cancel via `common.cancel`.

   - Submit calls `api.reportPost` or `api.reportMessage` with normalized details; on success
     close/reset and call `onReported()`; on error show generic inline `Banner` error (map
     `post_unavailable`/`message_unavailable` to unavailable copy, otherwise submit error); no
     optimistic target changes.

   - Ensure keyboard/screen-reader accessible category controls and labels.

### Phase 3A — Deck and Interested post report actions

> Prerequisite: Phase 2 complete. ⟳ runs in parallel with Phase 3B.

1. **`app/src/pages/Deck.tsx`:**
   - Add `reportTarget` state; open ReportSheet from post cards.

   - In cards view, add a subtle `Report` action for current top post (ghost/small text button in
     action row below skip/interested; do not trigger swipe).

   - Pass `onReport` to `PostList`; onReported set existing `toast` to `t('report.success')` and
     clear `undoPost`; render `<ReportSheet ... />`; reporting does not remove post from deck or
     alter swipes.

2. **`app/src/components/deck/PostList.tsx`:**
   - Add `onReport: (post: PostCard) => void` prop; render subtle Report ghost button in card
     action row; pass post to callback.

3. **`app/src/pages/Interested.tsx`:**
   - Add `reportTarget` state and subtle Report action in each card action row (alongside chat/
     discard).

   - Render ReportSheet; onReported show brief info Banner/toast (e.g. local `notice` state with
     `Banner kind="info"`, dismissible) without removing/changing the shortlist row; keep existing
     error banner.

### Phase 3B — ChatThread message report actions

> Prerequisite: Phase 2 complete. ⟳ runs in parallel with Phase 3A.

1. **`app/src/pages/ChatThread.tsx`:**
   - Add `reportTarget`/report sheet state and brief success feedback (local `notice` Banner or
     equivalent).

   - On each rendered message where `!mine` (visible non-own message), render a subtle Report
     action associated with that message id; do not render for own messages or when no message row.
     Use accessible button label/copy; keep existing sender handle/link, blocked label, and
     historical handle rendering intact.

   - Reporting opens `ReportSheet` with `{ kind: 'message', messageId: message.id }`.

   - On success show `t('report.success')` without modifying messages/thread state; no auto-block,
     leave, close, or mark read changes.

### Phase 4 — Tests and verification

> Prerequisite: Phase 1 for DB tests; Phase 2/3 for app/e2e tests.

1. **Add `app/supabase/tests/020_reports.sql`** (pgTAP, transaction rollback, setup extra user as
   needed; use `SET LOCAL ROLE authenticated` for direct RPC/table privilege checks). Cover:
   - table privileges: authenticated cannot select/insert `report_cycles`/`reports`; authenticated
     can execute report RPCs; anon cannot.

   - post report validation: unauthenticated rejected; invalid reason/details >500 rejected;
     details trim/empty -> NULL; own post, closed/expired post, blocked pair, hidden/unknown post
     rejected as `post_unavailable`; `sexual_content` on NSFW post rejected `invalid_reason`;
     `sexual_content` allowed on unmarked post; valid report creates cycle + report with exact
     reporter/reason/details; repeat same reporter in open cycle idempotent one row and original
     reason/details unchanged; second reporter attaches to same cycle; cycle closed manually then
     same reporter new report creates second cycle/new row; partial unique duplicate open cycle
     rejected; reporting does not alter post/swipe/message counts.

   - message report validation: unauthenticated/invalid reason/unknown/own message rejected;
     non-participant rejected `message_unavailable`; active member valid; voluntary-left member can
     report visible frozen message <= left_at but not hidden post-leave message; removed member
     cannot; originator-blocked group target cannot report hidden post-block message but can report
     visible frozen message; blocked direct visible history can be reported; closed chat messages
     remain reportable; two reporters share cycle; duplicate idempotent; cycle target exactly-one
     check and cascades (delete target post/message cascades cycles/reports; delete reporter
     removes reports).

   - reason codes exact set accepted/rejected.

2. **Add `app/e2e/reporting.spec.ts`** covering:
   - Viewer reports a post from Deck list card: Report action opens sheet, shows categories and
     details field, Submit disabled until reason; submit Spam + details, shows success feedback,
     post remains visible/unswiped; repeat report succeeds without visible target change.

   - Viewer reports post from Interested card: Report action visible and works similarly.

   - Chat message report: author/viewer chat message; non-own message has Report action and own
     message does not; report via sheet with category/details and sees success feedback; message
     remains in history.

   - Optional check NSFW post sheet hides Unmarked NSFW category while message sheet shows Sexual
     content label.

3. **Regression commands:**
   - `make fmt-sql`

   - `make check` (ESLint, SQL format, typecheck, i18n validation, Vitest incl reports domain and
     noHardcodedText)

   - `make db-seed && make db-test` (all pgTAP incl 020 + existing 019/018/017)

   - `make e2e` (all incl reporting + existing)

   - `make build`

## Testing Strategy

- **pgTAP:** `app/supabase/tests/020_reports.sql` verifies schema constraints/uniqueness/cascades,
  server visibility/NSFW/self guards, report cycles lazy open/idempotency/future close reset, post
  and message paths across active/left/removed/blocked/closed states, and table/RPC privileges. Run
  `make db-seed && make db-test`.

- **Unit:** `app/src/lib/domain/reports.test.ts` verifies reason code ordering, contextual label
  keys, NSFW filtering, and details normalization/limits; existing Vitest suite + i18n validation
  must pass (`make check`).

- **Playwright:** `app/e2e/reporting.spec.ts` verifies reporter entry points on Deck, Interested,
  ChatThread, shared sheet behavior, own-message omission, and success feedback. Run `make e2e`.

- **Regression:** existing pgTAP/e2e (blocks, leave/close, group, chat filters, settings, i18n)
  must remain green; reporting has no effect on those flows.

## Success Criteria

- [ ] `0010_reports.sql` creates `report_cycles` and `reports` with exact-one-target check, cascade
      FKs, one-open-cycle partial uniqueness, `(cycle_id, reporter_id)` uniqueness, reason check,
      and details length check.

- [ ] `report_post`/`report_message` enforce auth, reason/details, visibility/non-own/block/NSFW
      guards, create or reuse open cycles atomically, and make same-cycle duplicates idempotent.

- [ ] Report tables are inaccessible directly to clients; only authenticated submission RPCs are
      granted.

- [ ] Closed cycles allow a later report by the same reporter to open a new cycle; target and
      reporter deletion cascade cleanly.

- [ ] Deck, Interested, and ChatThread expose contextual Report actions; shared sheet has required
      categories (contextual Unmarked NSFW/Sexual content), optional details, submit/cancel, and
      brief success feedback; own messages have no action.

- [ ] Reporting has no visible/automatic enforcement side effect and preserves all existing chat,
      block, leave/close, and privacy behavior.

- [ ] `make fmt-sql`, `make check`, `make db-seed && make db-test`, `make e2e`, and `make build`
      pass.

## Gotchas

- Existing tables `report_cycles`/`reports` must be explicitly revoked from `authenticated`;
  baseline grants can expose new tables if not revoked.

- Cycles own targets: reports reference only `cycle_id`; don't duplicate target columns on reports.
  The exactly-one-target check must be on `report_cycles`.

- Partial unique indexes require matching predicates for conflict handling; use a robust
  fetch-or-insert/catch-unique flow so concurrent first reporters share one open cycle.

- Each RPC must compute target guards before cycle/report writes; failures must insert nothing and
  return generic unavailable errors for own/hidden/blocked/removed/unknown targets.

- Use `_is_message_visible_to(auth.uid(), thread_id, created_at)` for message eligibility — do not
  re-implement block/leave/removed rules or accidentally allow closed threads to hide/report
  differently.

- NSFW rule is asymmetric: `sexual_content` forbidden only when reporting a post with
  `posts.nsfw = true`; messages always allow it. UI must hide/disable it for NSFW posts and server
  must reject direct calls.

- Same-reporter duplicate in one open cycle must not update reason/details; future closed cycles
  are the only way same reporter reports again.

- No report read/list APIs or moderation UI; do not add auto-hide/swipe/chat side effects.

- `ReportSheet` should reset state on open/close and use localized labels; ensure own messages,
  hidden sidebar/other screens don't get hardcoded copy (noHardcodedText test).

- Post report action on Deck cards must not swipe/remove the card; message report action must not
  include own bubbles or break historical sender handles/links.

- Account deletion cascades: target deletion removes cycles/reports; reporter deletion removes only
  their reports (cycles may remain empty/inert). Don't add snapshot copies.

- Keep current uncommitted DESIGN/docs untouched except this new PLAN.md; run `make fmt-sql` for
  SQL.
