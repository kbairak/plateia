# Plan: Plateia MVP

> Stack: **Vite + React (SPA)** front end, **Node/Express** API, **Supabase** backend, **Mapbox**
> geocoding (server-proxied). One Node process serves the built SPA and the `/api` routes. Product
> decisions are authoritative in `DESIGN.md`.

## Assumptions

- Application code lives in `app/`; `DESIGN.md` and `PLAN.md` stay at repository root. Use npm,
  Vite, React 18+, TypeScript strict, React Router, Tailwind, Express 4, and Node 22 LTS.

- MVP development targets **local Supabase** via the Supabase CLI/Docker. Hosted Supabase/Fly
  deployment is optional and covered under user-only setup. Google OAuth is optional; email
  magic-link is the required acceptance path.

- The SPA is same-origin with the API in both dev and prod: Vite proxies `/api` → Node in dev; in
  prod the Node process serves `app/dist` and `/api` from one origin. No CORS is configured.

- Auth is entirely client-side via `@supabase/supabase-js` (no `@supabase/ssr`, no SSR, no server
  sessions). The Node API verifies the Supabase access token per request.

- Mapbox Geocoding v6 is called only from the Node API with a server-only secret token. The browser
  never receives a Mapbox token.

- A Local post whose geocoding is unavailable may be saved with a typed `area_label` and null
  coordinates. It appears in `Near me` only on a case-insensitive exact `area_label` match with the
  viewer's profile area; it never appears in `Nearest` or `Remote`.

- The **language filter is a single searchable multi-select over the full ISO 639-1 list**, defaulting
  to the viewer's profile languages, with an explicit **"Any language"** that clears it. There is no
  implicit per-reach "auto" mode; the same selection applies to `Near me`, `Remote`, and `All`.
  `Nearest` is available only for `Near me`/`All`; Remote-only results always use `Recent`.

- Posts are browsed two ways over the same filtered query: **Cards** (swipe deck) or a scrollable
  **List** with inline Interested/Skip. The **Interested** nav item carries a live count badge.

- No post-editing UI in MVP. Reposting creates a new ID, so old skips do not suppress it.

- Public reads go through SQL functions that deliberately omit `posts.location` and
  `profiles.location`; direct reads of other users' rows are forbidden. This is how “no raw
  coordinates” is enforced rather than left to UI discipline.

- In-app notification = a newly started thread appears in the author's Chats list via
  refetch/realtime. No push, badges, or emails; shortlist additions notify no one.

- Message bodies ≤ 4,000 chars. Reports ≤ 20/user/day; posts ≤ 10/user/day. Limits enforced in
  Postgres, not only client-side.

- Node API rate limiting is **in-memory per process** for MVP (single instance). This is acceptable
  here and noted as a limitation; swap for a shared store if the API is ever run multi-instance.

## Codebase Context

- Greenfield: the repo currently contains only `DESIGN.md` and this plan. No existing source,
  tests, or conventions to preserve.

- `DESIGN.md` is authoritative; do not reintroduce titles, categories, request/offer kinds,
  payments, reviews, media, or a map UI.

- Layout: `app/` (Vite app root with `index.html`, `src/`), `app/server/` (Express API),
  `app/supabase/` (migrations/seed/tests), `app/e2e/` (Playwright).

- Security invariant: no API response, deck card, shortlist item, chat payload, or log may expose
  another user's raw coordinates. Return only `area_label` and a derived `distance_m`.

- `app/supabase/migrations/` is the source of truth for schema, RLS, triggers, functions, realtime
  publication, and expiry scheduling. Do not change schema only in Studio.

- `app/src/lib/domain/` holds pure, unit-testable rules (no Supabase imports); `app/server/` holds
  privileged server code (JWT verify, Mapbox, rate limiting).

## Phases

### Phase 0 — User-only account and environment setup

> Prerequisite: none. Requires the user's accounts/credentials/local apps. Never request or commit
> secrets.

