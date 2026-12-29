# Roadmap: taking Plateia public

Five stages, in order: **M0 preparation → M1 private beta → M2 public PWA → M3 dev & moderation
tools → M4 mobile launch**. Each stage is independently useful — you can stop after any one and
still have a real product in front of real people.

**Prices are indicative (late 2026) and worth re-checking before you commit.** They're listed so
the _shape_ of the cost is visible: what's one-off, what recurs, and what scales with usage.

## Where the project stands today

|         |                                                                                                          |
| ------- | -------------------------------------------------------------------------------------------------------- |
| App     | Vite + React SPA, React Router, Tailwind v4, `vite-plugin-pwa` (offline shell, `display: standalone`)    |
| API     | One Node/Express process serving the SPA + `/api/health`; geocode is a Supabase Edge Function |
| Backend | Supabase: Postgres + PostGIS, Auth (**email code only**), Realtime, RLS on every table                   |
| Data    | 9 migrations, RLS-enforced, coordinates never leave the server                                           |
| Tests   | Vitest (unit), pgTAP (DB/RLS), Playwright (e2e) — `make check`, `make db-test`, `make e2e`               |
| Gaps    | No account deletion, no moderation UI, email is local-only (Mailpit)                                      |

---

# Milestone 0 — preparation (do these before anything else)

Foundations before a private beta. Nothing in M1 works without them.

- [x] **Put it in git and push to GitHub.** Blocks CI, preview deploys, and any sane rollback.
      `git init`, add a `.gitignore` check (`app/.env.local` must not be committed), push.

- [x] **CI** (already a README todo): on push run `make lint`, `make typecheck`, `make test`,
      `make db-seed && make db-test`, `make e2e`.

- [ ] **Domain + DNS.** Buy `getplateia.com`, put DNS on Cloudflare (free), and plan the split:
      apex = landing page, `app.getplateia.com` = SPA/PWA, `mail.getplateia.com` (or provider
      return-path) = email sending domain.

- [ ] **Real email delivery.** Local uses Mailpit. Supabase's built-in SMTP is explicitly not for
      production, so configure custom SMTP (Resend / Postmark / SES) and set SPF, DKIM and DMARC
      for the domain. **Sign-in is email-code only, so this is on the critical path — if email
      fails, nobody can sign in, beta included.**
  - [x] Branded code-only email template (`app/supabase/templates/magic_link.html`).

  - [x] Production email runbook + verify/outage checklist (`README.md` → _Production email_).

  - [ ] Blocked on domain, DNS and hosted Supabase: provider account, SPF/DKIM/DMARC records,
        hosted SMTP config and rate limits, real mailbox delivery tests.

- [ ] **Pick the Supabase region** close to your users (`eu-central`) — it can't be changed later
      without a migration. Create the project in M1.

---

# Milestone 1 — private beta

**Goal:** you and a couple of friends use the real deployed app — sign in with an emailed code,
post, swipe, chat — and give feedback. No public signup, install prompt, push or moderation console
yet.

## Steps

1. **Static hosting.** Deploy `landing_page/` at `getplateia.com` and `app/dist/` at
   `app.getplateia.com` on Cloudflare Pages (no production Node host). Configure the SPA fallback
   (`_redirects`), cache headers (`_headers`), and build-time `VITE_*` env vars. See README →
   _Deployment (static hosting)_.

2. **Production Supabase.** Create the project in `eu-central`, `supabase link`, apply migrations
   (`supabase db push`). Set `auth.site_url` and `auth.additional_redirect_urls` to the real domain
   in the hosted project — they currently point at `localhost:5178`, and this is exactly the class
   of bug you already hit locally with the magic-link port.

