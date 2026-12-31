# Plan: Localization (App + Landing + Transifex)

## Assumptions

- English catalogs are the checked-in source of truth; `translations-push` validates them and
  pushes them to Transifex. There is no AST extraction from React/HTML source into English JSON.

- Catalogs are flat JSON objects with dotted keys and ICU MessageFormat string values (for example
  `"chats.unread": "{count, plural, one {# unread chat} other {# unread chats}}"`). This keeps
  Transifex JSON resources, validation, and build tooling simple.

- App catalogs live in `app/src/i18n/locales/<locale>.json`; landing catalogs live in
  `landing_page/i18n/<locale>.json`. Per-surface enabled lists live in `app/i18n.config.json` and
  `landing_page/i18n.config.json` as `{ "sourceLocale": "en", "enabledLocales": ["en", "el"] }`.

- Node scripts for validation, landing compilation, and Transifex live in `app/scripts/` and use
  dependencies from `app/package.json` (existing Makefile convention: root Makefile delegates to
  `app/`). Landing source stays in `landing_page/`; compiled output is `landing_page/dist/`
  (gitignored, never the deploy source).

- Transifex integration uses the official Transifex CLI (`tx`) with `TX_TOKEN` and a checked-in
  root `.tx/config` mapping the `app` and `landing` resources to separate Transifex projects. The
  wrapper scripts resolve surface resource IDs from `.tx/config` (no duplicate Transifex config
  file); actual organization/project/resource slugs are deploy-time config supplied by the
  maintainer. Thin Node wrapper scripts validate catalogs, invoke `tx push`/`tx pull`, enforce
  enabled-locale and zero-reviewed gates, and are tested with a mocked process runner (no live
  token).

- Locale codes stored in catalogs/configs are bare lowercase ISO 639-1 codes (`en`, `el`). Browser/
  device BCP-47 tags such as `el-GR` normalize to their base code. Region-specific locales are out
  of scope for this phase. Transifex uses ISO/IEC 15897 remote language codes; if a remote project
  uses a different code for Greek (for example `el_GR`), add a per-resource
  `lang_map = <remote>:el` in `.tx/config` and have the wrapper map local enabled codes to remote
  codes for `tx pull --languages`.

- Checked-in `el.json` files contain the reviewed Greek baseline so local builds work without a
  token; CI `translations-pull-reviewed` overwrites them from Transifex before building.

- Push notification titles/bodies and Supabase OTP email templates stay English; do not touch those
  paths.

## Codebase Context

- App bootstrap is `app/src/main.tsx`; auth/profile is `app/src/app/AuthProvider.tsx`; routes are
  `app/src/app/router.tsx`. There is currently no i18n library or locale state.

- Profile RPCs live in `app/supabase/migrations/0001_init.sql`:
  `upsert_my_profile(p_handle, p_languages, p_longitude, p_latitude, p_area_label)` and
  `get_my_profile()`. Latest migration is `0006_delete_account.sql`. Additive migration convention
  is strict; never edit applied migrations. `app/supabase/tests/*.sql` are pgTAP tests using
  `plan(...)`/`finish()`.

- `Profile`/`api.getMyProfile`/`api.upsertProfile` are in `app/src/lib/types.ts` and
  `app/src/lib/api.ts`. `profiles.languages` is the content filter used by `LanguagePicker`; it
  must remain separate from UI locale.

- A lot of UI copy is hardcoded in `app/src/pages/*.tsx`, `app/src/components/**`,
  `app/src/app/AppLayout.tsx`, plus helper strings in `app/src/lib/domain/posts.ts` (`TTL_OPTIONS`,
  `relativeTime`, `expiryLabel`), `app/src/lib/domain/languages.ts` (`languageSummary`),
  `app/src/lib/pwa/installPrompt.ts` (`getInstallInstructions`), and `app/src/components/ui.tsx`
  (`Splash`, `LoadMore`, `RelativeTime`).

- Landing is currently static `landing_page/index.html` + `script.js` + `styles.css` +
  `favicon.svg`. `script.js` hardcodes `"Saved to Interested"`, `"Skipped — no hard feelings"`, and
  `"1 of 3"`. CI deploys `landing_page/` directly to Cloudflare Pages in
  `.github/workflows/ci.yml`.

- App PWA uses Vite `injectManifest` (`app/src/sw.ts`, `precacheAndRoute(self.__WB_MANIFEST)`),
  with `globPatterns` covering JS/CSS/HTML/assets. Imported JSON catalogs are bundled into JS and
  therefore precached automatically; do not put catalogs in `public/` and do not fetch them at
  runtime.

- Existing E2E tests use the dev-server-only `window.__supabase` hook from
  `app/src/lib/supabase/client.ts`; production/offline tests must sign in through the email-code UI
  or another production-safe path.

## Phases

### Phase 1A — App i18n foundation and catalog validation ⟳ runs in parallel with Phase 1B

> Prerequisite: none

1. Update `app/package.json` dependencies to include `i18next`, `react-i18next`, `i18next-icu`, and
   `intl-messageformat` (direct dependency for catalog ICU validation). Defer Nunjucks until Phase
   3B or add it now; either way pin it in `app/package.json`.

2. Create `app/i18n.config.json` and `landing_page/i18n.config.json`:

   ```json
   { "sourceLocale": "en", "enabledLocales": ["en", "el"] }
   ```

   Create initial flat catalog files:
   - `app/src/i18n/locales/en.json`

   - `app/src/i18n/locales/el.json`

   - `landing_page/i18n/en.json`

   - `landing_page/i18n/el.json` Start with common keys (for example `language.en`, `language.el`,
     `common.loading`) and grow them in Phase 2/3. Both source and enabled non-source catalogs must
     remain non-empty; the Greek baselines should contain real reviewed Greek copy, not English
     copied under `el`.

