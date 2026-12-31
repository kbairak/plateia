# Design: Localization

## Problem Statement

Plateia's app UI and landing page are English-only. The product is rooted in Greece and already
supports posts in many content languages, but a Greek reader cannot use the interface or landing
page in Greek. We need localization that works offline inside the installed PWA, keeps the landing
page fast and SEO-friendly, and gives translators a real review/proofreading workflow without
making production depend on runtime translation delivery.

**Who is affected:** every app user (navigation, composer, chat, settings, errors, install prompt),
prospective users reading the landing page, and the maintainer/translators preparing and reviewing
catalogs.

**Why now:** the core product is stable, the repo is AGPL-3.0-only open source, and the landing/app
copy is ready to be translated before growth makes retrofitting strings harder.

## Goals

- All visible app UI strings come from translation catalogs; no user-facing English remains
  hardcoded in React components or client-side UI logic.

- English is the source catalog and fallback; Greek is the first shipped translated locale.

- UI language is separate from the existing “Languages you read” content filter.

- Effective app locale: stored account locale → device preference → phone/browser language →
  English.

- Changing UI language in Settings applies immediately and persists to the profile and device.

- Unsupported browser locales fall back cleanly to English; missing translated keys fall back
  per-key to English.

- The landing page is compiled into static per-locale HTML (`/` English, `/el/` Greek) with proper
  `lang`, canonical, `hreflang`, and language-switcher links; no runtime translation fetch.

- Translators work in Transifex (separate app and landing projects), using review/proofreading; the
  repo provides make targets for pushing source strings, pulling all translations, and pulling only
  reviewed translations.

- Deploy CI pulls only reviewed translations and builds app + localized landing pages; a pull
  failure or an enabled locale with no reviewed content fails the build instead of silently
  shipping an English UI under another locale.

- The translation workflow is documented in the repo root in `TRANSLATING.md`.

## Out of Scope

- **Runtime OTA translations / Transifex Native.** Delivery is build-time bundled catalogs.

- **Push notification copy localization.** Push titles/bodies stay English in this phase; the
  architecture can add locale to the dispatch payload later.

- **OTP/email template localization.** Supabase Auth’s single project-level template stays English
  for now.

- **Translating user-generated content** (posts, chat messages, handles, area labels).

- **Additional locales beyond enabled English + Greek.** Adding languages is additive config +
  catalogs later; not required now.

- **RTL layouts.** Greek and English are LTR; RTL support can be designed when an RTL locale is
  enabled.

- **Onboarding language picker.** Onboarding does not ask for UI language; new profiles are seeded
  from the device/browser language and can be changed in Settings.

- **Login language switcher.** Logged-out app language defaults to phone/browser language with
  English fallback; login does not expose a UI-language picker.

- **Landing page redesign or new marketing copy**, CMS/editing UI, and translation of brand name
  “Plateia” or logo assets.

- **Strict completeness gate on every enabled locale.** Partial translations are allowed; missing
  keys fall back to English.

## Proposed Solution

### Runtime catalogs

Use **i18next + react-i18next + i18next-icu** with bundled JSON catalogs per locale. Translation
values are **ICU MessageFormat strings** for plurals, selects/genders, ordinals, and interpolation:

```json
"unread": "{count, plural, one {# unread chat} other {# unread chats}}"
"greeting": "{gender, select, male {He replied} female {She replied} other {They replied}}"
```

The app imports the English source catalog and enabled locale catalogs at build time; no browser
request is made to Transifex. The service worker’s existing precache of built assets includes the
catalog bundles, so language switching and UI rendering work offline. Dates, numbers, and any
locale-sensitive formatting use the app’s active locale and `Intl`.

### Locale selection and persistence

- UI locale is separate from `profiles.languages` (the content language filter).

- `profiles.locale` is a nullable, account-level UI locale code, no backfill required for existing
  profiles. Existing/null profiles use device/browser fallback until the user chooses a locale.

- Device preference is stored locally for the logged-out app/session fallback. New profiles are
  seeded from the device/browser language when created; onboarding has no locale control.

- Effective UI locale order:
  1. valid enabled `profiles.locale`,

  2. valid enabled device preference/last choice,

  3. first enabled language from browser/phone `navigator.languages`,

  4. English.

- Settings has a UI-language switcher separate from “Languages you read”. Selecting a language
  applies immediately (no Save button required), saves to the profile and device preference, and
  updates `document.documentElement.lang`.

- The logged-out app (login screen) and public landing page default to phone/browser language when
  supported, otherwise English; app Login does not add a switcher, Settings is the change point.

