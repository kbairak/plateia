# Plateia

> **Plateia** — _the neighborhood square._
>
> A Tinder-style mobile PWA for a local "help board": post a short help request or offer, swipe
> through what's around you (or reach people anywhere), shortlist what you like, and open a chat
> when you're ready. Inspired by the Greek short story about physical πίνακες βοήθειας.

- Browse as **Cards** (swipe) or a scrollable **List**, filtered by reach (`Near me` / `Remote` /
  `All`), distance, and language.

- Posts are **free text + a TTL + an NSFW flag** — no titles, no categories. Local or Remote.

- Right-swipe adds to an **Interested** shortlist; **Start chat** opens a live, text-only thread.

- Post authors can add a subset of chatters to **one group chat per post**.

- TTL expiry, Web Push notifications, and an installable PWA.

Product decisions live in [`DESIGN.md`](./DESIGN.md); the implementation plan is
[`PLAN.md`](./PLAN.md); taking it public is [`ROADMAP.md`](./ROADMAP.md).

---

## Stack

| Layer    | Tech                                                                             |
| -------- | -------------------------------------------------------------------------------- |
| Frontend | Vite + React (SPA), React Router, Tailwind v4, `vite-plugin-pwa`                 |
| API      | Supabase Edge Functions (geocode); no production Node process                    |
| Backend  | Supabase: Postgres + PostGIS, Auth (emailed code), Realtime, RLS, Edge Functions |
| Tests    | Vitest (unit), pgTAP (DB/RLS), Playwright (e2e)                                  |

Production is two static sites: the landing page at `getplateia.com` and the SPA/PWA at
`app.getplateia.com`. The browser talks directly to Supabase for auth/data/realtime and to the
authenticated `geocode` Edge Function; the Mapbox token stays server-side. The Node/Express process
is only kept for local production-build preview (`npm start`).

---

## Repository layout

```
help_tinder/
├── DESIGN.md                 # what/why (authoritative)
├── PLAN.md                   # implementation plan
├── ROADMAP.md                # taking it public: milestones, deploy strategy, costs
├── TRANSLATING.md            # Transifex/catalog workflow for app + landing
├── README.md                 # this file
├── Makefile                  # repo-root wrapper over the app's npm scripts (`make help`)
└── app/
    ├── src/                  # React app (pages, components, domain logic, supabase client)
    ├── server/               # local preview only: dist/ + /api/health (not deployed)
    ├── supabase/             # migrations, seeds, pgTAP tests, templates, Edge Functions, config
    ├── e2e/                  # Playwright specs + helpers
    ├── scripts/gen-icons.mjs # generates PWA PNG icons (no image deps)
    ├── public/               # icons + favicon
    └── ...config files
```

---

## Prerequisites

- **Node.js 20+** and npm

- **Docker Desktop** (running) — required by the Supabase CLI for the local stack

- **Supabase CLI** — used via `npx`, no global install needed

- A **Mapbox secret token** — optional; only needed for address search. Posting by area label works
  without it.

- **pgFormatter** (`pg_format`) — required for `make lint-sql` / `make fmt-sql`. Install with
  `brew install pgformatter` on macOS, or from <https://github.com/darold/pgFormatter>.

---

## Setup

All commands run from `app/`.

```bash
cd app

# 1. Install dependencies
npm install

# 2. Create your env files
cp .env.example .env.local
cp supabase/functions/.env.example supabase/functions/.env   # add MAPBOX_SECRET_TOKEN for address search

# 3. Start the local Supabase stack (Postgres, Auth, Realtime, Studio, Mailpit)
npx supabase start

# 4. Copy the printed API URL + anon key into .env.local
npx supabase status

# 5. Apply migrations — leaves a clean, empty database (no seed rows)
npm run db:reset

# 6. (Optional) load the demo users + posts
npm run db:seed

# 7. Run the app (Vite on :5178, API on :8787)
npm run dev

# 8. (Separate terminal) serve the geocode Edge Function locally
npm run functions:serve
```

Or from repo root, one command starts local Supabase + API + web + Edge Functions:

```bash
make up   # same as `npm run dev:all` from app/
```

