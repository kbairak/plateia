# Plan: Message notifications (web push)

## Assumptions

- **Delivery is a stateless Supabase Edge Function `push-dispatch`.** Production runs static
  Cloudflare Pages plus Supabase Edge Functions (the same pattern as `geocode`). The Postgres
  trigger calls `push-dispatch` via `pg_net`; the function verifies a shared secret and holds no
  database credentials. The database decides and sends subscriptions; the function only delivers.

- **Unread count is the existing unread-thread count**, not an unread-message count. The payload's
  `unread_count` and the app/OS badge use the same definition as `count_unread_threads()`.

- **Single summary notification model:** one app notification, keyed by a fixed tag and replaced
  as new pushes arrive. `unread_count = 1` shows sender + preview and opens that thread;
  `unread_count > 1` shows `X unread chats` with `Latest from @handle: <preview>` and opens
  `/chats`.

- **Dispatch auth header:** trigger → Edge Function uses `x-push-secret`; the Edge Function has
  gateway JWT verification disabled (via `supabase/config.jsonc`) and validates the shared secret
  itself.

- **Local Vault config is seeded; hosted Vault config is manual.** Local seed values are fixed
  dev-only values; real secrets are never committed. Hosted Vault entries and Edge Function secrets
  are configured once in the Supabase project.

- **The Edge Function is split into a pure request handler and a tiny Deno wrapper** so the handler
  can be tested with Vitest instead of adding a Deno test runner to CI.

- **Client VAPID public key is build-time** via `VITE_VAPID_PUBLIC_KEY`. Missing/empty key makes
  the Settings toggle show "notifications unavailable" rather than failing mid-subscribe.

- VAPID keys are generated separately for local and production and treated as permanent. Changing
  them invalidates every existing subscription.

## Codebase Context

- **PWA config:** `app/vite.config.ts` uses `VitePWA` defaults (`generateSW`). Must preserve the
  `globPatterns`, `navigateFallback: '/index.html'`, `navigateFallbackDenylist: [/^\/api\//]`, and
  the rule that only the public shell is cached. `app/src/main.tsx` already calls
  `registerSW({ immediate: true })`.

- **Install detection:** `app/src/components/InstallPrompt.tsx` has private `isInstalled()` /
  `readDisplayMode()` logic; Settings needs the same check, so extract it into a shared helper
  instead of duplicating it.

- **Client writes:** `app/src/lib/api.ts` wraps RPCs with `rpc<T>()`. `messages` insert is direct
  table access; everything multi-table goes through `SECURITY DEFINER` RPCs. Follow that for the
  two subscription RPCs.

- **DB patterns:** `app/supabase/migrations/0001_init.sql` has
  `threads(participant_a, participant_b)`, messages RLS with block check, `thread_reads`,
  `count_unread_threads()`, `expire_posts()` + `pg_cron`, `thread_reads` with RLS enabled and no
  policies, and signed-in-only RPC privileges. `0002_grant_table_privileges.sql` only grants
  existing tables, so the new table needs an explicit `REVOKE ALL` (and no table grants) in the new
  migration.

- **Edge Functions:** `app/supabase/functions/geocode/index.ts` is Deno, excluded from ESLint/tsc,
  reads secrets from `Deno.env`, verifies auth itself, limits bugs/logging. Current
  `functions:serve` runs `npx supabase functions serve`; CI deploys all functions automatically
  after migrations.

- **CI / deploy:** `.github/workflows/ci.yml` deploys to Cloudflare Pages and Supabase Edge
  Functions; deploy pushes migrations, deploys Edge Functions, syncs auth template, builds SPA,
  uploads Cloudflare Pages. Add the new VAPID public key build env to the deploy job.

- **Tests:** `make check` = ESLint + SQL format check + typecheck + Vitest.
  `make db-seed && make db-test` = pgTAP; `make db-fresh` = reset + seed. `make e2e` uses local
  Supabase with service role helpers; `make build` output is what proves PWA behavior.

## Phases

### Phase 1 — Freeze the contract and add env/config plumbing

> Prerequisite: none