### Locale enablement

- App and landing each have their own **enabled-locale configuration**, because they are separate
  Transifex projects and can support different language sets.

- English is always enabled/source. Only locales enabled for that surface are built and exposed in
  that surface’s switcher.

- A locale can exist in Transifex without being enabled in the repo; adding an enabled locale is an
  explicit config change once translations/reviews are ready.

- Partial translations are allowed at runtime: missing keys fall back to English, no crash. An
  enabled locale with **zero reviewed translations** fails the build so we never ship a locale
  selector that is entirely fallback.

### Transifex workflow

Transifex remains the translator-facing UI, with **separate projects for the app and landing page**
so each can manage its own languages. Catalogs are JSON resources in those projects.

Make targets provide the local/review workflow:

1. **Extract + push source strings** (`translations-push`): extract English source strings and push
   them to the appropriate Transifex projects for translation/proofreading.

2. **Pull all translations** (`translations-pull`): pull all available translations (including
   unreviewed) and compile the landing page so the maintainer can inspect locally.

3. **Pull reviewed translations only** (`translations-pull-reviewed`): pull only reviewed/proofread
   translations; CI uses this target before building the app and landing pages.

Transifex tokens stay in local environment/GitHub Actions secrets, never in the repo. The full
workflow, project/resource mapping, review states, adding a locale, and local preview steps are
documented in root `TRANSLATING.md`. New source strings are pushed to Transifex and translated/
reviewed before the corresponding commit/deploy, so each shipped version is already translated for
its enabled locales.

### Landing page compilation

The landing page remains a static site with no runtime translation fetch, but gets a small build
step:

- Source: one Nunjucks HTML template/partial set plus per-locale JSON catalogs (same English source
  - pulled Greek approach), existing CSS/JS/assets.

- A Node build script initializes i18next with `i18next-icu`, resolves ICU strings in Node, and
  renders one static HTML file per enabled locale:
  - `/` → English `index.html`

  - `/el/` → Greek `index.html`

  - future enabled locales → `/xx/`

- The compiled output is deployed (e.g. `landing_page/dist/`); raw template source is not the
  deploy artifact.

- Each generated page sets `lang`, localized title/meta/OG description, canonical, and `hreflang`
  alternates (`en`, `el`, `x-default`). Language switcher links between static pages; no automatic
  browser-language redirect at root (English stays canonical at `/`).

- Template autoescaping stays on; only explicitly trusted catalog copy containing inline markup
  (e.g. `<strong>`, `<em>`) is rendered as HTML.

- Existing landing `script.js` feedback strings (saved/skipped/count labels) are also sourced from
  the locale catalog for each compiled page, not hardcoded English.

Nunjucks is chosen because it is Jinja-like, runs in the existing Node toolchain (no Python
dependency), and ICU is not a template-language feature anyway — `i18next-icu` resolves messages
before/through template helpers.

## Key Design Decisions

| Decision                       | Choice                                                                                                     | Rationale                                                                                                         |
| ------------------------------ | ---------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| Translation delivery           | Build-time bundled catalogs; no OTA runtime                                                                | PWA offline shell, no runtime CDN/privacy dependency, deterministic builds, small bundle.                         |
| Translation platform           | Transifex, separate app and landing projects                                                               | Translators get familiar review/proofreading UI; projects can have independent language sets.                     |
| i18n stack                     | i18next + react-i18next + `i18next-icu`                                                                    | Mature offline React integration; ICU handles Greek plurals/genders cleanly in one message.                       |
| UI locale vs content languages | Separate nullable `profiles.locale` + device/browser fallback; immediate Settings switch                   | `profiles.languages` is a content filter; UI language must not change when editing post languages.                |
| Locale precedence              | Profile locale → device preference → first enabled browser language → English                              | Account sync wins; logged-out/new users follow phone language; predictable fallback.                              |
| Onboarding/Login language UX   | No onboarding picker and no Login switcher; default phone language, change in Settings                     | Low friction; avoids adding setup noise while still matching the user’s device locale.                            |
| Initial locales                | English source + Greek; English fallback                                                                   | Product is Greece-rooted and English-ready; pipeline needs at least one translated locale to prove value.         |
| Partial translations           | Per-key English fallback at runtime; no completeness gate                                                  | Allows incremental translation; app remains usable and new keys degrade gracefully.                               |
| Locale enablement              | Separate enabled-locale config per surface                                                                 | Surfaces have separate Transifex projects/languages; only expose locales actually ready on that surface.          |
| Landing localization           | Build-time static per-locale HTML via Nunjucks + Node + `i18next-icu`; `/` English, `/el/` Greek           | Preserves SEO/static first paint and avoids runtime translation code; shares ICU/catalog approach without Python. |
| Review gate                    | CI pulls reviewed-only translations; pull failure or enabled locale with zero reviewed content fails build | Keeps production aligned with proofread translations and avoids silently shipping an English-only locale.         |
| Scope                          | App UI + landing only; push notification copy and OTP emails stay English                                  | Push/email localization needs separate payload/template changes; keep this change focused and additive.           |

