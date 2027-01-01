# Translating Plateia

Plateia ships build-time bundled app catalogs and static pre-rendered landing pages. There is no
runtime translation service, CDN, or third-party request.

- **App catalogs**: `app/src/i18n/locales/<locale>.json`, enabled by `app/i18n.config.json`.
- **Landing catalogs**: `landing_page/i18n/<locale>.json`, enabled by
  `landing_page/i18n.config.json`.
- **English (`en`)** is the source catalog and runtime fallback.
- **Greek (`el`)** is the first translated locale.
- UI language is separate from the content language filter (`profiles.languages`). Changing the
  interface language never changes which post languages you read.

## Catalog conventions

- Catalogs are flat JSON objects with dotted keys, for example `"nav.deck": "Deck"`.
- Values are ICU MessageFormat strings for plurals, selects, and interpolation, for example:
  ```json
  "postMeta.interestCount": "{count, plural, one {# interested} other {# interested}}"
  ```
- Normal keys are plain text and are autoescaped. Raw HTML is rejected by validation.
- Landing copy that explicitly needs inline markup uses a key ending in `_html` (for example
  `hero.lede_html`). Only those keys are rendered with HTML (`| safe` in the Nunjucks template).
  HTML `_html` values must not contain `<a>` tags with attributes; use a placeholder such as
  `{link}` and pass the trusted `<a>` snippet from the template.
- Landing guide copy, figure captions, and image alt text live under `docs.*` in the landing
  catalog. Guide screenshots live in `landing_page/docs-img/<locale>/`; builds fall back to English
  screenshots for a locale without its own image directory.
- Partial translations are allowed: missing keys fall back per key to English. An enabled non-source
  locale with zero reviewed/translated keys fails validation/build.
- Never put user-generated content (posts, messages, handles, area labels) in catalogs.

## Transifex setup

The repository uses the official Transifex CLI (`tx`) with two projects in the `getplateia`
organization:

| Surface | Transifex project | Resource | Local files |
| --- | --- | --- | --- |
| app | `plateia-app` | `app` | `app/src/i18n/locales/<lang>.json` |
| landing | `plateia-landing-page` | `landing` | `landing_page/i18n/<lang>.json` |

The mapping lives in `.tx/config` at the repo root. Resource IDs are `<project>.<resource>`
(`plateia-app.app` and `plateia-landing-page.landing`). Both projects have Greek (`el`) enabled.

### Install the CLI

Install the Go CLI from <https://github.com/transifex/cli> (for example the official install script
or a pinned GitHub release binary), then verify:

```sh
tx --version
```

CI uses the official [`transifex/cli-action@v2`](https://github.com/transifex/cli-action) with the
pinned CLI version to make `tx` available to the wrapper scripts.

### Token

Create a Transifex API token and export it as `TX_TOKEN` locally:

```sh
export TX_TOKEN=...
```

In GitHub Actions, store it as the repository secret `TX_TOKEN`. Never commit a token or write it
into `.tx/config`.

## Make targets

Run from the repo root:

| Target | What it does |
| --- | --- |
| `make translations-validate` | Validate catalog JSON shapes, key names, ICU syntax, HTML rules, and enabled-locale completeness. No token needed. |
| `make translations-push` | Validate English source catalogs and run `tx push --source --force` for both resources. |
| `make translations-pull` | Pull all translated strings (`--mode onlytranslated`) for enabled locales, overwriting local catalogs; then validate. |
| `make translations-pull-reviewed` | Pull only reviewed translations (`--mode onlyreviewed` by default), overwrite local catalogs, require non-empty output for every enabled locale, then validate. CI uses this. |
| `make landing-build` | Compile static landing pages into `landing_page/dist/`. |
| `make landing-preview` | Serve `landing_page/dist/` locally (default `http://127.0.0.1:4173/`). |

Local `make dev` / `make build` do not require `TX_TOKEN`; they use the checked-in catalogs.
`make build` validates catalogs, builds the app, and compiles the landing pages.

The wrapper scripts live in `app/scripts/lib/transifex.mjs`. They resolve resources from `.tx/config`,
map enabled local locale codes to Transifex remote codes through `lang_map` when present, pass
`--languages` (remote codes) to `tx pull`, and snapshot/remove existing reviewed catalogs before a
reviewed pull so stale checked-in files cannot hide a zero-reviewed result.

### Review/proofreading modes

- `translations-pull` uses `onlytranslated`: translated strings including unreviewed work, for local
  preview.
- `translations-pull-reviewed` uses `onlyreviewed` by default. If the Transifex projects have
  proofreading enabled and you want proofread strings only, set:
  ```sh
  export TX_REVIEWED_MODE=onlyproofread
  ```
- In CI, a pull failure, missing token/CLI, malformed catalog, or an enabled non-source locale with
  zero reviewed strings fails the job before building/deploying.

## Adding a locale

1. Add/translate the language in the appropriate Transifex project (or both: app and landing are
   separate projects).
2. Add the locale code to `enabledLocales` in the relevant surface config(s):
   - `app/i18n.config.json`
   - `landing_page/i18n.config.json`
3. Pull catalogs (`make translations-pull-reviewed` once reviewed, or `make translations-pull` for
   local inspection). Ensure the catalog files are non-empty and valid.
4. Add/verify native language name keys (`language.<code>`) in catalogs.
5. Run `make check` and `make build` (and `make db-seed && make db-test` / `make e2e` when relevant).
6. Commit the config/catalog changes and deploy. No database migration is needed to add a locale;
   `profiles.locale` is a nullable text code and unknown/disabled values fall back safely.

To disable a locale, remove it from `enabledLocales`; app builds stop bundling it and landing builds
stop emitting `/xx/` pages and switcher links. Do not delete schema/data.

## Transifex language code mapping

Transifex uses ISO/IEC 15897 language codes. Plateia's local catalogs use bare ISO 639-1 codes
(`en`, `el`). Currently the Greek Transifex language code is `el`, matching the local files. If a
future remote language code differs (for example `pt_BR` vs local `pt-br`), add per-resource
mappings to `.tx/config`:

```ini
lang_map = pt_BR: pt-br
```

The wrapper maps local enabled codes to remote codes for `tx pull --languages`.

## Local landing preview

```sh
make landing-build
make landing-preview
# open http://127.0.0.1:4173/ and http://127.0.0.1:4173/el/
```

Generated pages are static HTML with localized copy, meta/OG, `lang`, canonical, `hreflang`, and
language-switcher links. `/` is always English canonical; there is no automatic browser-language
redirect. `script.js` feedback/count strings are embedded per page from the locale catalog.

## Out of scope in this phase

- Push notification titles/bodies stay English.
- Supabase Auth OTP/email templates stay English.
- No runtime translation delivery / Transifex Native; catalogs are build-time bundled.