1. Add a VAPID key generator script (`app/scripts/gen-vapid.mjs`) exposed as npm script
   `vapid:generate`. Add `web-push` as a dev dependency and have the script print URL-safe
   `publicKey` / `privateKey` via `webpush.generateVAPIDKeys()`. Document that local and hosted keys
   must be generated once and stored safely; never commit real keys.

2. Update `app/supabase/config.jsonc` to add the `push-dispatch` function with
   `"verify_jwt": false`. (If the CLI version does not honor per-function config on deploy, deploy
   that function explicitly with the CLI `--no-verify-jwt` flag and add a comment in CI; the
   handler must still enforce the shared secret.)

3. Add env placeholders:
   - `app/.env.example`: `VITE_VAPID_PUBLIC_KEY=`.

   - `app/supabase/functions/.env.example`: `PUSH_DISPATCH_SECRET=local-dev-push-dispatch-secret`,
     `VAPID_PUBLIC_KEY=`, `VAPID_PRIVATE_KEY=`, `VAPID_SUBJECT=mailto:noreply@getplateia.com`.

   - Remind local `.env.local` and `supabase/functions/.env` to carry the same local public key and
     dispatch secret. These files are git-ignored.

4. Add the fixed local dispatch config seed file `app/supabase/seeds/push_local.sql` (see Phase 2A)
   and make sure `db:seed` / `db:fresh` loads it after `test.sql`. This is local only; hosted
   config is manual.

5. Verify the local Postgres container can reach the functions gateway early, before building the
   trigger flow:
   - Start the local stack with `make up`.

   - From the DB container, run a `pg_net` request to the existing `geocode`/a temporary endpoint
     using `http://host.docker.internal:54321/functions/v1/...` (Docker Desktop).

   - If that hostname fails, use the Supabase Docker network’s internal Kong address (typically
     `http://kong:8000/functions/v1/...`) or the host LAN address; record the working base URL in
     `push_local.sql` and the README. Do not change the design; only the local seed URL changes.

   - Keep pgTAP tests transactional so they never deliver a real HTTP request (queue row rolls
     back).

### Phase 2A — Database migration, RPCs, trigger, ageing, pgTAP ⟳ runs in parallel with 2B and 2C

> Prerequisite: Phase 1 complete

1. Create `app/supabase/migrations/0004_push_notifications.sql` (0003 already exists for TTL presets). Run `make fmt-sql` after editing;
   never hand-format SQL.

2. Enable `pg_net` (Supabase has it available locally and hosted) and create the table:
   - `public.push_subscriptions`:
     - `user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE`

     - `endpoint text NOT NULL UNIQUE` (the upsert key)

     - `p256dh text NOT NULL`, `auth text NOT NULL`

     - `platform text NOT NULL DEFAULT 'web'`

     - `created_at timestamptz NOT NULL DEFAULT now()`

     - `last_seen timestamptz NOT NULL DEFAULT now()`

   - Index `(user_id, last_seen)` and optionally `(last_seen)` for pruning.

   - `ALTER TABLE ... ENABLE ROW LEVEL SECURITY` with **no policies**.

   - `REVOKE ALL ON TABLE public.push_subscriptions FROM public, anon, authenticated;` The table is
     RPC-only, like `thread_reads`.

3. Add RPCs with `SECURITY DEFINER`, pinned `SET search_path = public, extensions, pg_temp`,
   `auth.uid()` checks, and explicit grants:
   - `save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_platform text DEFAULT 'web')`:
     - require authenticated; validate non-empty endpoint (`https://`, max 2048), non-empty
       `p256dh`/`auth`, simple platform string.

     - insert/upsert on `endpoint`, updating `user_id`, keys, platform, and `last_seen = now()` on
       conflict (device account switch re-owns the endpoint; no duplicate rows).

   - `delete_push_subscription(p_endpoint text)`: delete only where
     `endpoint = p_endpoint AND user_id = auth.uid()`.

   - `REVOKE ALL` on both from `public, anon`; `GRANT EXECUTE ... TO authenticated`.