## Integration Points

- **App runtime**: every React page/component with user-facing text (login, onboarding, deck,
  interested, chats, chat thread, composer, my posts, settings, notification/install prompts,
  offline/not-found, validation/errors/empty states, aria-labels/placeholders). i18n initialization
  and `document.documentElement.lang` are part of the app bootstrap; catalogs are bundled into the
  Vite/PWA build so the offline shell continues to work.

- **Profile & auth**: profile read/update must expose and persist the nullable UI locale without
  affecting existing content `languages` behavior or existing clients that do not send locale.
  Login uses device/browser fallback; onboarding seeds locale from device without showing a picker;
  Settings switches locale immediately and updates profile + device preference.

- **Business logic that returns/uses user-visible strings**: validation messages, error banners,
  notification prompt copy, install-prompt steps, language picker chrome, empty states. Data from
  posts/messages/handles remains untouched.

- **Landing source and deploy**: landing template/catalogs/compile script and compiled output;
  landing deploy workflow changes to deploy compiled `dist` output and pull reviewed translations
  first; landing changes still trigger landing deploy.

- **Translation tooling & CI**: make targets for push / pull-all / pull-reviewed; Transifex project
  config for two projects; GitHub Actions secret `TX_TOKEN`; CI app build and landing deploy both
  consume reviewed translations. `TRANSLATING.md` documents the workflow.

- **Contracts that must not break**: `profiles.languages` remains content filtering; RLS/privacy
  and coordinate-handle invariants unchanged; PWA offline shell/precache behavior; landing `/`
  remains English canonical; brand name/assets stay `Plateia`; AGPL-3.0-only license.

## Data & Schema

- **`profiles.locale`** — nullable text UI locale code (e.g. `en`, `el`), added by additive
  migration; no backfill. Unknown/disabled values are ignored client-side and fall through the
  locale precedence to device/browser/English. Existing rows keep working unchanged.

- **No schema for content translations**: posts/messages keep their existing `lang`/body model; the
  UI language does not translate user content.

- **App catalogs**: JSON resources per enabled locale, English source; ICU MessageFormat values;
  bundled into the client.

- **Landing catalogs**: separate JSON resources per enabled locale in the landing Transifex
  project; compiled to static HTML pages per enabled locale.

- **Enabled locale config**: checked-in per-surface JSON config, e.g. `app/i18n.config.json` and
  `landing_page/i18n.config.json`:

  ```json
  { "sourceLocale": "en", "enabledLocales": ["en", "el"] }
  ```

  English is always included; adding a locale requires adding it to the relevant surface config and
  having its catalogs available/reviewed, no schema change. App runtime/build, landing compiler,
  and CI validation read these lists; Transifex projects can hold more languages than are enabled.

- **Backwards compatibility**: additive profile column and client fallback; existing accounts with
  null locale work; old clients ignore the new field; landing root URL unchanged.

## Non-Functional Requirements

- **Performance:** no runtime third-party translation requests; only enabled locale catalogs are
  bundled/loaded for the app; landing pages are pre-rendered static HTML per locale, no runtime
  translation flash or client fetch; existing PWA offline shell remains functional offline and
  language switching requires no network.

- **Security & privacy:** no user data sent to Transifex; only source/translation catalogs are
  exchanged, and tokens stay in env/CI secrets. Runtime has no third-party script/CDN dependency.
  Translated HTML is treated as trusted project content only where explicitly marked; autoescape is
  the default to avoid markup injection bugs.

- **Observability:** no new product analytics; CI/local build logs show translation pull status,
  enabled locales, missing-key/fallback warnings (without logging user content), and fail clearly
  for pull/config errors.

- **Backwards compatibility:** existing profile rows, old clients, existing landing `/` URL, PWA
  caches, and all runtime data contracts stay compatible; local translations are additive.

## Error Handling