1. Install/verify Node.js 22 LTS and Docker Desktop (Supabase CLI needs Docker running).

2. Create a Mapbox account and a **secret** token permitted for Geocoding. Save as
   `MAPBOX_SECRET_TOKEN`.

3. Optional (hosted only): create a Supabase project and note its ref/password. Local MVP needs no
   Supabase account.

4. Optional: enable Google OAuth in Supabase + create Google credentials. Do not block MVP on it.

5. Optional deployment: create a Node host account (Fly.io / Render / Railway). Deployment is not
   required for local acceptance.

6. After Phase 1 creates `.env.example`, copy it to `app/.env.local` and fill values (see Phase 1
   for the exact keys). `SUPABASE_SERVICE_ROLE_KEY` is used **only** by local E2E helpers and must
   never reach the client or a repo commit.

### Phase 1 — Scaffold Vite SPA + Node API + local Supabase

> Prerequisite: Phase 0 tools available; Mapbox may be configured later.

1. Scaffold the SPA:

   ```bash
   npm create vite@latest app -- --template react-ts
   cd app
   npm install react-router-dom @supabase/supabase-js zod motion express
   npm install -D tailwindcss @tailwindcss/vite vite-plugin-pwa vitest @testing-library/react @testing-library/jest-dom jsdom @playwright/test tsx concurrently dotenv @types/express @types/node supabase
   ```

2. Configure TypeScript with two configs: `tsconfig.json` (client, `noEmit`) and
   `tsconfig.server.json` (server, `module: NodeNext`, `outDir: dist-server`, `rootDir: server`).
   Set `"type": "module"` in `package.json`.

3. Configure Tailwind v4 via the `@tailwindcss/vite` plugin in `vite.config.ts`; add
   `src/index.css` with `@import "tailwindcss";`.

4. `vite.config.ts` essentials: `plugins: [react(), tailwindcss(), VitePWA({...})]`; dev proxy
   `server: { proxy: { '/api': 'http://localhost:8787' } }`; alias `@` → `src`.

5. Add scripts to `package.json`:

   ```json
   {
     "dev": "concurrently -k -n api,web \"npm:dev:api\" \"npm:dev:web\"",
     "dev:api": "tsx watch server/index.ts",
     "dev:web": "vite",
     "build": "tsc -b && vite build && tsc -p tsconfig.server.json",
     "start": "node dist-server/index.js",
     "lint": "eslint .",
     "typecheck": "tsc --noEmit && tsc -p tsconfig.server.json --noEmit",
     "test:unit": "vitest run",
     "test:e2e": "playwright test",
     "db:reset": "supabase db reset",
     "db:test": "supabase test db"
   }
   ```

6. Create `.env.example` (and `.env.local`, gitignored) with:
   - Client (Vite): `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`

   - Server: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `MAPBOX_SECRET_TOKEN`, `PORT=8787`

   - Test-only: `SUPABASE_SERVICE_ROLE_KEY` Load server env in `server/index.ts` via
     `dotenv.config({ path: '.env.local' })`. Document `npx supabase start`, `npx supabase status`
     (to fill the keys), and `npx supabase db reset` in `app/README.md`.

7. `npx supabase init`; in `supabase/config.toml` enable email signup/magic-link using local
   Inbucket; keep Google disabled unless credentials exist.

8. Conventions: domain constants in `src/lib/domain`, pages in `src/pages`, reusable components in
   `src/components`, server routes in `server/routes`, no `any` unless isolated with a comment.

### Phase 2A — Database schema, security, and domain functions ⟳ runs in parallel with Phase 2B

> Prerequisite: Phase 1 complete. Produces all SQL contracts consumed by later phases.