4. Factor the unread model into one internal helper:
   - Add `public._unread_thread_count_for(p_user uuid) RETURNS integer` (same query as existing
     `count_unread_threads()` but parameterized by user; `SECURITY DEFINER`, pinned search_path,
     revoke execute from public/anon/authenticated).

   - `CREATE OR REPLACE public.count_unread_threads()` to return
     `_unread_thread_count_for(auth.uid())`. Preserve existing grants/behavior.

   - The trigger uses `_unread_thread_count_for(recipient)` for the payload; `AppLayout` and the
     service worker use that same count for the OS badge.

5. Create the trigger function (e.g. `public.tg_notify_message_push()`), `SECURITY DEFINER`, pinned
   search_path, `AFTER INSERT ON public.messages FOR EACH ROW`, catching all errors so an insert
   can never fail:
   - Resolve the thread; if sender is not a participant, return.

   - Determine the other participant; if none, return.

   - Honor blocks both ways: if any `blocks` row exists between sender and recipient, return.

   - Select recipient subscriptions with `last_seen > now() - interval '30 days'`; if none, return.

   - Read `push_dispatch_url` and `push_dispatch_secret` from `vault.decrypted_secrets`. If either
     is missing, return silently (or `RAISE WARNING` with no values). Never hardcode the hosted
     secret in a migration.

   - Build the payload contract:

     ```json
     {
       "thread_id": "...",
       "sender_handle": "handle or fallback",
       "body": "truncated message body (max 140 chars)",
       "unread_count": 2,
       "subscriptions": [{ "endpoint": "https://...", "keys": { "p256dh": "...", "auth": "..." } }]
     }
     ```

     No user ids beyond subscriptions, no coordinates, no post data. Sender handle lookup is safe:
     the sender just sent a reply/message, so the existing "handle revealed after they reply" rule
     holds.

   - Call
     `net.http_post(url := v_url, body := payload, headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret), timeout_milliseconds := 5000)`.
     `pg_net` queues asynchronously; do not wait for the response.

   - Catch `WHEN OTHERS` and log only SQLSTATE/short message with no body/endpoint/keys; return
     `NEW`.

   - Trigger function privileges: revoke from `public, anon, authenticated`.

6. Add `public.prune_push_subscriptions()` deleting rows with
   `last_seen < now() - interval '30 days'`, and schedule it with `pg_cron` under
   `plateia_prune_push_subscriptions` (daily, following the wrapped-exception style of
   `plateia_expire_posts` in `0001_init.sql`). Revoke execute from client roles.

7. Add `app/supabase/seeds/push_local.sql` (local-only, idempotent):
   - Replace/upsert Vault secrets
     `push_dispatch_url = 'http://host.docker.internal:54321/functions/v1/push-dispatch'` (or the
     verified internal URL from Phase 1) and
     `push_dispatch_secret = 'local-dev-push-dispatch-secret'`.

   - Update `app/package.json` `db:seed` to load `test.sql` then `push_local.sql` (keep
     `db:seed:play` behavior). Never include this seed in hosted migrations.

8. Add `app/supabase/tests/009_push_notifications.sql` using pgTAP inside `BEGIN`/`ROLLBACK`:
   - helper asserts the `net.http_request_queue` delta after inserts (inspect the queue table’s
     actual column/body type first; use its JSON conversion if needed).

   - message insert from the other participant queues exactly one dispatch whose JSON contains the
     recipient thread id, truncated body, sender handle, unread count, and only the recipient’s
     subscriptions; sender’s own subscription is absent.

   - blocked participant (either direction) queues nothing.

   - recipient with no subscription or only stale (`last_seen` > 30 days old) subscription queues
     nothing.

   - multiple fresh recipient devices produce one dispatch with both subscriptions.

   - `save_push_subscription` upserts by endpoint (one row, refreshed `last_seen`), and
     `delete_push_subscription` deletes only the caller’s row.

   - `prune_push_subscriptions()` removes only stale rows.

   - direct table access/ACL check: authenticated has no table privilege (and no policy), while RPC
     execution is granted only to authenticated.

   - `unread_count` in the queued payload equals `count_unread_threads()` for the recipient after
     the insert (set `request.jwt.claims` to the recipient to verify).

   - Note: tests must not commit; `net.http_post` enqueues and the transaction rollback prevents
     actual delivery.

### Phase 2B — Stateless Edge Function `push-dispatch` + Vitest ⟳ runs in parallel with 2A and 2C