| Failure                                           | Behaviour                                                                                                                                            |
| ------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| Missing key in Greek catalog                      | Runtime falls back per key to English; UI remains usable.                                                                                            |
| Missing English source key                        | Development/test treats as missing-key violation; production falls back to key/English safely.                                                       |
| Stored/device locale unsupported or disabled      | Ignore it and continue precedence (device/browser/English); never render an unenabled locale.                                                        |
| Browser language has no enabled locale            | Use English.                                                                                                                                         |
| Transifex pull fails in CI (network/token outage) | `translations-pull-reviewed`/deploy fails loudly; no deploy with silently English-only catalogs.                                                     |
| Enabled locale has zero reviewed translations     | Build fails for that surface; remove it from enabled config until reviewed or fix Transifex mapping.                                                 |
| Malformed catalog JSON / wrong shape              | Build/check fails locally and in CI before deploy.                                                                                                   |
| Landing compile failure                           | CI does not deploy landing; previous static deployment remains live.                                                                                 |
| `TX_TOKEN` missing locally                        | Pull/push targets fail with clear setup message; local dev can still build English source/fallback without pulling.                                  |
| Locale RPC save fails after Settings switch       | UI can reflect selected device locale, but surface a non-blocking error and keep prior/clear state; device preference remains local; user can retry. |
| ICU message malformed in a catalog                | Build/test validation fails for that catalog rather than shipping broken interpolation.                                                              |

Rollback: remove a locale from the surface’s enabled config (and/or revert the catalog commit) and
redeploy; runtime falls back to English with no schema rollback required. Profile locale remains
harmless if unenabled.

## Phasing

- **MVP:**
  - i18next + react-i18next + `i18next-icu` setup, English source catalog, ICU catalog conventions,
    locale detection/fallback and `html lang` handling.

  - Extract/localize app UI strings; enabled app locales `en`, `el`.

  - Nullable `profiles.locale`, profile read/update plumbing, device preference, onboarding seeding
    without picker, Settings immediate UI-language switch separate from content languages.

  - Landing Nunjucks template + JSON catalogs + Node compile script producing static `/` and `/el/`
    pages with switcher/hreflang/meta; localize landing `script.js` strings.

  - Separate Transifex projects/config, make targets for push / pull-all / pull-reviewed,
    `TRANSLATING.md`, CI reviewed pull + build/deploy updates.

  - Tests: unit ICU/plural/fallback, locale precedence/fallback, Settings switch persistence,
    landing output checks, E2E language switching/reload/fallback, offline shell.

- **Deferred:**
  - Push notification copy localization (add locale to dispatch payload/service worker catalog).

  - OTP/email template localization (Supabase auth delivery path).

  - Additional locales beyond enabled list, RTL support, and optional Login language switcher.

  - Any translation/analytics dashboard beyond Transifex/build logs.

## Success Criteria

- [ ] Every visible app UI string resolves through catalogs; no hardcoded user-facing English in
      React components/client UI logic (tests/checks cover).

- [ ] With English and Greek enabled, switching UI language in Settings updates the app immediately
      without reload, updates `html lang`, survives reload, and persists to the profile/device.

- [ ] Logged-out Login and onboarding default to phone/browser language when supported, fall back
      to English otherwise, and onboarding shows no language picker.

- [ ] `profiles.languages` content filter behavior is unchanged by UI language changes.

- [ ] Missing Greek keys fall back to English per key without crashing; partial translations are
      allowed; an enabled locale with zero reviewed translations fails the build.

- [ ] Landing build produces static `/index.html` (English) and `/el/index.html` (Greek) with
      localized visible copy, meta/OG, `lang`, canonical, `hreflang`, switcher links, and localized
      landing script feedback; no runtime translation fetch.

- [ ] Disabling Greek in a surface’s enabled-locale config removes Greek from that surface’s build
      and switcher without schema changes.

- [ ] Make targets exist and work for extracting/pushing source strings, pulling all translations,
      and pulling only reviewed translations; CI uses reviewed-only and fails on pull failure.

- [ ] `TRANSLATING.md` documents Transifex projects, tokens, review states, targets, adding a
      locale, and local landing preview.

- [ ] Push notification copy and OTP emails remain English in this phase.

- [ ] Existing `make check`, pgTAP, E2E, production build, offline shell, and landing deploy
      contracts remain green.

## Open Questions

None — design decisions are settled. Implementation should verify one Greek ICU sample string
end-to-end in Transifex during initial project setup and use native i18next plural/context keys as
the contingency if Transifex’s JSON parser mishandles ICU syntax.