1. `supabase/migrations/0001_schema.sql`:
   - Enable `postgis`; create enums `post_status` (`open`,`closed`,`expired`) and `swipe_direction`
     (`interested`,`skipped`).

   - Tables matching `DESIGN.md`, plus `posts.hidden_at timestamptz` and `threads` canonical
     columns `participant_a`,`participant_b` with `participant_a < participant_b`.

   - UUID PKs (`gen_random_uuid()`), `created_at default now()`, FKs to `auth.users`, appropriate
     `on delete cascade` for owned data. Threads/messages must **not** be deleted when a post
     expires.

   - Checks: nonblank post text and `char_length(text) <= 500`; TTL window
     `created_at < expires_at <= created_at + interval '30 days'`; Remote ⇒ null location/area;
     nonblank ISO-639-1 `lang`; profile `languages` nonempty; nonblank message ≤ 4000 chars; no
     self-block; unique `(reporter_id, post_id)`; unique `(user_id, post_id)`; unique canonical
     thread per post/pair.

   - Indexes: GiST on `location`; `(status, expires_at)`; `(is_remote, nsfw, lang)`; swipe lookup;
     thread participants; `(messages.thread_id, created_at)`.

2. `0002_triggers.sql`:
   - Maintain `interested_count` only on transitions into/out of `interested`; duplicate inserts
     and `skipped` rows must not change it; clamp ≥ 0.

   - Maintain `report_count`; the third distinct report sets
     `hidden_at = coalesce(hidden_at, now())`; reports never unhide.

   - Set `posts.updated_at` on update.

3. `0003_rls.sql`:
   - RLS on every table. Profiles/posts allow direct `SELECT` only for the owner. Do not grant
     direct writes that could set `verified`, counters, `hidden_at`, author IDs, participants, or
     sender IDs.

   - Swipes/messages/threads/reports/blocks expose only rows the caller owns/participates in.
     Message insert requires `sender_id = auth.uid()`, thread membership, and no block either
     direction. Block insert requires `blocker_id = auth.uid()`.

   - Revoke function execution from `anon`; grant only intended functions to `authenticated`. Every
     `security definer` function sets `search_path = public, pg_temp` and rejects
     `auth.uid() is null`.

4. `0004_functions.sql` — RPCs:
   - `upsert_my_profile(handle, languages text[], location geography, area_label)` (safe fields
     only).

   - `create_post(text, ttl_seconds, nsfw, lang, is_remote, location geography, area_label)` —
     validates TTL against preset seconds `{3600,86400,259200,604800,1209600,2592000}`, enforces 10
     posts/24h, initializes counters/status, returns new ID.

   - `get_deck(p_reach, p_sort, p_radius_km, p_include_nsfw, p_languages text[] default null)` —
     returns **safe card fields only**: post id, text, lang, nsfw/remote flags, area label, rounded
     `distance_m` (nullable), created/expiry, author handle, interested count. Applies
     status/expiry/hidden, own-post, prior-swipe, bidirectional-block, reach, NSFW, language, and
     distance rules. `p_languages` is a simple set filter (`null`/empty = any language) applied to
     **all** reach modes — no per-reach branch. Radius clamped 1–100 km; default sort Recent.

   - `swipe_post(p_post_id, p_direction)` — verifies the post is eligible and not the caller's,
     inserts idempotently; raises `post_unavailable` if closed/expired/hidden.

   - `get_interested()` / `discard_interested(p_post_id)` — safe card fields for the caller's
     `interested` swipes on eligible posts; discard transitions to `skipped`.

   - `start_chat(p_post_id)` — requires an existing `interested` swipe and eligible post;
     canonicalizes participants; `insert ... on conflict` returns the existing/new thread id; never
     creates a second thread.

   - `get_my_threads()` / `get_thread(p_thread_id)` — participant-safe metadata, post excerpt,
     other handle, last-message preview/time, blocked state.

   - `close_post(p_post_id)` (author-only, `open → closed`) and `expire_posts()` (due
     `open → expired`, returns count).

5. `0005_realtime_expiry.sql`: add `messages` (and `threads` if used for list updates) to
   `supabase_realtime` idempotently; schedule `expire_posts()` every minute with `pg_cron` where
   available. **All read RPCs also check `expires_at > now()`** so correctness never depends on
   cron.