> Prerequisite: Phase 1 complete

1. Create `app/supabase/functions/push-dispatch/handler.ts` as a pure, Deno-free module:
   - Types for `DispatchPayload` and `PushPayload`. Accept deps: `secret`,
     `sendPush(subscription, payload)`, and `log(entry)`.

   - Validate POST only; require `x-push-secret` (missing → 401, wrong → 403 using a simple
     constant-time compare); missing configured secret → 503. Never return secret or payload in
     errors/logs.

   - Parse/validate body: non-empty strings, `unread_count` integer ≥ 0, `subscriptions` array
     non-empty and bounded (e.g. max 20), each endpoint starts with `https://` and ≤ 2048 chars,
     p256dh/auth non-empty. Reject malformed input with 400.

   - Build the push payload sent to the service worker:
     `{ type: 'message', thread_id, sender_handle, body, unread_count }` (never include the
     subscriptions or recipient keys in the push payload).

   - Attempt every subscription independently, continuing after failures; collect per-subscription
     outcomes (`sent` / `failed`, status code only). Return `200` with summary counts/results (or
     already-attempted results) so tests can inspect outcomes. A push service error must not abort
     remaining subscriptions.

   - Log exactly one summary line with subscription count and outcomes/status codes — never body,
     endpoint, p256dh, auth, secret, or raw error objects. Tests must assert marker strings are
     absent from captured logs.

2. Create `app/supabase/functions/push-dispatch/index.ts` as the tiny Deno wrapper:
   - Import `webpush` from `npm:web-push@3.6.7` (or current compatible npm package; verify it works
     in local Edge runtime) and `handler.ts`.

   - Read `PUSH_DISPATCH_SECRET`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT` from
     `Deno.env`; configure VAPID details; if required config is missing log a config error (no
     values) and return 503.

   - Implement `sendPush` with
     `webpush.sendNotification(subscription, JSON.stringify(payload), { TTL: 60, urgency: 'normal' })`;
     map thrown errors to a numeric status code only.

   - Add a coarse per-isolate token-bucket rate limiter (same caveat/pattern as geocode) and reject
     excess with 429, without logging request content.

   - Do **not** import supabase-js or read `SUPABASE_SERVICE_ROLE_KEY`; this process has no
     database credentials.

3. Add unit tests at `app/src/lib/push/dispatch.test.ts` (or extend Vitest include if placed under
   `supabase/functions`; keep the test outside the deployed function directory if possible):
   - missing/wrong secret → 401/403, no `sendPush` call.

   - valid payload with 2 subscriptions → stubbed sender called once per subscription with the SW
     payload; one rejection still tries the other and reports both outcomes.

   - malformed payload → 400; missing config → 503.

   - logger capture contains none of the marker body/endpoint/p256dh/auth strings.

   - Run: `cd app && npx vitest run src/lib/push/dispatch.test.ts`.

### Phase 2C — PWA service worker refactor + push/click handlers ⟳ runs in parallel with 2A and 2B

> Prerequisite: Phase 1 complete

1. Add workbox runtime dev dependencies aligned with `vite-plugin-pwa`:
   `npm install -D workbox-precaching workbox-routing workbox-core`.

2. Update `app/vite.config.ts`:
   - Switch `VitePWA` to `strategies: 'injectManifest'`, `srcDir: 'src'`, `filename: 'sw.ts'`.

   - Keep `registerType: 'autoUpdate'`, `includeAssets`, and `manifest` unchanged.

   - Move the existing glob patterns into
     `injectManifest: { globPatterns: ['**/*.{js,css,html,svg,png,ico,webmanifest,woff2}'] }`.

   - Remove generateSW-only `workbox` options; reproduce them in `src/sw.ts`.

3. Create `app/src/sw.ts` with `/// <reference lib="webworker" />` and
   `declare let self: ServiceWorkerGlobalScope;`:
   - `precacheAndRoute(self.__WB_MANIFEST)`, `cleanupOutdatedCaches()`,
     `registerRoute(new NavigationRoute(createHandlerBoundToURL('/index.html'), { denylist: [/^\/api\//] }))`,
     and `self.skipWaiting()` / `clientsClaim()` to preserve the current offline-shell +
     auto-update behavior.

   - Do not add runtime caching for API/authenticated/cross-origin requests. Only public shell
     assets are precached.

   - Add `push` handler:
     - parse data safely; validate `type === 'message'` and fields.

     - update OS badge from `unread_count` using a shared badge helper/`navigator.setAppBadge`
       (safe feature detection + try/catch; clear when 0).

     - suppress both notification and stale badge update if a focused window client is already at
       `/chats/${thread_id}` (`clients.matchAll({ type: 'window', includeUncontrolled: true })`).

     - otherwise show **one** notification keyed by fixed tag `plateia:unread-summary` (so it
       replaces the prior summary; set `renotify: true` where supported):
       - `unread_count <= 1`: title `New message from @<sender_handle>`, body = truncated preview,
         `data.url = '/chats/' + thread_id`.

       - `unread_count > 1`: title `<unread_count> unread chats`, body =
         `Latest from @<sender_handle>: <preview>`, `data.url = '/chats'`.

       - include `data.thread_id` for single-thread taps; wrap in `event.waitUntil(...)`.

   - Add `notificationclick` handler:
     - close notification; derive same-origin target URL from trusted data (validate it is `/chats`
       or `/chats/<uuid>`; open generated path, never arbitrary external URL).

     - find existing window client: focus it; if another route, focus then `client.navigate(url)`;
       if none, `clients.openWindow(url)`.

     - wrap in `event.waitUntil(...)`.