3. **Production env vars.** `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (build-time on Pages).
   Only `VITE_*` reaches the browser.

4. **Mapbox + geocode Edge Function.** Mapbox account + secret token; set it with
   `npx supabase secrets set MAPBOX_SECRET_TOKEN=...` and deploy `npx supabase functions deploy
   geocode`. Geocoding is optional (the UI degrades to area labels), but it's the difference between
   "pin my street" and "type Exarchia".

5. **Invite-only gate (optional for playtest).** Restrict signups to an allowlist (e.g. Supabase
   `before_user_created` hook or allowlist table/RPC checked before profile creation), so only
   invited testers can create accounts. Can be skipped when only sharing with a couple of friends.

6. **Retention purge.** Pick a window for expired posts (e.g. 30 days after expiry) and add a
   `pg_cron` purge job — `expire_posts()` exists, but nothing deletes rows yet.

7. **Backups.** Turn on Supabase daily backups and _test a restore once_. An untested backup is a
   rumour.

8. **Beta smoke-test:** sign in on a real phone with a real emailed code, post, swipe, chat, expire
   a post; check deliverability and latency. Collect feedback. (Single-instance rate limiting is
   fine for beta; shared store comes in M2.)

### Deployment & versioning strategy

- **One artifact per release.** Static SPA deploy + Supabase Edge Function deployments ship
  together; the landing page deploys separately. `VITE_*` values are baked in at build time.

- **Preview per PR** (optional): Cloudflare Pages preview deploys for the SPA; Supabase branching
  for a preview database is a paid feature, so a shared staging project is the cheaper route.

- **Migrations are expand → migrate → contract.** Always additive and backwards compatible, so the
  _old_ code keeps working while the _new_ code rolls out. Never rename a column in one step.

- **Order:** apply migrations first, then deploy code that needs them, then remove the old code in
  a later release.

- **Service worker updates are the sharp edge.** `registerType: 'autoUpdate'` means a new build can
  swap underneath a running session. Either keep the Supabase/Edge Function contract compatible for
  N-1 releases, or switch to `'prompt'` and show "new version — reload". Don't serve a new backend
  to an old cached SPA.

- **Rollback:** redeploy the previous static build (and previous Edge Function deployment if it
  changed). Migrations are additive, so a code rollback doesn't need a schema rollback.

- **Cache policy:** hashed assets immutable, `index.html` and the SW short-lived. Never cache
  authenticated responses or coordinates — the current workbox config already gets this right.

### Costs (Milestone 1)

| Item                 | One-off     | Recurring      | Notes                                                                                                   |
| -------------------- | ----------- | -------------- | ------------------------------------------------------------------------------------------------------- |
| Domain               | ~$12/yr     | —              | `.com`; `.app`/`.dev` similar and force HTTPS                                                           |
| DNS/CDN/WAF          | —           | $0             | Cloudflare free tier                                                                                    |
| **Supabase Pro**     | —           | **$25/mo**     | Free tier (500 MB) _pauses after 7 days idle_ and has no backups — not launchable                       |
| Static hosting (landing + app) | —    | $0        | Cloudflare Pages free tier; no Node host                        |
| Transactional email  | —           | $0 → $20/mo    | Resend free 3,000/mo (100/day); Postmark $15/mo for 10k; SES ~$0.10/1,000. **Every sign-in sends one.** |
| Mapbox geocoding     | —           | $0             | Free tier covers ~100k requests/mo; usage-based beyond                                                  |
| **Total**            | **~$12/yr** | **~$25–45/mo** | ~$310–550/yr                                                                                            |

Hidden costs: a weekend of DNS/TLS/SMTP debugging, and ongoing moderation time.

---

# Milestone 2 — public PWA ("save to home screen")

**Goal:** a stranger with the URL can install the app, sign in with an emailed code, post, swipe,
chat — with the install prompt, push notifications and multi-instance rate limiting live.

## Steps

1. **Moderation basics.** Reports already queue to `public.reports`, and three distinct reports
   auto-hide a post (`hidden_at`); blocking works. Until the M3 console exists, the operator
   reviews reports manually in Supabase Studio/SQL and acts as needed. App Store compliance
   comes in M4.

2. **The install prompt** (README todo). Detect app mode via
   `matchMedia('(display-mode: standalone)')` / `navigator.standalone`, branch per platform
   (`beforeinstallprompt` on Chromium, Share-sheet instructions on iOS), and remember dismissal in
   `localStorage`.

3. **Web push notifications** — free, and the point of installing on Android. The work:
   - **Service worker refactor.** `vite.config.ts` uses `vite-plugin-pwa` in its default
     `generateSW` mode, which can't host `push` / `notificationclick` handlers. Switch to
     `strategies: 'injectManifest'` with a custom `src/sw.ts`, keeping the existing precache globs,
     `navigateFallback` and the `/api/` denylist.

   - **`push_subscriptions` table** — `user_id`, `endpoint`, `p256dh`, `auth`, `platform`,
     `created_at`, `last_seen`; RLS for the owner, service role for the sender. One row per device.

   - **Sender** — a Supabase Database Webhook on `messages` INSERT → a Supabase Edge Function →
     `web-push` with VAPID keys. The function gains a shared-secret guard and the service role key.

   - **Permission UX** — must come from a tap (a Settings toggle), so **on iOS gate it on being
     installed**: in a Safari tab `Notification` is undefined and no request is possible.

   - **Deep link + badge** — the payload carries the thread id so `notificationclick` opens
     `/chats/<id>`, and `setAppBadge()` reuses `countUnreadThreads()`.

   - Gotchas: Safari **revokes the entire subscription** if a push doesn't end in a visible
     notification; never notify the sender; suppress when the recipient has that thread open; prune
     `410 Gone` endpoints; previews show on the lock screen, so offer a "hide preview" setting.

4. **PWA hygiene.** Real icons (`scripts/gen-icons.mjs` generates them; replace with a designed
   set), `name`/`short_name`/`theme_color`/`background_color`, a proper 404, and an offline story
   that degrades gracefully rather than showing stale data.

5. **Rate limiting that survives more than one instance.** The geocode Edge Function's token bucket
   (`supabase/functions/geocode/index.ts`) is in-memory per isolate — fine for local/playtest, wrong
   once multiple instances handle requests. Move it to a shared store.

6. **Public smoke-test:** sign in on a real phone, install it, post, chat, get a notification,
   expire a post.

### Costs (Milestone 2)

| Item                     | One-off | Recurring | Notes                                                       |
| ------------------------ | ------- | --------- | ----------------------------------------------------------- |
| Web push (VAPID)         | —       | $0        | FCM free, and web push needs **no** Apple Developer Program |
| **Total (on top of M1)** | —       | **$0/mo** | No new required recurring costs                             |

---

# Milestone 3 — dev & moderation tools

**Goal:** know when something breaks before users tell you, ship a fix in minutes, and act on
reports without SQL.

### Steps

1. **Moderation console.** Replace manual Supabase Studio review: report queue from
   `public.reports`, hide/remove/restore posts, suspend/ban/restore accounts, audit trail of
   moderator actions.

2. **Error tracking** (Sentry or equivalent) on both the SPA and the Node API, with **release
   tags** tied to the deployed commit and **source maps uploaded at build time** — otherwise stack
   traces are useless.

3. **Uptime + alerting** on the API and a synthetic sign-in check. Sign-in is the one flow where
   failure is total, so alert on it explicitly.

4. **Product analytics** (PostHog or similar): sign-in success rate, onboarding completion, deck →
   interest → chat funnel. Keep it privacy-respecting — **EU traffic generally needs consent for
   analytics**, which the app doesn't need today because it only uses `localStorage`; add consent
   UX before enabling it.

5. **Structured logs** from the API (the geocode Edge Function already logs upstream failures without
   the query or token — keep that discipline).

6. **Feature flags + kill switches** so a broken feature can be turned off without a deploy.

7. **Performance budgets**: the deck query is specified at p95 < 300 ms and chat delivery < 1 s in
   `DESIGN.md`. Measure them rather than hoping.

8. **Session replay** for the fiddly UI bugs (opt-in, masked inputs).

### Deployment & versioning strategy

- **Progressive delivery:** feature flags on for 1% → 10% → 100%, with a kill switch that doesn't
  require a release.

- **Every deploy is a release** in the error tracker, so regressions are attributable to a commit.

- **Error budgets:** if the error rate crosses a threshold, stop shipping features and fix.

- **Alerts that page a human** should be few and meaningful: sign-in failures, 5xx rate, DB
  connection saturation, email delivery failures. Everything else is a dashboard, not a page.

### Costs (Milestone 3)

| Item                        | Recurring    | Notes                                       |
| --------------------------- | ------------ | ------------------------------------------- |
| Error tracking              | $0 → $26/mo  | Sentry free 5k errors/mo; Team ~$26         |
| Product analytics           | $0 → usage   | PostHog free 1M events/mo, then metered     |
| Uptime monitoring           | $0 → $10/mo  | Free tiers cover a handful of checks        |
| Log retention               | $0 → $10/mo  | Axiom/Grafana Cloud free tiers are generous |
| **Total (on top of M1+M2)** | **$0–45/mo** |                                             |

---

# Milestone 4 — mobile launch (Capacitor + app stores)

**Goal:** the same app in Google Play and the App Store, with a release process that doesn't fork
the codebase.

### Steps

1. **Wrap the existing web build** with Capacitor. The web app stays the source of truth; the
   native projects are build artifacts, not a second codebase.

2. **Re-introduce link-based auth.** This is why it was deferred: inside a native shell you get
   real deep links, so **magic links and Google OAuth both work again** (see `DESIGN.md` →
   Deferred). If you offer Google, **Apple requires "Sign in with Apple" too.**

3. **Store accounts.** Apple Developer Program ($99/yr) and Google Play Console ($25 once). Budget
   time for identity verification on the Apple side.

4. **Signing.** Android keystore (back it up — losing it means losing the app), Apple certificates
   and provisioning profiles.

5. **Native polish:** splash screen, status bar, safe areas (the web layout already handles
   `env(safe-area-inset-bottom)`), hardware back button, and _no_ browser chrome.

6. **Swap the push transport to native.** Web push from Milestone 2 keeps working, but a wrapped
   app should send through **APNs and FCM** for reliable background delivery, badge counts and
   notification actions. The `push_subscriptions` table and the trigger stay; only the token format
   and the sender change. This is a real feature, not a checkbox: it needs server-side sending,
   token storage, and a notification-permission prompt that respects the user.

7. **Store compliance for user-generated content** — this is the part that gets apps rejected:
   - a way to **report** content (exists) and a way to **block** users (exists),

   - a **moderation process** and a contact (exists from M2/M3),

   - **account deletion in-app** (exists from M2; Apple requires it),

   - an age rating that reflects self-declared NSFW content,

   - a privacy policy URL and App Privacy / Data Safety declarations.

8. **Submit in stages:** internal testing → closed track / TestFlight → open → production.

### Deployment & versioning strategy

- **Web first, native second.** Ship and verify the web release, then build the native bundles from
  the same commit. Never let the two drift.

- **Two clocks.** JS/assets can be updated over the air; anything touching native code or plugins
  needs a store release. Plan features accordingly.

- **Support N-2 app versions.** Users don't update on day one, so the API must stay compatible with
  older clients — or you gate them. Add a `min_supported_version` check (config or RPC) and show a
  blocking "update to continue" screen instead of failing silently.

- **Staged rollouts.** Play staged percentage and App Store phased release; watch crash-free rate
  before going to 100%.

- **OTA updates** (optional) — Ionic Appflow (~$99/mo) or Capgo (~$12–30/mo, self-hostable for
  free). Worth it only once you're shipping often.

- **Versioning:** semver for the web app, with `versionCode`/`CFBundleVersion` bumped per store
  release; tag the commit that produced each store build.

### Costs (Milestone 4)

| Item                         | One-off | Recurring          | Notes                                                         |
| ---------------------------- | ------- | ------------------ | ------------------------------------------------------------- |
| Apple Developer Program      | —       | $99/yr (~$8.25/mo) | Required for TestFlight, App Store, APNs                      |
| Google Play Console          | $25     | —                  | One-time, lifetime                                            |
| Xcode Cloud builds           | —       | $0                 | 25 compute-hours/mo included with the Apple account           |
| GitHub Actions macOS runners | —       | $0 → usage         | Free for public repos; macOS minutes are 10× Linux on private |
| Native push transport        | —       | $0                 | APNs included with the Apple account; FCM free                |
| OTA live updates (optional)  | —       | $0–30/mo           | Capgo ~$12–30; self-hosted ~$0; Appflow ~$99                  |
| **Total (on top of M1–M3)**  | **$25** | **~$8–40/mo**      |                                                               |

Hidden costs: app review latency (days per round), likely one or two rejections on UGC policy, and
the ongoing burden of two more release pipelines.

---

# Running cost summary

| Scenario                                                                     | Monthly  | Yearly        |
| ---------------------------------------------------------------------------- | -------- | ------------- |
| **Lean** (Supabase Pro, free static hosting, free tiers everywhere, no stores) | ~$25–35  | ~$300–400    |
| **Public PWA + stores** (adds Apple, cheap OTA, free observability)          | ~$40–60  | ~$500–700     |
| **Comfortable** (paid Sentry/analytics, OTA, bigger host, email at volume)   | ~$80–120 | ~$1,000–1,400 |

Scale drivers, in order of when they'll bite: **emails sent** (one per sign-in), **Supabase tier**
(database size and egress), **Mapbox** (past ~100k geocodes/mo), then Edge Function invocations.

---

# Risks worth naming now

- **Email deliverability is a launch blocker.** Code-only sign-in means no SMTP, no users — beta
  included. Set up SPF/DKIM/DMARC early and monitor bounces.

- **App Store review of user-generated content.** Reports and blocking exist, but without a
  moderation process this is the most likely rejection.

- **The service worker can serve a stale app to a new API.** Decide the update UX before launch,
  not after the first incident.

- **Rate limiting is single-instance today.** It silently stops protecting you the moment you run
  two (fixed in M2).

- **`expires_at` filtering is correct, but expired rows accumulate forever.** Fine at 10k posts,
  not forever — purge job lands by M1/M2.

- **The NSFW self-tag relies on reports.** That's a deliberate product decision (see `DESIGN.md`),
  but it's also a store-review and trust-and-safety liability — plan the reactive path.