Open **<http://localhost:5178>**.

### Signing in for the first time

- **Passwordless dev login (local only):** set `VITE_DEV_LOGIN=true` in `app/.env.local` and
  restart `npm run dev`. Enter an email on `/login`; the account is created if needed and you go
  straight to onboarding or the deck. It uses the local Supabase service role from `.env.local`,
  refuses non-local Supabase URLs, and its endpoint exists only under the Vite dev server. With the
  flag enabled, a dev-only top banner lets you switch between local profile handles by signing out
  and back in as the selected user. Set the flag to `false` (or remove it) and restart to turn both
  off. Never set it in CI/production.

- **Quick dev users (local only):** run `make dev-users COUNT=5` from the repo root to create confirmed
  local accounts with handles `a`–`e` and emails `a@gmail.com`–`e@gmail.com`; default is 3 and max is
  26. User `a` is also added to the moderator allowlist. Requires local Supabase and
  `VITE_DEV_LOGIN=true`; refuses hosted Supabase URLs.

- **Email code:** enter any email on the login screen, then read the 6-digit code in **Mailpit** at
  <http://127.0.0.1:54324> and type it in. Sign-in is **code-only by design** — an emailed _link_
  opens a different browser context than an installed PWA (Safari on iOS), which breaks both the
  PKCE verifier and the stored session; a typed code works on web, Android and iOS alike.

- **Seed users** (`npm run db:seed`, password `password123`):
  - `author@example.com`

  - `viewer@example.com`

  With `npm run db:seed:play` you also get `user001@example.com` … `user300@example.com`, same
  password — spread across Thessaloniki, Patras, Larissa, Heraklion, Volos, Ioannina, Chania and
  Rhodes.

The first sign-in goes through onboarding (display name, area, languages), then lands on the deck.

### Seeding (test fixture vs. playtest data)

`npm run db:reset` deliberately **does not** seed: it reapplies the migrations and leaves a
completely empty database. There are two seeds, loaded on demand:

| Seed                   | File                                         | Contents                                                                                                                                                                  |
| ---------------------- | -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `npm run db:seed`      | `supabase/seeds/test.sql` + `push_local.sql` | The small deterministic fixture the pgTAP suite is written against: two named users (`martha`, `you`) + 8 posts, at fixed ids, plus the local-only Vault dispatch config. |
| `npm run db:seed:play` | the above **+** `seeds/play.sql`             | Adds ~300 synthetic users (`user001`…`user300`, all password `password123`) across 8 of Greece's largest cities, plus ~500 filler posts.                                  |

```bash
npm run db:seed          # test fixture only — run this before `db:test`
npm run db:seed:play     # fixture + bulk data, for browsing a busy deck
npm run db:fresh         # db:reset, then db:seed
npm run db:fresh:play    # db:reset, then db:seed:play
```

The two are independent: `seeds/play.sql` only ever deletes/recreates the `user###@example.com`
accounts, so it never disturbs the fixture the tests rely on. Switching from play back to a clean
fixture is `npm run db:fresh`.

Both are applied by piping SQL into the local Postgres container with `psql`
(`docker ps -qf name=supabase_db_`), so they need no host `psql` install and no Supabase CLI, and
both are idempotent. Auto-seeding during `db reset` is switched off in `supabase/config.jsonc`
(`migrations.seed.enabled: false`).

Playtest cities are all well over 100 km from Athens (where the demo users live), so the demo
viewer's `Near me` deck is untouched by the bulk data — see `seeds/play.sql` for why. Reach the
bulk via the `Remote` / `All` chips, or by pointing your profile at one of those cities.

### Local service URLs

| Service          | URL                                                                |
| ---------------- | ------------------------------------------------------------------ |
| App (Vite)       | <http://localhost:5178>                                            |
| API (Express)    | <http://localhost:8787>                                            |
| Supabase API     | <http://127.0.0.1:54321>                                           |
| Edge Functions   | <http://127.0.0.1:54321/functions/v1/> (`npm run functions:serve`) |
| Supabase Studio  | <http://127.0.0.1:54323>                                           |
| Mailpit (emails) | <http://127.0.0.1:54324>                                           |
| Postgres         | `postgresql://postgres:postgres@127.0.0.1:54322/postgres`          |