4. Extract pure SW helpers into `app/src/lib/push/protocol.ts` (parse payload, notification
   title/body/target mapping for 1 vs >1 unread threads, fixed tag, deep-link path validation,
   focused-thread suppression predicate, preview truncation) and test them in
   `app/src/lib/push/protocol.test.ts`.

5. Verify with a production build (`npm run build`), inspect `dist/sw.js` for the precache manifest
   and push/click handlers, and manually confirm the offline shell loads from a production build
   (`npm run build && npm start`) without caching authenticated responses.

### Phase 3 — Client subscription UX, lifecycle, badge sync, E2E

> Prerequisite: Phase 2A, 2B and 2C complete

1. Extract installed-PWA detection from `app/src/components/InstallPrompt.tsx` into a shared helper
   (e.g. `app/src/lib/pwa/installState.ts` or exported from `installPrompt.ts`): `isInstalledPwa()`
   using the existing display-mode + iOS standalone logic. Reuse it in both `InstallPrompt.tsx` and
   Settings. Add a small unit test if the helper has pure parts.

2. Add API methods in `app/src/lib/api.ts`:
   - `savePushSubscription({ endpoint, p256dh, auth, platform: 'web' })` → RPC
     `save_push_subscription` with `p_endpoint`, `p_p256dh`, `p_auth`, `p_platform`.

   - `deletePushSubscription(endpoint)` → RPC `delete_push_subscription` with `p_endpoint`.

3. Create `app/src/lib/push/notifications.ts` with browser-facing helpers:
   - Pure availability function (`available | not_installed | unsupported | misconfigured`) using
     installed state, `'Notification' in window`, `'serviceWorker' in navigator`,
     `'PushManager' in window`, and non-empty `VITE_VAPID_PUBLIC_KEY`; make it unit-testable.

   - `urlBase64ToUint8Array()` for VAPID key.

   - `enableNotifications()`:
     - request permission immediately from the user gesture (`Notification.requestPermission()`
       when default); if not granted return denied.

     - `navigator.serviceWorker.ready`; `pushManager.getSubscription()` or
       `subscribe({ userVisibleOnly: true, applicationServerKey: urlBase64ToUint8Array(publicKey) })`.

     - serialize `subscription.toJSON()`, validate endpoint/keys, call `api.savePushSubscription`.

   - `disableNotifications()` / `removePushSubscriptionOnSignOut()`:
     - find current subscription via `navigator.serviceWorker.getRegistration()` (not `.ready`, so
       sign-out cannot hang if SW is absent); keep endpoint before unsubscribing; call
       `api.deletePushSubscription(endpoint)`, then `subscription.unsubscribe()`; always attempt
       local unsubscribe in `finally` (best-effort remote delete).

   - `refreshPushSubscription()`: only if permission is granted and a push subscription already
     exists; re-save it to refresh `last_seen`. Never prompt or subscribe on load.

   - `clearPushNotifications()`: use `navigator.serviceWorker.getRegistration()` →
     `registration.getNotifications()` and close the `plateia:unread-summary` notification (or all
     app notifications); safe no-op when unsupported/no registration.