6. `supabase/seed.sql`: two confirmed local users (author + viewer) with Athens profiles and
   distinct handles/languages; representative Local/Remote, language, NSFW, expired, and near/far
   posts. Use `ST_Point(longitude, latitude)::geography` (longitude first).

7. Run and generate types:

   ```bash
   npx supabase start && npx supabase db reset
   npx supabase gen types typescript --local > src/lib/supabase/database.types.ts
   ```

### Phase 2B — SPA shell, routing, and reusable UI ⟳ runs in parallel with Phase 2A

> Prerequisite: Phase 1 complete. Produces visual/navigation primitives independent of the
> database.

1. `src/lib/supabase/client.ts`: create a singleton `createClient<ViteSupabase>` from
   `VITE_SUPABASE_URL`/`VITE_SUPABASE_ANON_KEY` with
   `auth: { persistSession: true, detectSessionInUrl: true, flowType: 'pkce' }`. Import the
   generated `Database` type.

2. `src/app/AuthProvider.tsx`: React context exposing `session`, `user`, `loading`, `signOut`;
   subscribe via `supabase.auth.onAuthStateChange`. Load the user's profile after auth.

3. `src/app/router.tsx`: `createBrowserRouter` with routes `/login`, `/auth/callback`,
   `/onboarding`, `/deck`, `/interested`, `/chats`, `/chats/:threadId`, `/post`, `/posts/mine`,
   `/settings`, `/offline`. Add `<RequireAuth>` and `<RequireProfile>` guard wrappers;
   `/onboarding` and `/auth/callback` are exempt from `RequireProfile` to avoid redirect loops.

4. `src/app/AppLayout.tsx`: mobile-first bottom navigation — **Deck, Interested, Chats, Post,
   Settings** — with visible text labels plus icons, safe-area padding, per-route loading/error
   states, and a **live count badge on the Interested item** equal to the shortlist size (hidden at
   zero).

5. `src/components/ui/`: accessible button, text field, textarea with remaining-count, a
   **searchable multi-select** (used for languages), toggle, slider, chips, dialog, empty/error
   states. Every swipe action must also have a real button; drag is never the only input.

6. `src/lib/domain/posts.ts` (`POST_TEXT_MAX = 500`, `TTL_OPTIONS`, `DEFAULT_TTL_SECONDS`,
   validators, expiry labels), `src/lib/domain/deck.ts` (reach/sort helpers, radius bounds), and
   `src/lib/domain/languages.ts` (**the full ISO 639-1 list** + label/`navigator.languages` mapping
   helpers). Prefer a maintained source over a hand-rolled list (e.g. the `iso-639-1` npm package or
   a checked-in JSON). No Supabase imports here.

7. Global mobile layout and neutral style: single centered card column, responsive desktop
   fallback, visible focus states, `prefers-reduced-motion` support.

### Phase 3 — Auth, Node API (Mapbox proxy), onboarding

> Prerequisite: Phases 2A and 2B complete.

1. `src/pages/Login.tsx` + `src/lib/auth.ts`: render an intro/login screen showing the name
   **Plateia** and tagline _"The neighborhood square."_ with the email field; call
   `signInWithOtp({ email, options: { emailRedirectTo:`${location.origin}/auth/callback`} })`; show
   a "check your email" state; do not reveal whether the email is registered. Sign-out lives in
   Settings.

2. `src/pages/AuthCallback.tsx`: on mount, ensure the PKCE session is established
   (`supabase.auth.exchangeCodeForSession` when a `code` param is present, else rely on
   `detectSessionInUrl`), then redirect to `/deck` or `/onboarding`.