3. Create `app/scripts/lib/catalogs.mjs` with reusable helpers:
   - `loadSurfaceConfig(surface)` reading the two config files and validating `sourceLocale` is
     included in `enabledLocales`.

   - `loadCatalog(surface, locale)` reading flat JSON and rejecting non-objects/non-string values.

   - `validateSurface(surface)` checking:
     - all `enabledLocales` have catalog files;

     - every non-source enabled locale has at least one key (this is the local/build-side
       zero-translation gate);

     - key names match `^[a-z0-9_.]+$`;

     - values are non-empty strings;

     - normal keys contain no raw `<` or `>`; keys ending in `_html` may contain trusted inline
       markup;

     - every value parses as ICU using `IntlMessageFormat` for that locale;

     - source keys missing from another locale are logged as fallback warnings (not fatal).

   - `missingKeys(source, localeCatalog)` for logs/tests.

4. Create `app/scripts/validate-i18n.mjs`: CLI wrapper over `validateSurface` for `app` and
   `landing` (all by default), exiting nonzero with file/key details on failure. Wire npm script
   `"i18n:validate": "node scripts/validate-i18n.mjs"`.

5. Create `app/src/lib/i18n/locale.ts`:
   - `DEVICE_LOCALE_KEY = 'plateia.uiLocale'` (must not collide with `profiles.languages` or
     `plateia.nsfw`).

   - `normalizeLocale(input: string | null | undefined): string | null` — trim/lowercase, take the
     base tag before `-`/`_` for BCP-47 inputs, return null for empty.

   - `isEnabledLocale(code, enabledLocales): boolean`.

   - `resolveLocale({ profileLocale, deviceLocale, browserLocales, enabledLocales, sourceLocale })`:
     precedence is valid enabled profile locale → valid enabled device locale → first enabled
     language from `browserLocales` (handling `el-GR`, `en_US`, etc.) → `sourceLocale`.

   - `readDeviceLocale(storage): string | null` / `writeDeviceLocale(storage, locale): void`
     handling absent/corrupt storage safely.

   - `resolveSeedLocale({ deviceLocale, browserLocales, enabledLocales, sourceLocale })` for
     onboarding.

6. Create the locale-aware i18n module:
   - `app/vite.config.ts`: add a small Vite plugin resolving a virtual module
     `virtual:i18n-catalogs` from `app/i18n.config.json`, emitting static imports only for
     `enabledLocales`. Export `{ sourceLocale, enabledLocales, catalogs }` from that module. Do not
     use `import.meta.glob` over all locale files — disabled catalogs must not be bundled.

   - `app/src/vite-env.d.ts`: declare `virtual:i18n-catalogs`.

   - `app/src/i18n/index.ts`: initialize i18next with `i18next-icu` and `initReactI18next`;
     `resources` built from the virtual module; `fallbackLng: sourceLocale`;
     `supportedLngs: enabledLocales`; `keySeparator: false`; `nsSeparator: false`;
     `returnEmptyString: false`; `interpolation.escapeValue: false`. Add `missingKeyHandler` that
     logs an error in dev and fails in test mode, while production remains safe.

   - `app/src/i18n/bootstrap.ts`: `initAppI18n()` resolves the initial locale from
     device/browser/en, initializes i18n, sets `document.documentElement.lang`, and returns the
     locale.

   - `app/src/main.tsx`: call `initAppI18n()` before `createRoot(...).render(...)`. Do not add a
     second i18n init later.

7. Add unit tests `app/src/lib/i18n/locale.test.ts` and `app/src/i18n/i18n.test.ts` per the Testing
   Strategy. Add `app/scripts/validate-i18n.test.mjs` or expose helpers so Vitest covers malformed
   JSON/ICU/missing-locale cases.

### Phase 1B — Profile locale schema, RPC, and API ⟳ runs in parallel with Phase 1A

> Prerequisite: none

1. Add migration `app/supabase/migrations/0007_profile_locale.sql`:
   - `ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS locale text;` nullable, no backfill, no
     default needed.

   - Add `public.set_my_locale(p_locale text) RETURNS void` as `SECURITY DEFINER`, pinned
     `SET search_path = public, extensions, pg_temp`:
     - reject `auth.uid() IS NULL` with SQLSTATE `28000`, message `not_authenticated`;

     - allow `NULL` or a lowercase/BCP-47-ish code matching `^[a-z]{2,3}(-[A-Za-z0-9]+)*$`; reject
       bad values with SQLSTATE `22023`;

     - `UPDATE public.profiles SET locale = p_locale, updated_at = now() WHERE id = v_uid;` and
       raise `profile_required` (`22023`) if no row was updated.

   - Recreate `public.get_my_profile()` to return an additional `locale text` column. Because
     Postgres cannot `CREATE OR REPLACE` a function with a changed return type, first
     `DROP FUNCTION public.get_my_profile();` then create it with the same safe columns plus
     `p.locale`. Preserve the existing `WHERE p.id = auth.uid()` behavior and never expose
     coordinates.

   - Ensure function privileges are correct after recreate: revoke execute from `public` and
     `anon`, grant execute to `authenticated` for `get_my_profile` and `set_my_locale`.

   - Keep the existing 5-argument `upsert_my_profile` signature untouched. Old clients and the
     Settings Save handler must never overwrite `locale`.

2. Run `make lint-sql` (or `make fmt-sql`) so `0007_profile_locale.sql` matches pg_format; never
   hand-format SQL.