4. Update `app/src/lib/pwa/badge.ts` or `notifications.ts` with `syncAppBadge(count)`:
   - call `navigator.setAppBadge(count)` / `clearAppBadge()` behind feature detection and
     try/catch.

5. Update `app/src/pages/Settings.tsx` and `app/src/components/ui.tsx`:
   - Add optional `disabled` (and `aria-pressed`) to `Toggle` without breaking existing uses.

   - Add a Notifications section in Settings with label `Message notifications`:
     - on mount inspect installed/support / `Notification.permission` / existing subscription via
       `getRegistration()`; reflect reality (do not prompt on load).

     - not installed: disabled toggle + "Install Plateia to turn on notifications."

     - unsupported/misconfigured: disabled toggle + clear unavailable message.

     - permission denied: off + "Notifications are blocked in your browser settings."

     - available/off: tapping requests permission and subscribes; denied/error shows
       message/Banner.

     - on: tapping off deletes subscription + unsubscribes and flips off.

     - busy state disables duplicate taps.

6. Update `app/src/app/AuthProvider.tsx`:
   - In `signOut`: call `removePushSubscriptionOnSignOut()` **before** `supabase.auth.signOut()`,
     so the authenticated delete RPC still has a session; best-effort catch so sign-out still
     works; clear OS badge with `syncAppBadge(0)` and close summary notification with
     `clearPushNotifications()`.

   - In the dead-session branch, at least attempt local unsubscribe/clear badge/clear notification
     (remote delete may fail with invalid token; row ages out).

7. Update `app/src/app/AppLayout.tsx`:
   - On mount and when the page becomes visible (with a profile/user), call
     `refreshPushSubscription()` so every app open refreshes `last_seen`.

   - Whenever `unreadChats` is refreshed (initial load, `plateia:chats`, `plateia:interested`
     navigation effects, etc.), call `syncAppBadge(unreadChats)` so OS badge stays in sync with the
     nav badge. `ChatThread`'s existing `markThreadRead` → `plateia:chats` path will clear both
     after opening a thread.

   - When the app becomes visible or the user navigates to `/chats` or `/chats/:threadId`, call
     `clearPushNotifications()` so a lingering summary notification cannot show a stale unread
     count after the user opens the app/chats.

8. Add unit tests under `app/src/lib/push/notifications.test.ts` for availability mapping, base64
   VAPID conversion, subscription payload validation, and badge/mocked lifecycle where practical.

9. Add E2E `app/e2e/push-notifications.spec.ts`:
   - Add a small local helper in `app/e2e/helpers/` using service-role client to query/delete
     `push_subscriptions` rows by endpoint, and make the admin client reusable.

   - Use Playwright `addInitScript` to fake installed standalone display mode, granted
     `Notification` permission, and an in-memory `PushManager` subscription (override
     prototype/registration methods as needed; do not require real FCM/APNs network).

   - Sign in/complete onboarding, go to Settings, toggle notifications on, assert one row exists
     for the user; toggle off, assert row gone; toggle on again, sign out, assert row gone and
     redirected to login.

   - Add `VITE_VAPID_PUBLIC_KEY` test value to the E2E job’s generated `.env.local` in CI.

   - Run: `make e2e`.

### Phase 4 — Hosted configuration, CI env, docs, manual verification

> Prerequisite: Phase 3 complete

1. Update `.github/workflows/ci.yml`:
   - Deploy job env: add `VITE_VAPID_PUBLIC_KEY: ${{ secrets.VITE_VAPID_PUBLIC_KEY }}` (add the
     repository secret once; `VITE_*` values are baked at build time).

   - E2E job local `.env.local`: include a non-empty test `VITE_VAPID_PUBLIC_KEY` (matching the
     fake flow; no production key).

   - Ensure deploy still deploys all Edge Functions including `push-dispatch`; if the CLI does not
     honor `verify_jwt: false` from config for this function, deploy `push-dispatch` explicitly
     without JWT verification in the deploy job.