3. Node API:
   - `server/index.ts`: load env; `express.json()`; mount `/api`; in production serve
     `express.static('dist')` with an SPA fallback that returns `index.html` for non-`/api` GETs;
     `GET /api/health`.

   - `server/lib/supabaseAuth.ts`: `requireUser` middleware — read `Authorization: Bearer <token>`,
     call `supabase.auth.getUser(token)` using a server anon client, attach `req.user`, else 401.
     This is the **only** auth check on the Node side; no cartesian data access.

   - `server/lib/rateLimit.ts`: in-memory per-user token bucket (documented as
     single-instance-only).

   - `server/routes/geocode.ts`: `POST /api/geocode` — require `requireUser`; validate `{ query }`
     (2–200 chars) with zod; rate-limit; call fixed URL
     `https://api.mapbox.com/search/geocode/v6/forward?limit=5` with the server token; return only
     `{ id, label, areaLabel, longitude, latitude }[]`; map upstream/network errors to 502,
     validation to 400; never log full addresses or the token.

4. `src/components/LocationField.tsx`: address input, explicit Search action calling `/api/geocode`
   (with the current access token), selectable candidates, selected area label, retry/error states.
   Coordinates stay in component state; never render a map.

5. `src/pages/Onboarding.tsx`: handle, required location (`LocationField`), required languages via
   the **searchable multi-select over the full ISO 639-1 list**, seeded from `navigator.languages`.
   Validate with zod, then call `upsert_my_profile`. Redirect to `/deck` only when the profile is
   complete. (No guest/no-profile path exists — see `RequireAuth`/`RequireProfile`.)

6. Settings: edit handle/location/languages; persist `Show NSFW`. Store it in a profile preference
   column/table if convenient; otherwise local storage is acceptable — but the deck RPC always
   receives the flag explicitly.

### Phase 4A — Compose + author post management ⟳ runs in parallel with Phases 4B and 4C

> Prerequisite: Phase 3 complete.

1. `src/pages/Post.tsx`: one 500-char textarea, TTL preset selector (default 7 days), NSFW
   checkbox, Local/Remote toggle, language defaulting to the first profile language, Local
   `LocationField` prefilled from profile.

2. Remote mode clears/disables location+area. Local mode permits an explicit area-only fallback
   **only** when the geocoder is unavailable; an ordinary "no results" blocks submit with an inline
   error.

3. Validate all fields client-side (zod) and again server-side at the RPC; call `create_post`;
   redirect to `/posts/mine`.

4. `src/pages/MyPosts.tsx`: list the author's posts with expiry/status, anonymous interested count,
   and a confirmed **Close post** action; closed/expired posts cannot reopen.

5. Preserve typed text after a failed submit; never log coordinates/addresses.

### Phase 4B — Deck, swipes, Interested shortlist ⟳ runs in parallel with Phases 4A and 4C

> Prerequisite: Phase 3 complete.

1. `src/pages/Deck.tsx` + `src/components/deck/DeckView.tsx`: controls `Near me | Remote | All`,
   distance slider (1–100, default 25), Recent/Nearest where valid, a **searchable language
   multi-select** (default = profile languages; "Any language" clears it), Show NSFW, and a
   **`Cards | List` view toggle**. Refetch by calling `get_deck` whenever filters or the view change.

2. `src/components/deck/PostList.tsx`: the **List** view — the same filtered posts as scrollable
   rows with inline **Interested**/**Skip** (and the same filter bar). Reuses `swipe_post`.

3. `src/components/deck/SwipeCard.tsx` with `motion`: horizontal drag threshold 120 px (skip left,
   interested right) plus labelled **Skip**/**Interested** buttons and keyboard activation; respect
   reduced motion; disable while a swipe mutation is pending.

4. Call `swipe_post`; remove the card only on success; prefetch a small queue. On
   `post_unavailable`, drop the card with "No longer available." Show a real empty state suggesting
   wider distance, `All`, or broader languages.

5. `src/pages/Interested.tsx`: `get_interested` → Recent-first safe cards with anonymous count,
   discard + confirm, and **Start chat**. Discard calls `discard_interested`.