---

## Environment variables (`app/.env.local`)

| Variable                    | Scope                | Description                                                                             |
| --------------------------- | -------------------- | --------------------------------------------------------------------------------------- |
| `VITE_SUPABASE_URL`         | client               | Supabase API URL (`npx supabase status`)                                                |
| `VITE_SUPABASE_ANON_KEY`    | client               | Supabase anon key                                                                       |
| `VITE_DEV_LOGIN`            | client + dev server  | Local-only passwordless email login; `true` enables it, unset/`false` disables it       |
| `VITE_VAPID_PUBLIC_KEY`     | client               | **Public** Web Push VAPID key, baked in at build time                                   |
| `MAPBOX_SECRET_TOKEN`       | Edge Function secret | **Secret** Mapbox token in `supabase/functions/.env`; hosted via `supabase secrets set` |
| `PUSH_DISPATCH_SECRET`      | Edge Function secret | Shared secret sent by the database trigger to `push-dispatch`                           |
| `VAPID_PUBLIC_KEY`          | Edge Function secret | Web Push VAPID public key (same value as `VITE_VAPID_PUBLIC_KEY`)                       |
| `VAPID_PRIVATE_KEY`         | Edge Function secret | **Secret** Web Push VAPID private key; never commit                                     |
| `VAPID_SUBJECT`             | Edge Function secret | VAPID contact subject, e.g. `mailto:noreply@getplateia.com`                             |
| `MODERATION_EMAIL_DISPATCH_SECRET` | Edge Function secret | Internal shared secret for the moderation email worker                          |
| `RESEND_API_KEY`            | Edge Function secret | **Secret** Resend API key; server-only, never bundled or committed                      |
| `PORT`                      | server               | API port (default `8787`)                                                               |
| `SUPABASE_SERVICE_ROLE_KEY` | **test/dev only**    | Local E2E helpers and passwordless dev login. Never ship or commit                      |

`.env.local` and `supabase/functions/.env` are git-ignored. `VITE_*` values are embedded in the
client bundle; the others are not.

---

## Scripts

Run from `app/`. From the repo root, `make help` lists these as targets — `make dev`, `make check`,
`make db-fresh-play`, …

| Command                   | What it does                                                                |
| ------------------------- | --------------------------------------------------------------------------- |
| `npm run dev`             | Vite + API together (`concurrently`)                                        |
| `npm run dev:all`         | Local Supabase + Vite + API + Edge Functions together                       |
| `npm run build`           | Typecheck, build the SPA, compile the server → `dist/`, `dist-server/`      |
| `npm start`               | Run the single Node process (serves `dist/` + `/api`)                       |
| `npm run lint`            | ESLint                                                                      |
| `npm run typecheck`       | `tsc --noEmit` for client and server                                        |
| `npm run test:unit`       | Vitest (domain logic)                                                       |
| `npm run test:e2e`        | Playwright (boots the app against local Supabase)                           |
| `npm run functions:serve` | Serve Supabase Edge Functions locally (needs local stack running)           |
| `npm run vapid:generate`  | Print a fresh Web Push VAPID public/private key pair                        |
| `npm run db:reset`        | Re-apply migrations → clean, empty database (no seed)                       |
| `npm run db:seed`         | Load the test fixture (`supabase/seeds/test.sql`) — needed before `db:test` |
| `npm run db:seed:play`    | Load the fixture **plus** ~300 users / ~500 posts (`seeds/play.sql`)        |
| `npm run db:fresh`        | `db:reset` then `db:seed` — clean rebuild plus the test fixture             |
| `npm run db:fresh:play`   | `db:reset` then `db:seed:play` — clean rebuild plus bulk data               |
| `npm run db:test`         | pgTAP DB/RLS tests                                                          |
| `npm run db:types`        | Regenerate `src/lib/supabase/database.types.ts`                             |

---

## Testing

```bash
cd app

npm run lint && npm run typecheck && npm run test:unit   # static + unit
npx supabase test db                                    # pgTAP (DB, RLS, RPC behaviour)
make -C .. lint-sql                                     # SQL formatting check (pg_format)
npx playwright install chromium && npm run test:e2e     # end-to-end
```