2. Update `README.md` (and `CHECKLIST.md` beta ops notes if appropriate):
   - New env vars table entries: `VITE_VAPID_PUBLIC_KEY`, `PUSH_DISPATCH_SECRET`,
     `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`.

   - Local setup: `npm run vapid:generate`, put public key in `.env.local` and both keys + dispatch
     secret in `supabase/functions/.env`, run `make db-fresh` (which seeds local Vault config),
     start `make up`.

   - Hosted one-time setup:
     - generate permanent production VAPID keys; back them up; add public key as GitHub secret
       `VITE_VAPID_PUBLIC_KEY`.

     - `npx supabase secrets set PUSH_DISPATCH_SECRET=... VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=... VAPID_SUBJECT=mailto:noreply@getplateia.com --yes`
       (from `app/`).

     - create/update hosted Vault secrets
       `push_dispatch_url = https://neyifepkwurnflvlzkpo.supabase.co/functions/v1/push-dispatch`
       and `push_dispatch_secret` = same shared secret.

     - deploy functions and confirm missing/wrong `x-push-secret` returns 401/403 (not a gateway
       JWT error, which would mean `verify_jwt` is still on).

   - Note rollback: disable trigger or clear Vault entries; feature is additive and inert when no
     subscription/toggle is on.

3. Manual verification on a real phone against the hosted build:
   - Install the PWA on iOS (Standalone), enable Message notifications in Settings, allow
     permission.

   - With the app closed, send a message from another account; verify one notification shows
     sender/preview and tapping opens `/chats/<threadId>`; badge shows unread-thread count; opening
     the thread clears badge/unread.

   - With the app closed, create unread messages in a second thread; verify the previous
     notification is replaced (single summary) and shows `2 unread chats — latest from @handle`;
     tapping it opens `/chats`; opening one thread updates the badge and clears the summary.

   - Test Android installed PWA and a browser tab where the toggle should explain install is
     required rather than failing.

   - Verify production offline shell after the SW refactor: build/load, reload offline, and inspect
     that authenticated responses are not in cache.

## Testing Strategy

- **Unit (Vitest):**
  - `app/src/lib/push/dispatch.test.ts` — auth 401/403, config 503, validation 400,
    per-subscription attempts/outcomes, log sanitization.

  - `app/src/lib/push/protocol.test.ts` — SW payload parsing, 1-unread vs multi-unread notification
    title/body/target mapping, fixed summary tag, deep-link path validation, focused-thread
    suppression, preview truncation.

  - `app/src/lib/push/notifications.test.ts` — availability mapping, base64 URL conversion,
    subscription payload validation/mocked lifecycle.

  - Command: `cd app && npm run test:unit` or `make check`.

- **pgTAP:** `app/supabase/tests/009_push_notifications.sql` — queue delta/contract, sender
  exclusion, block exclusion, stale/missing subscription exclusion, multi-device one dispatch, RPC
  upsert/delete scoping, prune job, table ACL/no-policy, unread-count parity.
  - Command from repo root: `make db-fresh && make db-test` (or `make db-seed && make db-test`).

- **SQL formatting/lint:** `make fmt-sql && make check` (pg_format must pass).

- **Edge Function local smoke:** with `make up`, curl
  `POST http://localhost:54321/functions/v1/push-dispatch` with missing/wrong secret (expect
  401/403), then with valid secret and a fake subscription to a safe test endpoint; verify one
  sanitized log summary and no secret/body/endpoint/key leakage.

- **E2E:** `make e2e` — Settings toggle on/off and sign-out remove `push_subscriptions` rows; no
  existing specs should need behavior changes (update env setup only).

- **Build/offline:** `make build`; serve production build and verify shell reload offline + no
  authenticated caching.

## Success Criteria

- [ ] `make check` passes (ESLint, SQL format check, typecheck, Vitest, including new push tests).

- [ ] `make db-fresh && make db-test` passes with new pgTAP file verifying dispatch enqueue and
      exclusions, RPC lifecycle, prune, ACL, and unread count parity.