3. Update `app/src/lib/types.ts`: add `locale: string | null` to `Profile`.

4. Update `app/src/lib/api.ts`:
   - `getMyProfile` preserves `locale` from the RPC row (and still normalizes `languages ?? []`).

   - Add `setMyLocale: (locale: string) => rpc<void>('set_my_locale', { p_locale: locale })`.

   - Do not add locale to `upsertProfile` or change its existing arg shape.

5. Add pgTAP test `app/supabase/tests/012_profile_locale.sql` covering:
   - authenticated can execute `set_my_locale`; `anon` cannot execute `get_my_profile` or
     `set_my_locale`;

   - seeded viewer starts with locale null;

   - `set_my_locale('el')` persists and `get_my_profile()` returns `locale = 'el'` while handle,
     languages, area_label, verified, and has_location are unchanged;

   - a legacy 5-argument `upsert_my_profile(...)` call after setting `'el'` preserves locale;

   - invalid locale format is rejected with `22023`;

   - unauthenticated `set_my_locale` throws `28000`/`not_authenticated`;

   - undefined locale/coordinates behavior remains unchanged; no coordinates are exposed.

6. Update any seed fixtures only if needed; existing profiles should remain locale-null to test
   fallback behavior.

### Phase 2 — Locale selection, persistence, and Settings UX

> Prerequisite: Phase 1A and Phase 1B complete

1. Create `app/src/app/LocaleProvider.tsx` (or `LocaleProvider` + separate `useLocale` hook):
   - Must sit inside `AuthProvider` so it can read `profile?.locale`; wrap `<RouterProvider>` in
     `app/src/main.tsx`.

   - Initialize state from `resolveLocale` using `profile?.locale`, stored device locale, browser
     `navigator.languages`, and the enabled list/source from the virtual i18n module.

   - `applyLocale(next)` calls `i18n.changeLanguage(next)`, sets
     `document.documentElement.lang = next`, and updates React state.

   - `changeLocale(next)` validates `next` is enabled, writes `DEVICE_LOCALE_KEY` via
     `writeDeviceLocale`, and applies immediately. It does not call the profile API itself.

   - Sync from profile with an effect keyed on `profile?.locale`: if the value is valid/enabled,
     apply it; if it is null/invalid, fall back to the device/browser resolution. Do not re-run
     this effect on every profile object refresh in a way that undoes an optimistic selection after
     a failed save; keep the selected device locale in session state.

   - Expose `{ locale, changeLocale }` (and any needed fallback helper) to Settings/Onboarding.

2. Create `app/src/components/UiLanguageSwitcher.tsx`:
   - Renders one control per enabled locale from config, using catalog keys such as `language.en` /
     `language.el` (native names; do not reuse content `LanguagePicker`).

   - Props: `value`, `onChange`, optional `disabled`/`busy`.

   - Accessible buttons/labels; no Save button.

3. Update `app/src/pages/Settings.tsx`:
   - Add a separate “UI language” section/heading near but visually distinct from “Languages you
     read”; use `UiLanguageSwitcher` with `locale` from `useLocale`.

   - On selection: call `changeLocale(next)` immediately, clear prior locale error, then call
     `api.setMyLocale(next)`. On success call `refreshProfile()` so profile locale is current; on
     failure keep the selected UI/device locale in this session, show a non-blocking error banner
     with a Retry action that retries `api.setMyLocale(currentLocale)`. Never block changing other
     Settings fields.

   - Do not include locale in `api.upsertProfile` in the Save handler; Save remains for handle,
     area, and content languages only.

   - Use `useTranslation` for all new/existing Settings copy; keep all current behavior intact.

4. Update `app/src/pages/Onboarding.tsx`:
   - Do not add a UI-language picker. Keep the existing content-language picker only.

   - On successful `api.upsertProfile(...)`, call `api.setMyLocale(locale)` using the effective
     seeded locale from `useLocale`/`resolveSeedLocale` before `refreshProfile()` and navigation.
     If the locale save fails, show the normal onboarding error and keep the user on onboarding.

5. Check `AuthProvider`/logout edge: after sign-out, effective locale falls back to device
   preference/browser/English; no stale profile locale should remain active.

6. Add/update tests:
   - `app/src/app/LocaleProvider.test.tsx` for profile/device/browser precedence and immediate
     `changeLocale` effects on i18n, localStorage, and `html lang`.

   - E2E scenarios in `app/e2e/i18n.spec.ts` for browser fallback, onboarding seeding, Settings
     switch/reload/persistence, content-language isolation, and RPC failure/retry.

### Phase 3A — Localize all app UI strings, helpers, and formatting ⟳ runs in parallel with Phase 3B

> Prerequisite: Phase 2 complete

1. Grow `app/src/i18n/locales/en.json` and `el.json` with flat ICU keys for every user-visible app
   string. Use ICU plurals/selects for counts/roles/statuses instead of string concatenation. Never
   translate user-generated posts, messages, handles, or area labels.