6. **Start chat** calls `start_chat`, disables while pending, routes to `/chats/:threadId`. Repeat
   clicks/reloads return the same thread.

### Phase 4C — Reporting, blocking, expiry behavior ⟳ runs in parallel with Phases 4A and 4B

> Prerequisite: Phase 3 complete.

1. Report dialog on deck/shortlist cards with a short required reason; insert through the report
   path enforcing one report per user/post and 20/24h. Confirm without claiming moderator review.

2. **Block author** on cards and **Block user** in chats; insert via RPC with self-block
   prevention. Confirm bi-directional suppression of deck/shortlist visibility and new messages.

3. Blocked-state banner in an existing thread with the composer disabled; new sends must fail
   regardless of UI. Do not delete threads.

4. Verify expiry: seed a post one second out, observe it vanish from deck/shortlist after due time
   **without** cron, and confirm a started thread stays usable.

### Phase 5 — Live text chat

> Prerequisite: Phase 4B complete; Phase 4C block contracts available.

1. `src/pages/Chats.tsx`: `get_my_threads` → other handle, post excerpt, last-message preview/time,
   empty state; refetch on focus and on threads realtime events.

2. `src/pages/ChatThread.tsx`: participant-safe header + `<MessageList>`. Load latest 50 ascending;
   load older on demand. Autoscroll only when near the bottom.

3. `src/components/chat/MessageList.tsx`: subscribe with the browser Supabase client to
   `postgres_changes` inserts on `messages` filtered by `thread_id`; dedupe by UUID; append only
   messages for the open thread; unsubscribe on unmount.

4. On `CHANNEL_ERROR`/`TIMED_OUT`/disconnect, resubscribe with bounded backoff and refetch latest
   on recovery. Do not create duplicate subscriptions under React Strict Mode.

5. Send text via an insert that relies on RLS membership/block checks; optimistic message with a
   temporary id, reconciled to the server id; retry on failure. Enter sends, Shift+Enter newline;
   composer disabled when blocked.

### Phase 6 — Installable PWA + offline shell

> Prerequisite: all application routes exist.

1. Configure `vite-plugin-pwa` in `vite.config.ts`: `registerType: 'autoUpdate'`, manifest
   (`name: 'Plateia'`, `short_name: 'Plateia'`, `description: 'The neighborhood square.'`,
   `display: 'standalone'`, `start_url: '/deck'`, theme/background colors, 192/512 icons in
   `public/`), and Workbox `globPatterns` for the app shell.

2. Precache `/offline` and static shell/icons; `src/pages/Offline.tsx` explains that live
   posts/chats need connectivity and links back to Deck. Register the service worker with
   `virtual:pwa-register` in `src/main.tsx`.

3. Do **not** cache Supabase responses, authenticated HTML/data, `/api/geocode` responses, chat
   messages, or coordinates. Only static public assets + the offline shell belong in caches.
   Version and clean old caches on activate.

4. Verify in a production build (`npm run build && npm start`), because dev service-worker behavior
   is not acceptance evidence. Use Chrome installability/Lighthouse for manifest/service-worker
   checks; cmux's WKWebView is for functional UI checks, not offline emulation.

### Phase 7 — End-to-end verification in cmux + optional hosted release

> Prerequisite: Phases 4A–6 complete and tests passing.

1. Start everything: local Supabase running, then `cd app && npm run dev` in the background (Vite
   on `:5178`, API on `:8787`, `/api` proxied). Then:

   ```bash
   cmux identify --json
   OPEN_JSON="$(cmux --json browser open http://localhost:5178 --focus false)"
   SURFACE="$(printf '%s' "$OPEN_JSON" | jq -r '.surface_ref // .surface_id // empty')"
   cmux browser --surface "$SURFACE" wait --load-state complete --timeout-ms 15000
   cmux browser --surface "$SURFACE" snapshot --interactive
   ```

   Reuse the returned surface ref; re-snapshot after navigation; never guess a surface index.