- [ ] Dispatch tests prove missing/wrong shared secret is rejected and every subscription in a
      valid payload is attempted/reported, with no body/endpoint/key/secret in logs.

- [ ] E2E proves turning notifications off and signing out both delete the device row.

- [ ] Local hosted-style smoke shows `push-dispatch` rejects gateway-invalid requests and accepts
      only the shared secret path.

- [ ] Production build keeps the offline shell intact; authenticated responses/coordinates are
      never cached; `/api/` denylist survives injectManifest.

- [ ] Manual phone test passes on an installed iOS PWA and Android PWA: one notification arrives
      with app closed, single unread thread opens that thread, multiple unread threads replace it
      with an `X unread chats` summary that opens Chats, badge matches unread threads, opening
      clears it.

- [ ] Production secrets flow is documented and no VAPID private key, shared secret, service-role
      key, message body, endpoint, or subscription key is committed or logged.

## Gotchas

- **Gateway JWT vs shared secret:** if `verify_jwt` remains true, Supabase returns 401 before the
  Edge Function runs, even though the trigger sends the right secret. Verify the config is honored
  in hosted deploy, not just locally.

- **Vault local vs hosted:** never put real secrets in migrations or seeds. Missing Vault values
  must make the trigger a harmless no-op (caught exception/no warning values), not fail inserts.

- **Trigger must never block/fail message insert.** Keep the whole decision/send enqueue in a
  caught block; use pg_net asynchronous queue, never a synchronous HTTP wait. Log no message
  content, endpoints, or keys.

- **pgTAP + pg_net:** keep tests in `BEGIN`/`ROLLBACK`; inspect `net.http_request_queue` inside the
  transaction before rollback so no real HTTP requests are delivered. Confirm the queue table/body
  representation in the local Supabase image before writing assertions.

- **RLS/grants:** new table is RPC-only; explicitly revoke table privileges after the new table is
  created (0002 only granted existing tables). Revoke internal trigger/helper functions from
  authenticated too.

- **Handle privacy:** only read sender handle in the trigger because that sender just sent a
  message; never include post text, coordinates, or sender/recipient user ids in the push payload.

- **Unread model:** use `_unread_thread_count_for()`; do not invent message counts. The payload
  count should reflect the state after the new insert; `mark_thread_read` and realtime still own
  clearing it. Keep badge sync on every `unreadChats` refresh.

- **Summary notifications:** always use fixed tag `plateia:unread-summary` so only one notification
  exists; `unread_count > 1` opens `/chats`, `unread_count === 1` opens `/chats/<threadId>`. Clear
  the summary when the app becomes visible or the user enters Chats so the old count cannot linger.
  Do not close it merely because `unreadChats` refreshes while the app is open on another screen —
  that would suppress an open-app notification.

- **Service worker:** with `injectManifest`, `self.__WB_MANIFEST` must exist; preserve precache
  globs/navigation fallback and never add a runtime cache for API/auth responses. `sw.js` must keep
  `Cache-Control: no-cache` via existing `_headers`.

- **Notification permission:** request only from the Settings tap; never on load/refresh. Denied
  permission cannot be re-prompted. iOS web push requires standalone/installed PWA and HTTPS.

- **Sign-out order:** delete server row before `supabase.auth.signOut()`; capture endpoint before
  `unsubscribe()`. On dead session/invalid token, still best-effort local unsubscribe and clear
  badge; row ages out.

- **Focus suppression:** service worker suppression compares focused window pathname to
  `/chats/${thread_id}`; when suppressed, do not overwrite the badge with the stale pre-read count.
  A focused thread only suppresses that push; other unread threads still count toward the summary.

- **VAPID permanence:** subscriptions are bound to the VAPID key pair. Generate production keys
  once, back them up, and never regenerate casually.

- **E2E push APIs:** real browser push subscription needs a push service and HTTPS; fake
  `Notification`/`PushManager`/standalone in Playwright, do not depend on network push delivery.

- **Deno Edge handler vs Vitest:** keep `handler.ts` free of `Deno.*` and npm imports so Vitest can
  import it; keep Deno-only imports in `index.ts`.