2. Replace hardcoded copy with `useTranslation()` / `t(...)` in all UI surfaces:
   - `app/src/app/AppLayout.tsx` (nav labels, header tagline, aria-label `New post`, any title)

   - `app/src/pages/Login.tsx`, `Onboarding.tsx`, `Deck.tsx`, `Interested.tsx`, `Chats.tsx`,
     `ChatThread.tsx`, `Post.tsx`, `MyPosts.tsx`, `Settings.tsx`, `NotFound.tsx`, `Offline.tsx`,
     `AuthCallback.tsx` (audit every component/page, including aria-labels, placeholders, titles,
     empty states, errors, toasts, confirmations, status labels)

   - `app/src/components/InstallPrompt.tsx`, `LanguagePicker.tsx`, `LocationField.tsx`, `ui.tsx`,
     `UiLanguageSwitcher.tsx`, `components/deck/*.tsx`

   - `app/src/lib/domain/posts.ts`: replace visible `TTL_OPTIONS.label` with translation keys (for
     example `labelKey: 'ttl.5m'`), localize `relativeTime` by passing active locale to
     `Intl.RelativeTimeFormat(locale, { numeric: 'auto' })`, and make `expiryLabel` take the
     translator/locale so `"expires ..."`/`"expired"` come from catalogs. Keep `isValidTtl`
     behavior and internal `seconds` values unchanged.

   - `app/src/lib/domain/languages.ts`: keep native language names from `iso-639-1`; make
     `languageSummary(codes, t)` source `"Any language"` and separators from catalogs.

   - `app/src/lib/pwa/installPrompt.ts`: return catalog keys or accept `t` for platform
     instructions; keep platform detection pure. Update `InstallPrompt.tsx` to translate steps.

   - `app/src/components/ui.tsx`: `Splash` default loading label, `LoadMore` labels, and
     `RelativeTime` should use active locale / `t`; avoid module-level translations that don't
     update on language switch.

   - `app/src/components/deck/ReportSheet.tsx`: keep existing English reason values sent to
     `report_post` stable if needed for stored data; translate only the displayed labels (store
     `{ value, labelKey }` and render `t(labelKey)`), and translate `onDone` messages/toasts.

   - `app/src/lib/domain/deck.ts`/other helpers: audit any visible strings; non-UI data fields stay
     untouched.

3. Localize dates/numbers/plural counts with the active locale (`Intl` and ICU). Check all
   `toLocaleString`, `Intl.*`, `relativeTime`, `expiryLabel`, and count labels; do not rely on
   browser default locale.

4. Keep report/status/role wire values unchanged; translate display only. Make sure changing UI
   language never alters `profiles.languages`, deck filters, post language, or content picker
   state.

5. Add `app/src/lib/i18n/noHardcodedText.test.ts` using the existing TypeScript compiler API
   dependency to scan `app/src/{app,components,pages}/**/*.{ts,tsx}` (excluding tests and `i18n/`):
   - flag non-punctuation `JsxText` containing letters (allow `Plateia`, punctuation/symbols);

   - flag literal strings in user-facing JSX attributes (`aria-label`, `placeholder`, `title`,
     `alt`);

   - flag literal strings passed to UI state setters such as `setError`, `setToast`,
     `setNotificationError`, `setDeleteError`, `setLocaleError`. Report file/line so missing
     strings are actionable. Do not add broad allowlists that hide real copy.

6. Update existing unit tests whose helper signatures changed:
   - `app/src/lib/domain/posts.test.ts` (TTL keys, locale-aware relative/expiry behavior)

   - `app/src/lib/domain/languages.test.ts` (`languageSummary` translator)

   - `app/src/lib/pwa/installPrompt.test.ts` (instruction keys/translator)

   - any component tests that assert old English literals remain valid in default English.

### Phase 3B — Landing Nunjucks template, static compiler, and localized script strings

> Prerequisite: Phase 1A complete (can run concurrently with Phase 2/3A; requires landing
> catalogs + validation only)

1. Add landing build dependencies to `app/package.json`: `nunjucks` (and ensure
   `i18next`/`i18next-icu` are available from Phase 1A). Add npm scripts:
   - `"landing:build": "node scripts/build-landing.mjs"`

   - optional `"landing:preview": "node scripts/preview-landing.mjs"` (small Node `http` static
     server for `landing_page/dist`).

2. Move `landing_page/index.html` into `landing_page/templates/index.njk` (optionally split
   repeated head/header/footer/sections into `landing_page/templates/partials/*.njk`). Remove the
   raw `landing_page/index.html` from the deploy source. Keep `styles.css`, `script.js`,
   `favicon.svg` in `landing_page/` as shared assets.

3. Grow `landing_page/i18n/en.json` and `el.json` with flat ICU keys for every visible landing
   string including:
   - title, meta description, OG title/description;

   - header/nav/hero/steps/principles/CTA/footer copy, aria-labels, placeholders, brand tagline,
     ticker items;

   - language-switcher labels (`language.en`, `language.el`);

   - `script.saved`, `script.skipped`, and `deck.count` (ICU plural/interpolation for `{current}`
     and `{total}`). Use `_html` suffix keys only for explicitly trusted inline-markup copy (for
     example `hero.lede_html` containing `<em>`/`<strong>`). Normal keys must remain plain text.