2. Exercise the two-user flow in cmux: magic-link login via local Inbucket, onboarding, Local +
   Remote posts, filters, both swipe directions, shortlist prune, Start chat, live text exchange,
   report, block, close, expiry. Use viewport `390 844` for the mobile layout and labelled buttons
   (cmux is WKWebView — do not attempt CDP-only drag injection or offline emulation; verify drag +
   install/offline in Chromium separately).

3. Snapshot after every major DOM change; inspect error/empty/blocked states, not just happy paths.
   Never paste cookies, magic links, tokens, or private env values into logs.

4. Optional hosted release: build the SPA + server, deploy the single Node process to
   Fly/Render/Railway, run `npx supabase db push` against the hosted project, set env vars
   (`VITE_SUPABASE_*`, `SUPABASE_*`, `MAPBOX_SECRET_TOKEN`), configure production auth redirect
   URLs, and confirm installability over HTTPS.

## Testing Strategy

### Unit tests — Vitest

Create:

- `app/src/lib/domain/posts.test.ts`: 500-char boundaries, blank rejection, TTL
  presets/default/max, Remote location invariant, expiry labels.

- `app/src/lib/domain/deck.test.ts`: reach parsing, radius clamp, language set filtering
  (`null`/empty = any; a selected set filters across all reach modes), Recent/Nearest validity.

- `app/src/lib/domain/languages.test.ts`: the language list is non-empty and ISO 639-1-shaped;
  `navigator.languages` locales (e.g. `el-GR`) map to codes (`el`); unknown locales are ignored.

- `app/server/routes/geocode.test.ts` (supertest + mocked `fetch`): 401 without/with bad token, 400
  on invalid query, fixed Mapbox host/params, safe response mapping, upstream failure → 502, no
  token/coords in logs.

- `app/src/components/chat/message-list.test.tsx`: duplicate realtime ids render once; optimistic
  message reconciles; failed send shows retry. Run:

```bash
cd app && npm run test:unit
```

### Database/RLS tests — pgTAP via Supabase CLI

Create `app/supabase/tests/001_deck.sql`, `002_privacy_rls.sql`, `003_chat_safety.sql` covering:

- Distance include/exclude, Remote reach, language set filtering (`null`/empty = any) applied across
  all reach modes, NSFW opt-in, own/swiped/blocked/hidden/expired exclusion, Recent/Nearest ordering.

- Duplicate interested swipes don't increment; discard decrements once; third distinct report
  hides; closed posts can't be shortlisted.

- No non-owner can select raw post/profile coordinates; every deck/shortlist/thread function
  returns **no** coordinate column.

- Only participants read threads/messages; sender spoofing fails; blocks prevent sends both ways;
  Start chat requires interest and is idempotent; started threads survive expiry.

- Post/report rate limits and TTL constraints reject invalid writes. Run:

```bash
cd app && npx supabase db reset && npx supabase test db
```

### Browser E2E — Playwright

- `app/playwright.config.ts`: `webServer` runs `npm run dev` (Vite + API) with
  `url: 'http://localhost:5178'`, `reuseExistingServer: !process.env.CI`. `app/e2e/helpers/auth.ts`
  creates confirmed users via the **local** Admin API and establishes browser sessions; refuse to
  run unless `VITE_SUPABASE_URL` is the local Supabase URL (never use a service-role key against
  prod).

- `app/e2e/core-loop.spec.ts`: two users onboard; author creates nearby Local + Remote posts;
  viewer sees/skips/interests; **Interested nav badge** increments; Interested accumulates and
  prunes; **Cards/List toggle** shows the same posts both ways; Start chat creates one stable thread;
  two contexts exchange text; second Start chat doesn't duplicate.

- `app/e2e/filters-safety.spec.ts`: radius, Remote/All, **language multi-select** (add/remove/Any),
  NSFW opt-in, expired/closed disappearance, report auto-hide (three users), block suppression,
  blocked send rejection, and **no route is reachable while signed out**. Run:

```bash
cd app && npx playwright install chromium && npm run test:e2e
```

No pre-existing tests. Gates:

```bash
cd app && npm run lint && npm run typecheck && npm run test:unit && npm run build
```

## Success Criteria

- [ ] `npm run lint`, `npm run typecheck`, `npm run test:unit`, `npx supabase test db`,
      `npm run test:e2e`, and `npm run build` all pass from `app/`.

- [ ] Two fresh users onboard; one swipes both directions through the other's posts; decisions
      survive reload; right swipes land in Interested without opening chat.

- [ ] Multiple Interested posts accumulate and prune; only Start chat opens a stable thread; both
      users exchange text live; author sees an anonymous count before chat.

- [ ] `Near me`/`Remote`/`All`, radius, sort, the **language multi-select** (add/remove/Any), and
      Show NSFW produce the specified visibility in tests and browser inspection.

- [ ] Posts render identically filtered as **Cards** and as **List**; the **Interested** nav badge
      tracks the shortlist size.

- [ ] With no session, every app route redirects to login (no guest access).

- [ ] Expired/closed posts vanish from deck + Interested without cron timing dependence; existing
      threads persist.

- [ ] Three distinct reports auto-hide a post; blocking suppresses visibility and prevents new
      messages in both directions.

- [ ] DB tests + network inspection show no other user's raw coordinates ever leave Supabase, and
      Mapbox is reached **only** via `/api/geocode` with no token in the browser.

- [ ] Production build is installable as a PWA; `/offline` renders from the service-worker shell
      without caching authenticated data.

- [ ] Core flow visually exercised at 390×844 in cmux (including error/empty/blocked states) with
      no focus stealing.

## Gotchas

- PostGIS uses **longitude, latitude**. Reversing them can place valid-looking posts on another
  continent.

- Nullable location ≠ permission to return it. Never `select('*')` posts/profiles for other users
  and don't spread raw rows into props.

- Deck eligibility must include `expires_at > now()` in SQL even when `status = 'open'`; cron is
  cleanup, not correctness.

- The language filter is a **set** (`null`/empty = any) applied to every reach mode. Do not
  reintroduce a hidden per-reach "auto" default — that was the confusing behavior we removed.

- The language list must be the **full ISO 639-1 set** (a maintained source, not a hand-written
  shortlist), or remote posts will be unfilterable for most users.

- Supabase generated types may not infer RPC arg/return shapes perfectly; use the named return type
  rather than casting away errors.

- `security definer` functions are search-path-hijack sensitive: set
  `search_path = public, pg_temp`, qualify objects, and check `auth.uid()`.

- Realtime filters are not authorization; RLS must protect messages even if a client subscribes to
  a foreign thread id.

- React Strict Mode mounts effects twice in dev — unsubscribe channels and dedupe messages by UUID.

- Interested count belongs to swipes, not threads; Start chat must not create another interest, and
  discard decrements exactly once.

- Do not decrement interested count on expiry; hide via eligibility and keep the historical count.

- Expiry must not cascade-delete threads/messages — avoid FK cascades that violate this.

- Blocking is checked bi-directionally and at send time **in the database**; disabling the composer
  is not enough.

- A skipped post stays skipped for that post id; reposting creates a new id. Don't resurface on
  reload.

- PWA caching of authenticated responses leaks private data across users — keep offline support to
  the public shell.

- The Node API's per-user rate limit is in-memory per process; it resets on restart and is wrong if
  you scale to multiple instances. Fine for MVP; replace with a shared store before scaling.

- Serve the SPA fallback only for non-`/api` GETs, or you'll shadow API routes and 404 them.

- cmux is WKWebView: no CDP-only offline emulation or raw drag injection. Use buttons/snapshots
  there; verify install/offline/drag in Chromium.

- Local E2E service-role credentials are powerful: restrict helpers to localhost, never expose via
  `VITE_*`, responses, screenshots, or commits.