- **Unit (Vitest)** — post validation, TTL presets, deck/language helpers.

- **pgTAP** — deck filtering (reach/language/NSFW/expiry), RLS (users can't read each other's
  rows), and that no read RPC ever returns coordinates.

- **Playwright** — full two-user loop, language filter, NSFW opt-in, and the no-guest guard. E2E
  helpers refuse to run unless Supabase is local.

---

## Mapbox

Address search calls the authenticated Supabase Edge Function `geocode`
([`app/supabase/functions/geocode/index.ts`](./app/supabase/functions/geocode/index.ts)), which
verifies the caller's JWT, rate-limits per user, and calls Mapbox with `MAPBOX_SECRET_TOKEN`.

- **Local:** put the token in `app/supabase/functions/.env` (copy `.env.example`) and run
  `npm run functions:serve`.

- **Hosted:** `npx supabase secrets set MAPBOX_SECRET_TOKEN=...`, then
  `npx supabase functions deploy geocode`.

Without a token, the function returns `503` and the UI falls back to area-label-only posting — so
the app is fully usable with no Mapbox account.

---

## PWA

The production build is installable (`display: standalone`, icons, service worker with an offline
shell). Verify with a production build, not the dev server:

```bash
npm run build && npm start     # then open http://localhost:8787
```

Authenticated responses and coordinates are never cached — only the public shell.

### Web Push notifications

Notifications are available when the PWA is installed and enabled in Settings. A trigger on
`messages` calls the stateless `push-dispatch` Edge Function through `pg_net`; the service worker
shows one summary notification (`X unread chats` for multiple unread threads).

- **Local setup:**
  1. `npm run vapid:generate` once. Put the public key in `app/.env.local` as
     `VITE_VAPID_PUBLIC_KEY` and both keys in `app/supabase/functions/.env` as `VAPID_PUBLIC_KEY` /
     `VAPID_PRIVATE_KEY` (plus `VAPID_SUBJECT` and
     `PUSH_DISPATCH_SECRET=local-dev-push-dispatch-secret`).

  2. `make db-fresh` seeds `push_dispatch_url` / `push_dispatch_secret` into local Vault via
     `supabase/seeds/push_local.sql` (URL defaults to `host.docker.internal:54321`).

  3. `make up` and run `npm run functions:serve` if not already part of `make up`.

- **Hosted one-time setup:**
  - Generate permanent production VAPID keys once; back them up. Treat them as permanent: changing
    them invalidates every existing subscription.

  - Add the public key as the GitHub Actions secret `VITE_VAPID_PUBLIC_KEY`.

  - From `app/`:
    `npx supabase secrets set PUSH_DISPATCH_SECRET=... VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=... VAPID_SUBJECT=mailto:noreply@getplateia.com --yes`.

  - Create hosted Vault secrets
    `push_dispatch_url = https://neyifepkwurnflvlzkpo.supabase.co/functions/v1/push-dispatch` and
    `push_dispatch_secret` equal to `PUSH_DISPATCH_SECRET`.

  - Deploy functions (`supabase functions deploy --remote=... --use-api`; CI also deploys
    `push-dispatch` with `--no-verify-jwt`, and the handler validates `x-push-secret` itself).

- **Troubleshooting:** missing Vault entries or function secrets make the trigger a harmless no-op
  and `push-dispatch` return 503/401/403 rather than failing message inserts.

---

## Privacy & security notes

- **No guest access** — every app route requires a signed-in user.

- **Coordinates never leave the server**: deck/shortlist/thread RPCs return no coordinate column
  (enforced by RLS + covered by pgTAP tests). Exact location is shared by humans in chat, not by
  the app.

- **Posters are anonymous while browsing**: the deck and shortlist RPCs return no author handle at
  all, and a handle is revealed in a chat only after that person has replied.

- **The Mapbox token is server-only** (Supabase Edge Function secret).

- The geocode Edge Function's rate limiter is **in-memory per isolate** — fine for local/playtest;
  swap for a shared store before relying on it at scale.