4. Implement `app/scripts/build-landing.mjs` (export a pure/injectable
   `buildLanding({ outDir, enabledLocales, sourceLocale, siteUrl, ... })` plus CLI wrapper):
   - Validate landing catalogs with `lib/catalogs.mjs` before rendering; fail on malformed JSON/ICU
     or missing enabled locale content.

   - Initialize i18next + `i18next-icu` in Node for each enabled locale (or per-locale translator
     factory) and configure Nunjucks with `autoescape: true`, templates from
     `landing_page/templates/`, and globals/filters `t` / explicit trusted HTML rendering. Only
     `_html` keys may be emitted with `| safe`; never disable autoescaping globally.

   - Build template context with localized strings, `locale`, canonical URL, alternate links, and
     language switcher entries. Use production site URL `https://getplateia.com` (allow
     `LANDING_SITE_URL`/`siteUrl` override for tests).

   - Write one static HTML per enabled locale:
     - source locale (`en`) → `landing_page/dist/index.html`;

     - other locales (`el`) → `landing_page/dist/<locale>/index.html`.

   - Every page includes `<html lang="...">`, localized title/meta/OG, canonical
     (`https://getplateia.com/` for source, `https://getplateia.com/el/` for Greek),
     `<link rel="alternate" hreflang="en|el|x-default">` with `x-default` pointing at `/`, and
     static language-switcher links to `/` and `/el/`. Do not add automatic browser-language
     redirect at `/`; English remains canonical at root.

   - Copy shared assets (`styles.css`, `script.js`, `favicon.svg`) to `landing_page/dist/` and
     reference them with absolute URLs (`/styles.css`, `/script.js`, `/favicon.svg`) so `/el/`
     pages resolve correctly. Add minimal switcher styles to `styles.css` if needed.

   - Compute deck count labels for each possible position at build time using i18next/ICU and embed
     page-specific script strings as escaped JSON in the page, for example:
     `<script id="page-i18n" type="application/json">{...}</script>` with `saved`, `skipped`,
     `countLabels` (escape `<` as `\u003c` to avoid script termination). Include the JSON for each
     locale page; no runtime translation fetch or extra JSON request.

   - Log enabled locales and missing-key/fallback warnings without user data.

5. Update `landing_page/script.js`:
   - Read `#page-i18n` JSON once; replace hardcoded `"Saved to Interested"`,
     `"Skipped — no hard feelings"`, and `${current + 1} of ${total}` with the embedded localized
     strings/count labels.

   - Keep existing interactions/animations unchanged; handle missing JSON defensively without
     reintroducing hardcoded English copy.

6. Add landing tests in `app/scripts/build-landing.test.mjs` (and optionally a jsdom script test):
   - builds to a temp `outDir` and asserts `/index.html` (English) and `/el/index.html` (Greek)
     exist;

   - asserts `lang`, localized title/meta/OG, canonical, hreflang alternates, and switcher links;

   - asserts embedded `#page-i18n` strings are Greek on `/el/` and `script.js` uses them (no
     hardcoded feedback strings remain);

   - asserts normal ICU strings are HTML-escaped while `_html` keys render trusted markup;

   - asserts disabling Greek in injected config writes no `/el/` page and removes Greek from the
     switcher;

   - asserts no Transifex/runtime translation fetch URL appears in generated output.

7. Update `app/package.json` `build` script to validate catalogs and run `landing:build` (for
   example
   `npm run i18n:validate && npm run typecheck && vite build && tsc -p tsconfig.server.json && npm run landing:build`).
   Add a root Makefile target `landing-build` if useful for local docs.

### Phase 4 — Transifex workflow, scripts, Make targets, and `TRANSLATING.md`

> Prerequisite: Phase 3A and Phase 3B complete (catalogs/keys are complete)

1. Add root `.tx/config` for the official Transifex CLI with two resources in separate projects.
   Bootstrap `.tx/config` with `tx add` (using `--organization`, `--project`, `--resource`,
   `--file-filter`, `--type=KEYVALUEJSON`, and the English source file) or check in equivalent
   sections. Section headers use `[o:<org>:p:<project>:r:<resource>]`; CLI resource IDs are
   `<project>.<resource>`. Example:

   ```ini
   [main]
   host = https://app.transifex.com

   [o:<org>:p:<app-project>:r:app]
   file_filter = app/src/i18n/locales/<lang>.json
   source_file = app/src/i18n/locales/en.json
   type = KEYVALUEJSON
   resource_name = app

   [o:<org>:p:<landing-project>:r:landing]
   file_filter = landing_page/i18n/<lang>.json
   source_file = landing_page/i18n/en.json
   type = KEYVALUEJSON
   resource_name = landing
   ```

   Both Transifex projects must already exist; `tx push` creates a missing resource in an existing
   project. Keep tokens out of `.tx/config`; `TX_TOKEN` comes from the environment. Do not add a
   separate `transifex.config.json` — the wrapper scripts resolve the resource ID for each surface
   by reading the matching `.tx/config` section, and use `onlytranslated` for all pulls and
   `onlyreviewed` for reviewed pulls (allow `TX_REVIEWED_MODE=onlyproofread` override if
   proofreading is the enabled review step in both projects).

2. Implement `app/scripts/lib/transifex.mjs` as a thin wrapper around the official `tx` binary (Go
   CLI installed from the Transifex CLI docs; verify `tx --version`):
   - `requireTxCli()` / `requireTxToken()` with clear setup/install instructions when either is
     missing.

   - `runTx(args, options)` using an injectable process runner (`spawnSync`/`execFileSync` in
     production, fake runner in tests) with repo root as cwd. Do not reimplement auth, file
     upload/download, JSON parsing of Transifex responses, or review-mode filtering.

   - `pushSource(surface)`: validate the surface catalog with `lib/catalogs.mjs`, then run
     `tx push --source --force <project>.<resource>` for that surface (verify flag placement with
     `tx push --help`; `--force` is needed because the CLI otherwise skips when the remote changed
     more recently), log surface/project/resource/key count, and fail loudly on CLI/auth/config
     errors. Never send user data.

   - `pullSurface(surface, { mode })`: determine enabled non-source locales from the surface's
     `i18n.config.json`, mapping local codes to Transifex remote codes via `.tx/config` `lang_map`
     when present; invoke
     `tx pull --force <project>.<resource> --mode <onlytranslated | onlyreviewed>` (or
     `TX_REVIEWED_MODE` override) and `--languages <comma-separated remote codes>` (the CLI expects
     remote language codes for `tx pull -l`; verify exact flag order with `tx pull --help`). In
     `reviewed` mode, snapshot existing catalogs, remove enabled non-source catalog files before
     pulling, and restore them if the command fails or any enabled locale ends up missing/empty —
     this prevents a stale checked-in Greek file or an all-empty file from passing the
     zero-reviewed gate. Validate resulting catalog shape/ICU and log missing-key/fallback
     warnings; fail on malformed JSON/wrong shape or zero keys in any enabled locale.

