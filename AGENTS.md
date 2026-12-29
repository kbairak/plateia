# AGENTS.md — Plateia

Compact repo-specific rules for agents. Read `README.md` for setup/ops and `CHECKLIST.md` for
current beta-launch state. Repo default branch is **`main`** (not `master`).

## Layout

- `app/` — Vite + React SPA, TypeScript strict, Tailwind v4, `vite-plugin-pwa` (`generateSW`,
  autoUpdate).

- `app/src/lib/api.ts` — central client wrapper for Supabase RPCs; direct table reads are only own
  `posts` and `messages`; most multi-table logic lives in `SECURITY DEFINER` SQL RPCs.

- `app/server/index.ts` — local-preview static server + `/api/health` only. **Not deployed; do not
  re-add geocode/API logic here.**

- `app/supabase/` — Postgres schema/RLS/RPCs, pgTAP tests, seeds, email template, Deno Edge
  Functions.

- `landing_page/` — static landing site (no build step).

- `.github/workflows/ci.yml` — tests + production deploy on push to `main`.

- `designs/` — design/planning notes.

## Commands / verification

Run from repo root unless noted; Make delegates to `app/`:

- `make check` — ESLint + `pg_format` check + typecheck + Vitest unit tests. Does **not** include
  DB/e2e/build.

- `make db-seed && make db-test` — seed deterministic fixture then run pgTAP DB/RLS tests. Needs
  local Supabase running (`make db-start` or `make up`). `db-test` alone can fail on an empty DB.

- `make e2e` — Playwright (Pixel 5 mobile profile, 1 worker). Needs local Supabase +
  `app/.env.local` with `SUPABASE_SERVICE_ROLE_KEY`; helpers refuse hosted URLs. Starts
  `npm run dev` unless :5178 is already in use.

- `make build` — typecheck + Vite build + server tsc. CI also builds.

- Full pre-commit check: `make check && make db-seed && make db-test && make e2e && make build`.

- Single unit test: `cd app && npx vitest run src/lib/pwa/installPrompt.test.ts`.

- Single e2e: `cd app && npx playwright test e2e/install-prompt.spec.ts`.

- SQL formatting: `make fmt-sql` / `make lint-sql` (uses `app/.pg_format` + `pg_format`; formats
  all `app/supabase/**/*.sql`, including tests/functions — don't hand-format SQL).

Local stack: `make up` starts Supabase + Vite `:5178` + API `:8787` + Edge Functions; otherwise run
`npm run functions:serve` separately for geocode. Local URLs: Studio `:54323`, Mailpit `:54324`,
Supabase API `:54321`. If startup claims ports in use, check/kill stale Vite/tsx processes.

## Database / Supabase rules

- **CLI v3 defaults to LOCAL** for `db push`, `migration list`, `migration up`, etc. Pass
  `--remote` for the hosted project. `npx supabase db push --remote` needs the project ref/link and
  session pooler (GitHub runners are IPv4-only; direct `db.<ref>.supabase.co` is IPv6).

- Migrations are additive (`0001_init.sql`, `0002_grant_table_privileges.sql`, …); never edit
  migrations already applied to hosted. Local apply: `npx supabase migration up` or
  `npx supabase db reset` (`db:reset` wipes local data).

- Hosted Supabase does **not** inherit local auto-expose table grants. Client-role table access
  must be explicitly granted in a migration (`GRANT SELECT ... TO authenticated`;
  `GRANT INSERT ON messages`; revoke `anon`/extra writes). Add RLS policies for every new table and
  keep grants minimal.

- RPCs/triggers use `auth.uid()`, pinned `search_path`, `SECURITY DEFINER`, and
  `REVOKE EXECUTE FROM public, anon; GRANT EXECUTE TO authenticated`. Keep this pattern.

- Privacy invariants (pgTAP-covered): coordinates never appear in read RPC results; posters are
  anonymous until they reply in chat; no guest access; RLS filters all data.

- Auth is **email-code only by design** (no magic links/Google OAuth; iOS PWA PKCE breaks links).
  Hosted OTP length must stay `6` (template copy says 1 hour → `otp_expiry 3600`).

- Local Supabase secrets for functions live in `app/supabase/functions/.env` (copy `.env.example`,
  add `MAPBOX_SECRET_TOKEN`; git-ignored). Missing token → geocode returns 503 and UI degrades to
  plain area labels (expected). Hosted secrets: `npx supabase secrets set ...`.

- Edge Functions live in `app/supabase/functions/` and are Deno (not Node). They are excluded from
  app ESLint/tsc; verify locally with `npm run functions:serve` and test via authenticated call.

- Seeds: `make db-seed` loads fixed-UUID fixture (`author@example.com`, `viewer@example.com`);
  `make db-seed:play` adds 300 users/500 posts without touching fixture.

## Environment / build gotchas

- `app/.env.local` is local-only and uses local Supabase; `VITE_*` values are baked at build time.
  Never build/deploy production with local `.env.local` values.

- Hosted values live in GitHub Actions secrets; `.env*` and `supabase/functions/.env` are ignored.
  Never commit `SUPABASE_SERVICE_ROLE_KEY` or any SMTP/Mapbox secret. Service role is local E2E
  only.

- PWA/service worker: verify with production build (`npm run build`), not dev server;
  `app/public/_redirects` + `_headers` must remain at dist root for Cloudflare Pages.

- E2E helpers set `localStorage` flags (`plateia.swipeHelpSeen`,
  `plateia.installPrompt.dismissedAt`) so old tests don't hit onboarding/swipe/install overlays.
  New tests touching install prompt must clear/allow that key; dismissal is a timestamp.

- Local build output (`dist/`, `dist-server/`, `dev-dist/`) is git-ignored; don't commit.

## Production / CI deploy

Topology: `getplateia.com` → Cloudflare Pages `plateia-landing` (from `landing_page/`);
`app.getplateia.com` → Cloudflare Pages `plateia-app` (from `app/dist/`); backend is hosted
Supabase project `plateia` (`neyifepkwurnflvlzkpo`, `eu-central-1`) with Resend SMTP; geocode is
Supabase Edge Function `geocode`. No production Node host; GitHub Pages landing deploy was removed.

Push to `main` (after CI tests pass) runs `deploy` job in `.github/workflows/ci.yml`:

1. Push SQL migrations through session pooler URL (IPv4-friendly).

2. Deploy all Edge Functions (`--remote <ref> --use-api`).

3. Sync magic-link/OTP subject + HTML template + OTP length/expiry via Management API
   (`node scripts/sync-auth-template.mjs`).

4. Build SPA with hosted `VITE_*` env vars and upload `app/dist` to `plateia-app` via wrangler.

5. Deploy `landing_page/` to `plateia-landing` only if `landing_page/**` changed.

Notes:

- Hosted SMTP credentials, site URL/redirect URLs, confirmations and auth rate limits are dashboard
  settings, not repo config; do **not** run `supabase config push` with local `config.jsonc` (it
  would overwrite hosted site URL/redirects with localhost and disable settings).

- Supabase scoped CI token is intentionally minimal (project settings, migrations, auth config,
  edge functions). Migrations use `SUPABASE_DB_PASSWORD` via the explicit pooler URL.

- `CHECKLIST.md` tracks beta launch steps already done/remaining; keep it current for infra
  changes.