- TTL expiry is a `pg_cron` job, but reads also filter on `expires_at > now()`, so correctness
  never depends on cron.

---

## Moderation inbox (internal)

`/moderation` is a hidden, unlinked, desktop-focused, English-only triage view for post and message
report cycles, defaulting to open cycles with cycle/email filters (All/Dismissed/Actioned and
Needs attention/Failed/Accepted/No emails). Moderators can dismiss or mark actioned open cycles,
hide/restore reported posts and messages, warn a target once per cycle, and suspend/lift or
ban/unban report-linked accounts; every action is audited atomically and re-checks the private
`public.moderation_allowlist` table (RLS enabled, no client policies or table privileges).
Revocation takes effect on the next request. Suspended and banned users are fully locked out of
normal app data and see `/account-blocked` with their standing, access recheck, sign-out, and
account deletion; restrictions do not automatically hide content or resolve report cycles.

Confirmations for Suspend, Ban, Hide post, Hide message, Dismiss, and Mark actioned include an
**unchecked by default** option to queue an English plain-text email to the target or reporters.
Restore, Lift suspension, and Unban never send email. Warn user is a standalone email action
limited to once per report cycle (delivery retries reuse its outbox row). Every intended email is
one private outbox row linked to its cycle and moderation action; cycle details show recipient
handle, kind, status, attempts, latest error, timestamps, and Retry for failed rows. Email status
stops at **Accepted** (Resend accepted the message), never "Delivered"; there are no delivery or
bounce webhooks.

Grant or revoke access manually in SQL (Studio SQL editor, local or hosted):

```sql
-- Grant by auth user email.
INSERT INTO public.moderation_allowlist(user_id)
SELECT id FROM auth.users WHERE email = 'moderator@example.com'
ON CONFLICT (user_id) DO NOTHING;

-- Revoke.
DELETE FROM public.moderation_allowlist
WHERE user_id = (
  SELECT id FROM auth.users WHERE email = 'moderator@example.com'
);
```

Non-moderators see the normal Not Found experience. Unauthenticated visits to `/moderation` follow
the normal `/` -> login flow. The screen is intentionally not localized and has no links from the
normal app navigation.