3. Add scripts:
   - `app/scripts/translations-push.mjs` (validates + pushes app and landing source catalogs)

   - `app/scripts/translations-pull.mjs` (`--mode all|reviewed`, calls `pullSurface` for app +
     landing) Add npm scripts in `app/package.json`:

   - `"translations:push": "node scripts/translations-push.mjs"`

   - `"translations:pull": "node scripts/translations-pull.mjs --mode all"`

   - `"translations:pull:reviewed": "node scripts/translations-pull.mjs --mode reviewed"`

4. Update root `Makefile` (keep delegation to `app/` and help text):
   - `.PHONY` + targets `translations-push`, `translations-pull`, `translations-pull-reviewed`,
     `translations-validate`, and `landing-build` as appropriate.

   - `translations-validate` runs `$(NPM) run i18n:validate`.

   - `check` includes `translations-validate` alongside existing lint/lint-sql/typecheck/test.

   - Pull/push targets fail clearly if `TX_TOKEN` or the `tx` binary is missing via the script
     message; local `make build`/dev must not require a token because checked-in catalogs are used.

5. Write root `TRANSLATING.md` documenting:
   - architecture (bundled app catalogs, static landing pages, ICU/flat key conventions, `_html`
     keys, English fallback/partial translation policy);

   - the two Transifex projects/resources and `.tx/config` mapping (no duplicate surface config);

   - installing/pinning the Transifex CLI (`tx`) locally and in CI;

   - `TX_TOKEN` setup locally and as a GitHub Actions secret; never commit tokens;

   - make targets table and wrapper behavior (`translations-push`, `translations-pull`,
     `translations-pull-reviewed`, `translations-validate`), including the `onlyreviewed` /
     `onlyproofread` mode choice and stale-file removal guard;

   - Transifex review/proofreading states and the CI zero-reviewed gate;

   - adding a locale (create Transifex language, add catalog/translation, add to the relevant
     `i18n.config.json` `enabledLocales`, pull/validate, test, deploy; no schema change);

   - local landing preview/build commands and how to inspect unreviewed translations;

   - out-of-scope push notification and OTP email copy.

6. Add script tests `app/scripts/translations.test.mjs` using a fake `tx` process runner and temp
   catalog files: push validates and invokes `tx push --source` for the two mapped resources;
   pull-all invokes the configured all mode/languages and accepts unreviewed translations;
   pull-reviewed invokes the reviewed mode, keeps only reviewed output, and fails on zero
   reviewed/empty output for an enabled locale (restoring snapshots); malformed output, missing
   `TX_TOKEN`, and missing `tx` binary produce clear failures; config maps surfaces independently.

### Phase 5 — CI, deployment, and final verification

> Prerequisite: Phase 3A, Phase 3B, and Phase 4 complete

1. Update `.github/workflows/ci.yml`:
   - Add an `Install Transifex CLI` step to both `check` and `deploy` jobs (official install script
     or pinned release binary, run from `$RUNNER_TEMP`, add its directory to `$GITHUB_PATH`, verify
     `tx --version`). Pin the version used by the docs/CI.

   - Add `TX_TOKEN: ${{ secrets.TX_TOKEN }}` to the `check` job environment and add a
     `Pull reviewed translations` step (`npm run translations:pull:reviewed`) after `npm ci` and
     before `npm run build` (so the app build consumes reviewed catalogs and fails loudly on pull
     failure/zero-reviewed locale).

   - Add `TX_TOKEN` to the `deploy` job environment and a `Pull reviewed translations` step before
     `Build SPA`; `npm run build` then validates catalogs, builds the app, and builds
     `landing_page/dist`.

   - Keep database/e2e jobs on checked-in catalogs unless explicitly needed; existing e2e default
     English behavior must remain green.

   - Update landing change detection to include landing source/catalog/build tooling changes
     (`landing_page/**`, `app/scripts/build-landing.mjs`, `app/scripts/validate-i18n.mjs`,
     `app/package.json`, `app/package-lock.json`) and any changes produced by pulling reviewed
     landing catalogs (detect `landing_page/i18n` diff/status after pull).

   - Change landing deploy path from `../landing_page` to `../landing_page/dist`. Preserve existing
     app deploy and landing-only trigger intent; previous landing deployment remains live if
     landing compile fails.

2. Add offline-shell E2E coverage:
   - Create `app/e2e/i18n-offline.spec.ts` and `app/playwright.offline.config.ts` (or equivalent)
     that builds the production app (`npm run build`), serves `dist` with `npm run preview` on a
     dedicated port, signs in through the local email-code/Mailpit flow (not dev-only
     `__supabase`), switches UI language in Settings, waits for service worker ready/control, then
     goes offline, reloads, and asserts the app shell plus localized UI remain available from
     precache. Add npm script `test:e2e:offline` and run it in the e2e CI job after the normal dev
     E2E suite (or as a separate job with the same local Supabase/env setup).

   - If the offline preview job is too slow for the main suite, still wire it into CI so the PWA
     offline contract is enforced; do not mark it skipped.

3. Run the full verification sequence from the repo root:
   - `make check`

   - `make db-seed && make db-test`

   - `make e2e` (plus offline script if separate)

   - `make build`

   - `npm --prefix app run landing:build`

   - `npm --prefix app run translations:push -- --dry-run` if a dry-run flag is implemented (no
     live token required for tests; live push/pull is documented in `TRANSLATING.md`).

4. Update `CHECKLIST.md`/`README.md` only if they mention landing deploy path or translation setup;
   do not expand scope into push/OTP localization.

## Testing Strategy

### Unit / script tests

- **Create** `app/src/lib/i18n/locale.test.ts`:
  - precedence profile → device → browser → English;

  - unsupported/disabled profile or device value falls through; browser tag normalization (`el-GR`,
    `en_US`, unsupported `fr-FR`);

  - corrupt/absent localStorage returns null;

  - seed locale selection for onboarding.

- **Create** `app/src/i18n/i18n.test.ts`:
  - ICU plural and interpolation in English and Greek;

  - missing Greek key falls back per key to English;

  - flat dotted keys work with `keySeparator: false`/`nsSeparator: false`;

  - missing English source key triggers the test-mode violation (or catalog validation failure);

  - `changeLanguage` updates rendered message.

- **Create** `app/src/app/LocaleProvider.test.tsx` if practical:
  - profile locale applies on load;

  - `changeLocale` updates i18n/document lang/device storage immediately;

  - optimistic selection survives a failed profile update until retry.

- **Create** `app/scripts/build-landing.test.mjs`:
  - static output `/index.html` and `/el/index.html`, no `/el` when disabled;

  - localized visible copy, meta/OG, `lang`, canonical, `hreflang` (`en`, `el`, `x-default`),
    switcher links;

  - embedded script strings localized; `script.js` uses them;

  - autoescape protects normal strings; only `_html` keys render trusted markup;

  - no runtime translation fetch.

- **Create** `app/scripts/translations.test.mjs`:
  - fake `tx` runner: push validates/pushes both surfaces to separate resource mappings;

  - pull-all invokes configured all mode/languages and accepts translated/unreviewed output;
    pull-reviewed invokes reviewed mode and filters to reviewed output;

  - zero reviewed/empty output for enabled Greek exits nonzero and restores snapshots;

  - missing `tx`, missing `TX_TOKEN`, wrong JSON shape, malformed catalog all fail clearly.

- **Create** `app/scripts/validate-i18n.test.mjs` (or tests inside existing script tests):
  - malformed ICU fails; normal key with HTML fails; `_html` key allowed; enabled locale with zero
    keys fails; missing translations produce warning only.

- **Create** `app/src/lib/i18n/noHardcodedText.test.ts`:
  - AST scan fails on new hardcoded JSX/user-facing attribute/state-setter strings; existing
    English baseline passes after localization.

- **Modify** existing tests whose signatures change:
  - `app/src/lib/domain/posts.test.ts`: TTL label keys and locale-aware `relativeTime`/
    `expiryLabel`; keep English expectations and add a Greek locale assertion.

  - `app/src/lib/domain/languages.test.ts`: `languageSummary` with translator; native language
    names remain.

  - `app/src/lib/pwa/installPrompt.test.ts`: translated instruction keys/messages.

  - `app/src/components/ui` tests if added: `RelativeTime`/`LoadMore` use active locale.

### pgTAP

- **Create** `app/supabase/tests/012_profile_locale.sql` as detailed in Phase 1B.

- Run: `make db-seed && make db-test` (after `make db-start` if local Supabase is not running).

- Do not edit existing migrations or existing pgTAP tests except if a fixture assertion needs no
  change; additive column/RPCs should leave existing tests green.

### E2E

- **Create** `app/e2e/i18n.spec.ts`:
  1. logged-out Login with Greek browser (`el-GR`) renders Greek UI and `html lang="el"`;
     unsupported browser (`fr-FR`) renders English and `html lang="en"`; no login language switcher
     appears.

  2. new user with Greek browser sees no UI-language picker in onboarding; after onboarding,
     profile locale is `el` and app reload remains Greek.

  3. existing user switches UI language in Settings: no reload required, `html lang` changes,
     profile locale persists, device storage persists, reload retains language, and
     `profiles.languages` content filter is unchanged.

  4. simulate `set_my_locale` RPC failure once: selected UI language applies immediately, non-
     blocking error appears, content remains usable, Retry succeeds and persists profile locale.

- **Create** `app/e2e/i18n-offline.spec.ts` + `app/playwright.offline.config.ts`:
  - production preview build, email-code sign-in via Mailpit, switch to Greek, wait for service
    worker, go offline, reload, assert app shell + Greek copy still render.

- **Run commands**:
  - `make check`

  - `make db-seed && make db-test`

  - `make e2e`

  - `make build`

  - offline E2E script from `TRANSLATING.md`/`package.json`
    (`npm --prefix app run test:e2e:offline` if separate config).

## Success Criteria

- [ ] `profiles.locale` exists as nullable text with no backfill; `get_my_profile()` exposes it;
      `set_my_locale()` persists it; old 5-arg `upsert_my_profile` clients still work and preserve
      locale.

- [ ] App locale precedence is profile → device preference → first enabled browser language →
      English; unsupported/disabled values fall through; no disabled locale is rendered.

- [ ] Settings has a UI-language switcher separate from “Languages you read”; selecting applies
      immediately, updates `html lang`, writes device preference, persists profile locale, survives
      reload, and content-language filter behavior is unchanged.

- [ ] Onboarding has no UI-language picker and seeds new profiles from effective device/browser
      locale.

- [ ] All app UI strings (pages, components, validation/errors/toasts, aria/placeholders, install
      prompt, helper labels) resolve through catalogs; missing Greek keys fall back per key to
      English; ICU plurals work; `make check` includes catalog validation and no-hardcoded-text
      test.