For Studio operations, use the same audited RPCs as the UI with transaction-local moderator claims
(Studio's SQL editor has no end-user JWT by default). Raw report-cycle or post-state table updates
bypass authorization, locking, validation, and audit insertion and are unsupported:

```sql
BEGIN;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claims =
  '{"sub":"<allowlisted-moderator-auth-user-uuid>","role":"authenticated"}';

-- Resolve an open report cycle ('dismissed' or 'actioned'). Optional third flag emails reporters.
SELECT public.moderator_resolve_report_cycle('<report-cycle-uuid>', 'dismissed', TRUE);

-- Hide or restore a report-linked post. Optional third flag emails the author (hide only).
SELECT public.moderator_set_post_hidden('<post-uuid>', TRUE, TRUE);
SELECT public.moderator_set_post_hidden('<post-uuid>', FALSE);

-- Hide or restore a report-linked message. Hidden bodies are redacted for all normal participants.
SELECT public.moderator_set_message_hidden('<message-uuid>', TRUE, TRUE);
SELECT public.moderator_set_message_hidden('<message-uuid>', FALSE);

-- Restrict/unrestrict a report-linked author or message sender. Suspension is 1-30 days; ban is indefinite.
-- Optional final flag emails the target on suspend/ban only; lift/unban never email.
SELECT public.moderator_suspend_user('<user-uuid>', 7, TRUE);
SELECT public.moderator_lift_suspension('<user-uuid>');
SELECT public.moderator_ban_user('<user-uuid>', TRUE);
SELECT public.moderator_unban_user('<user-uuid>');

-- Standalone warning email, once per report cycle (open or resolved).
SELECT public.moderator_warn_user('<report-cycle-uuid>');

-- Retry a failed outbox email; requeues the same row/key without incrementing attempts.
SELECT public.moderator_retry_email('<moderation-email-uuid>');
-- Users can read their own standing while restricted:
SELECT * FROM public.get_my_account_standing();
COMMIT;
```

### Moderation email delivery

Moderation actions commit state, audit, and outbox intent atomically. A `pg_cron` job calls the
internal `moderation-email-dispatch` Edge Function every minute via `pg_net` using Vault secrets;
the worker claims queued rows with leases (`claim_moderation_email_batch`), resolves recipient
addresses server-side, sends through Resend with a stable idempotency key, and records
accepted/failed/cancelled status. Failed rows require manual Retry; stale `sending` leases become
failed after five minutes. Sender is `Plateia <no-reply@getplateia.com>` with Reply-To
`info@getplateia.com`.

- **Local setup:** `make db-fresh` seeds local Vault `moderation_email_dispatch_url`
  (`http://host.docker.internal:54321/functions/v1/moderation-email-dispatch`) and
  `moderation_email_dispatch_secret` via `supabase/seeds/moderation_email_local.sql`. Put
  `MODERATION_EMAIL_DISPATCH_SECRET=local-dev-moderation-email-dispatch-secret` and a test or empty
  `RESEND_API_KEY` in `app/supabase/functions/.env`. With no Resend key the function returns 503
  before claiming rows, so tests never send real mail.

- **Hosted one-time setup:**
  - From `app/`:
    `npx supabase secrets set MODERATION_EMAIL_DISPATCH_SECRET=... RESEND_API_KEY=... --yes`
    (`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are provided by the Edge runtime).
  - Create hosted Vault secrets
    `moderation_email_dispatch_url = https://neyifepkwurnflvlzkpo.supabase.co/functions/v1/moderation-email-dispatch`
    and `moderation_email_dispatch_secret` equal to `MODERATION_EMAIL_DISPATCH_SECRET`.
  - Deploy with `npx supabase functions deploy moderation-email-dispatch --no-verify-jwt` (CI does
    this too; the handler validates `x-moderation-email-secret` itself).

- **Troubleshooting:** missing Vault entries make the cron enqueue a no-op; missing function
  secrets make the worker return 503 before claiming. To roll back dispatch, disable the
  `plateia_moderation_email_dispatch` cron job; queued rows and audit history are preserved.

---

## Deployment (static hosting)

No production Node host. Two static sites on Cloudflare Pages + Supabase backend:

```
getplateia.com       → landing_page/dist/ (static localized pages)
app.getplateia.com   → app/dist/ (SPA + PWA)
mail.getplateia.com  → email DNS (SPF/DKIM/DMARC)
Supabase             → Auth / Postgres / Realtime / geocode + push-dispatch + moderation-email-dispatch Edge Functions
```

### App — Cloudflare Pages

- Project root directory: `app`

- Build command: `npm run build`

- Build output directory: `dist`

- Environment variables (build-time): `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`,
  `VITE_VAPID_PUBLIC_KEY`

- Translation builds also require the GitHub Actions secret `TX_TOKEN`; CI pulls reviewed
  translations before building (see [`TRANSLATING.md`](TRANSLATING.md)).

- Custom domain: `app.getplateia.com`

- `app/public/_redirects` adds the SPA fallback; `app/public/_headers` keeps `index.html`/`sw.js`
  uncached and hashed assets immutable. Both are copied into `dist/` by Vite.

- Supabase Auth `site_url` and `additional_redirect_urls` must include
  `https://app.getplateia.com`.

- Deploy the Edge Functions separately:
  `npx supabase secrets set MAPBOX_SECRET_TOKEN=... PUSH_DISPATCH_SECRET=... VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=... VAPID_SUBJECT=... MODERATION_EMAIL_DISPATCH_SECRET=... RESEND_API_KEY=... --yes`
  then `npx supabase functions deploy geocode`,
  `npx supabase functions deploy push-dispatch --no-verify-jwt`, and
  `npx supabase functions deploy moderation-email-dispatch --no-verify-jwt`.

### Landing — Cloudflare Pages

- Build step: `npm --prefix app run landing:build` (also part of `npm --prefix app run build`).
  Compiles Nunjucks templates + enabled locale catalogs into `landing_page/dist/`.

- Deploy `landing_page/dist/` directly:
  `npx wrangler pages deploy landing_page/dist --project-name plateia-landing` (or connect the repo
  in Pages with build command `npm --prefix app run landing:build` and output directory
  `landing_page/dist`).

- Custom domain: `getplateia.com`

- All CTAs point at `https://app.getplateia.com`.

- Deployed automatically by CI on push to `main` when landing source/catalogs, landing build
  tooling, or pulled reviewed translations change.

- Translations workflow, Transifex projects, and `TX_TOKEN` setup are documented in
  [`TRANSLATING.md`](TRANSLATING.md).

### DNS (Cloudflare)

- Apex `getplateia.com` → landing Pages project

- `app.getplateia.com` → app Pages project

- Mail records (`SPF`, `DKIM`, and return-path) for the chosen email provider, DNS-only

---

## Production email (pre-launch runbook)

Sign-in is **email-code only**, so email delivery is on the critical path: if SMTP fails, nobody
can sign in. Local dev uses Mailpit; production must use a real transactional provider — Supabase's
built-in SMTP is not for production.

### Before launch

1. **Domain + DNS.** Use a dedicated sending subdomain (e.g. `mail.yourdomain`) so its reputation
   is isolated from the main domain. On Cloudflare, mail-related records (`MX`, `TXT`, DKIM
   `CNAME`s) must be **DNS only** (grey cloud), never proxied.

2. **Pick a provider** with SMTP credentials Supabase can use:
   - **Resend** — simplest setup, free tier covers early sign-ins.

   - **Postmark** — strong transactional/OTP deliverability, paid.

   - **SES** — cheapest at scale; request production access early (sandbox exit can take days).
     Check the provider's EU data-processing terms / region for GDPR.

3. **Set DNS records from the provider:**
   - **SPF** — exactly one `TXT` record (`v=spf1 include:... ~all`); never add a second.

   - **DKIM** — all records the provider issues, DNS-only.

   - **DMARC** — start permissive and watch aggregate reports:
     `v=DMARC1; p=none; rua=mailto:dmarc@yourdomain`, then tighten to `p=quarantine` / `p=reject`
     once aligned.

   - Add any custom `MAIL FROM` / return-path record the provider requires.

4. **Configure hosted Supabase Auth** (dashboard → Authentication → SMTP Settings / Emails). These
   are **not** applied by `supabase db push` and live only in the hosted project:
   - Custom SMTP: host, port (`587` STARTTLS), username, password, sender email on the verified
     domain, sender name `Plateia`.

   - `site_url` and `additional_redirect_urls` = the real production origin.

   - Paste the branded template from
     [`app/supabase/templates/magic_link.html`](./app/supabase/templates/magic_link.html) into the
     Magic Link template (keep it **code-only — no link**; see `DESIGN.md` → _Deferred_).

   - Raise the hosted **email rate limits** (the default `email_sent` is far too low for launch);
     the `100` in `config.jsonc` is local-only so e2e does not exhaust it.

   - If OTP expiry changes from one hour, update both `otp_expiry` and the template copy.

### Verify before pointing users at it

- Send real codes to Gmail, Outlook.com, iCloud and a corporate mailbox. Check inbox placement and
  delivery latency (users are waiting on the code).

- Check SPF, DKIM and DMARC alignment with mail-tester.com / MXToolbox / Google Postmaster Tools.

- Confirm the code from the real email signs in on web and an installed PWA.

- Watch the provider dashboard for bounces and complaints.

### Contact mailbox and Resend Inbox

- Keep domain registration at Papaki and DNS at Cloudflare.

- Keep Resend's Forge sending records on `getplateia.com` (including its `send` and `rsend`
  CNAMEs); do not disturb them when changing root MX.

- Enable receiving on the verified `getplateia.com` domain, create a Resend Inbox for
  `info@getplateia.com`, and point root MX at Resend's receiving MX instead of the unused Papaki
  mail host.

- Verify: external email to `info@getplateia.com` appears in Resend and can be replied to; Supabase
  email-code sign-in still delivers.

- No app webhook/backend inbox is needed; read and reply from the Resend Inbox dashboard.

- Legal pages live at `/privacy`, `/terms`, `/el/privacy`, `/el/terms` and link from the landing
  footer and login notice.

### During an outage

Supabase supports one SMTP config, so a provider outage blocks all sign-ins. Keep provider status
pages bookmarked, monitor auth email failures / run a synthetic sign-in check (Milestone 3), and
keep the swapping-in a backup provider's SMTP credentials documented and fast.

---

## Troubleshooting

- **`Port 5178 is in use`** — the dev port is pinned with `strictPort`. Free it or change
  `server.port` in `vite.config.ts` (and Playwright's `baseURL`).

- **App can't reach Supabase** — confirm `npx supabase status` is up and the keys in `.env.local`
  match; then restart `npm run dev`.

- **Seed users can't sign in** — run `npm run db:seed` (the seed sets the auth token columns GoTrue
  requires); use `npm run db:fresh` to rebuild from scratch.

- **No posts / empty deck after a reset** — expected: `db:reset` is clean by design. Run
  `npm run db:seed` to load demo data.

- **Magic link lands on the wrong port (e.g. `:3000`)** — only relevant if you reintroduce
  link-based sign-in (the app uses emailed codes). `auth.site_url` and
  `auth.additional_redirect_urls` in `supabase/config.jsonc` must include the dev origin
  (`http://localhost:5178`, plus `/auth/callback`). GoTrue reads them at boot, so apply changes
  with `npx supabase stop && npx supabase start`.

- **Stuck on onboarding after a `db:reset`** — a session token can outlive its user row, leaving
  the app "signed in" to an account that no longer exists. On load the app validates the token with
  Supabase and signs you out if the account is gone, so a **reload** returns you to `/login`. (On
  an older build, clear the site's `localStorage` once.)

- **Geocode returns 503** — `MAPBOX_SECRET_TOKEN` is unset in the Edge Function. Set it in
  `app/supabase/functions/.env` and run `npm run functions:serve` (local), or
  `npx supabase secrets set MAPBOX_SECRET_TOKEN=...` + deploy (hosted). That's expected; use area
  labels instead.

- **E2E refuses to run** — it only runs against local Supabase (`127.0.0.1` / `localhost`).

---

## Status

MVP complete: auth, onboarding, post composer, cards/list deck with filters, Interested shortlist,
live chat, per-post group chats, TTL expiry, installable PWA, and Web Push notifications. Reports
and blocking were removed from schema and UI pending a clean-slate redesign. Deferred (see
`DESIGN.md`): chat media, phone-OTP verification badge, reviews, payments, native wrappers,
category/tag filters, map UI.

---

## Todos

### Main

- [ ] Moderation UI

### Correctness & housekeeping

- [ ] **NSFW toggle drift.** Settings writes `plateia.nsfw`, but an already-open Deck reads it only
      on mount. Dispatch an event (like `plateia:interested`) or lift it into a context.

- [ ] **E2E leaves accounts behind.** Every run creates `@example.com` users plus their posts and
      chats, which accumulate in the local database. Reset or clean up after the suite.

- [ ] **`src/lib/supabase/database.types.ts` is unused.** Nothing imports it — either wire it up or
      stop generating it.

### Product

- [ ] **Smart bottom safe-area padding.** `env(safe-area-inset-bottom)` is non-zero for both
      obscuring nav bars and thin gesture indicators. Add a small JS probe (platform + inset
      threshold) to shrink padding for gesture-bar devices while preserving full inset for 3-button
      navigation; re-measure on resize/visibility change. Revisit exact insets with Capacitor
      later.

- [ ] **Sign out everywhere.** Individual account deletion cascades sessions, but there is no
      separate "sign out all devices" control outside deletion.

### Deferred until the Capacitor + app-store build

- [ ] **Google OAuth and magic-link sign-in.** Both need real deep links to return to the context
      that asked for them; until then sign-in is email-code only. See `DESIGN.md` → _Deferred_.

- [ ] Native wrappers, push notifications, chat media, map UI — the rest of initial `DESIGN.md`'s
      deferred list.

---

## License

Plateia is licensed under the [GNU Affero General Public License v3.0](LICENSE) (`AGPL-3.0-only`).
Copyright (c) 2026 Konstantinos Bairaktaris.