- [ ] Landing build produces static `landing_page/dist/index.html` (English) and
      `landing_page/dist/el/index.html` (Greek) with localized copy, meta/OG, `lang`, canonical,
      `hreflang`, switcher links, and localized `script.js` feedback; no runtime translation fetch;
      disabling Greek removes `/el/` and switcher entry.

- [ ] Separate app/landing enabled configs and Transifex project mappings exist; `TX_TOKEN` stays
      in env/CI secrets.

- [ ] Make targets exist and work for push source, pull all, pull reviewed, and validate; CI pulls
      reviewed-only before build/deploy and fails on pull failure or enabled locale with zero
      reviewed content.

- [ ] `TRANSLATING.md` documents Transifex projects/resources, tokens, review states, targets,
      adding a locale, local landing preview, and fallback behavior.

- [ ] `make check`, pgTAP, E2E, production build, PWA offline shell test, and landing deploy path
      changes are green; push notifications and OTP email copy remain English.

## Gotchas

- **`get_my_profile` return type change**: `CREATE OR REPLACE FUNCTION` cannot add a column; drop
  and recreate it, then reapply `REVOKE`/`GRANT EXECUTE` for `authenticated` (and not `anon`). A
  forgotten grant breaks hosted PostgREST.

- **Never edit migrations 0001–0006**; add `0007_profile_locale.sql` and run `make fmt-sql`.

- **Do not fold locale into `upsert_my_profile`/content languages**: Settings Save and old clients
  must not overwrite `locale` or accidentally change content language filters. Use `set_my_locale`
  for immediate UI-language persistence and seed it during onboarding.

- **Flat keys + i18next**: without `keySeparator: false` and `nsSeparator: false`, dotted keys are
  looked up as nested objects and ICU strings containing `:` can be treated as namespaces.

- **Disabled catalog bundling**: `import.meta.glob` over all locale files can bundle disabled
  locales. Use the Vite virtual module generated from `i18n.config.json` and verify production
  build only includes enabled catalogs. Imported catalogs must be JS-bundled so the PWA precache
  (`**/*.js`) includes them; never fetch catalogs at runtime.

- **Language switch state vs profile save failure**: apply selected locale immediately and write
  device preference; on RPC failure keep selected UI in session, show non-blocking error/retry, and
  do not let a profile refresh silently revert the optimistic selection. On success refresh profile
  so `AuthProvider` has the saved locale.

- **Content vs UI language**: `profiles.languages` and `LanguagePicker` are content filters. Do not
  reuse them for UI locale or let UI-language changes alter them. Native content language names
  stay `iso-639-1`.

- **Data values vs display copy**: report reason strings are sent to `report_post`, and
  `post.status`/`thread.my_role` values are data. Translate only their labels; do not send
  localized strings into RPCs or change stored values without a migration.

- **Helper functions and tests**: `TTL_OPTIONS`, `relativeTime`, `expiryLabel`, `languageSummary`,
  and `getInstallInstructions` currently return/embed English and have tests. Pass `t`/locale
  explicitly; do not import a React hook inside pure helpers.

- **Landing autoescaping**: keep Nunjucks `autoescape: true`; only `_html` catalog keys may use
  `| safe`, and validation must reject raw `<`/`>` in normal keys. Escape embedded JSON
  (`</script>` → `\u003c/script>` or `<` → `\u003c`) and never disable escaping globally.

- **Landing paths/content**: `/` is English canonical; do not auto-redirect root based on browser
  language. Use absolute `/styles.css`, `/script.js`, `/favicon.svg` and copy assets to `dist/` so
  `/el/` works. Remove/stop deploying raw `landing_page/index.html`; deploy `landing_page/dist/`.

- **Count/script strings**: landing page `script.js` must use build-time resolved strings/count
  labels embedded per page; do not add a runtime i18n library or fetch. Keep static preview working
  with a static server.

- **Transifex CLI**: install and pin the official Go `tx` client. Use `tx add`/checked-in
  `.tx/config` for mappings; wrapper scripts only validate catalogs, select enabled languages, pass
  the configured mode, and enforce the zero-reviewed/stale-file guard. Per Transifex docs:
  `tx push` defaults to source and creates missing resources; `tx pull` defaults to translations
  and needs `-l`/`--languages` when local files do not exist yet; both skip when local files are
  older unless `--force`; resource IDs are `<project>.<resource>`; `tx pull -l` expects remote
  ISO/IEC 15897 language codes, so use `.tx/config` `lang_map` if Greek is not `el` remotely. Test
  with an injectable process runner; never require a live token or binary in unit tests. Missing
  `tx` or `TX_TOKEN` must fail with setup instructions, while local build must still work from
  checked-in catalogs.

- **CI pull gate**: `translations-pull-reviewed` runs before build/deploy and must exit nonzero if
  any enabled non-source locale has zero reviewed translations. Do not add a silent fallback to
  English in CI; `TX_TOKEN` is a required Actions secret.

- **E2E environment**: existing dev E2E tests depend on `window.__supabase` only present in DEV;
  offline preview tests must use a production-safe sign-in path (email-code/Mailpit) and local
  Supabase only. Existing Playwright browser default locale is English, so existing selectors based
  on English copy should remain unchanged; new Greek tests explicitly set the browser locale.

- **Build/typecheck scope**: scripts are `.mjs` under `app/scripts/` and excluded from `tsconfig`
  (`include: ["src"]`), but ESLint's `scripts/**/*.mjs` globals are limited; add needed Node/ESLint
  globals only in `app/eslint.config.js` if scripts use them. Run `make check` to catch both lint
  and formatting issues.
